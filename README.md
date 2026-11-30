# zeg

On-device dictation for macOS:
a Swift CLI that turns speech into text with Apple's SpeechTranscriber,
driven from Hammerspoon.
The name is Dutch for "say".

**Experimental.**
zeg may change without notice, and no support is promised.

## Why zeg

I built zeg for Macs that can't run third-party dictation apps,
but it's meant to do more than fill that gap.
It runs on-device and offline,
and it keeps a detailed record of every dictation:
each word's confidence and timing,
the engine's alternative transcriptions,
and which replacement rules changed what.
That record is the groundwork for what's planned next:
a corrections file, an agent skill for reviewing dictations,
and accuracy reports that show which rules and engines are working.

For everyday dictation I personally prefer [Wispr Flow](https://wisprflow.ai).

## Status

Early development.

- `zeg listen`: transcribes the microphone until Ctrl-C (SIGINT),
  printing the text on stdout with no trailing newline.
  The first run downloads Apple's speech model for the locale.
  With `--ready-file <path>`, it creates that file once the microphone's audio
  reaches the speech engine, so the Spoon can show when to start speaking;
  the file names the microphone recording
  when none of the configured ones is available.
  With `--finish`, it does what `zeg finish` does once stopped,
  so one process records, applies the rules and saves the dictation.
  If it hasn't heard everything 10 seconds after Ctrl-C,
  even while still starting up, it gives up with an error.
- `zeg finish`: applies replacement rules to text on stdin,
  appends a record to the history file, then prints the result.
  `zeg listen | zeg finish` is the whole pipeline.
  With `--json` on both,
  `zeg listen` hands over each word's confidence and timing,
  the engine's alternative transcriptions,
  the locale and microphones used,
  and whether voice processing was on throughout,
  and `zeg finish` keeps them in history.
  With `--cleanup` on `zeg finish` or `zeg listen --finish`,
  a command such as Claude Code then fixes the text's mistakes
  (see [Cleanup](#cleanup)).
- `zeg check`: loads the config and rule files the way `zeg finish` does,
  printing nothing if they load,
  or the first mistake and exit status 1 if not.
  Run it after editing a rule file.
- `Zeg.spoon`: a [Hammerspoon](https://www.hammerspoon.org) Spoon
  whose hotkey starts and stops a dictation and pastes the text
  (see [Hammerspoon](#hammerspoon)).

## Installing

With [mise](https://mise.jdx.dev),
from the [GitHub releases](https://github.com/sahidvelji/zeg/releases):

```sh
mise use --global packslip:github.com/sahidvelji/zeg
```

Each release carries a signed [packslip](https://packslip.dev) manifest,
which mise checks was signed by this repository's GitHub Actions
before installing.
With mise activated in your shell,
zeg's completions then work with no setup.
A release is published automatically for every change merged to `main`
that adds a feature or fixes a bug.
Releases are built on macOS 26 for Apple silicon and are not notarized.

### Shell completions

`zeg --generate-completion-script <shell>` prints a completion script
for `zsh`, `bash` or `fish`.

## Hammerspoon

`Zeg.spoon` runs zeg from a hotkey:
press it to start recording, and again to stop.
It pastes the text into the window that was focused when you started,
by putting it on the clipboard and pressing Cmd-V,
then puts back what the clipboard held:
text, an image or one copied file, but only the first of several.
A pill at the top of the screen shows a grey dot while the microphone starts,
which can take a second,
then a red dot and the elapsed time once zeg is hearing you:
start speaking when it turns red.
If none of the configured `microphones` is connected,
the pill also shows a warning with the microphone recording instead
(see [Configuration](#configuration)).
Escape cancels: nothing is pasted or saved.
The microphone permission prompt goes to Hammerspoon,
and pasting needs Hammerspoon to have Accessibility access;
quit and reopen Hammerspoon after granting it.
Without it, the Spoon leaves the text on the clipboard and says so.

Each release carries `Zeg.spoon` beside the `zeg` binary.
To have mise link it into Hammerspoon's Spoons folder
whenever it installs or upgrades zeg,
declare zeg with a `postinstall` command in your global mise config,
`~/.config/mise/config.toml`, instead of running `mise use`,
and then run `mise install`.
Put the table at the end of the file,
since a table header claims every key below it:

```toml
[tools."packslip:github.com/sahidvelji/zeg"]
version = "latest"
postinstall = '''
mkdir -p ~/.hammerspoon/Spoons
ln -sfn "$MISE_TOOL_INSTALL_PATH/Zeg.spoon" ~/.hammerspoon/Spoons/Zeg.spoon
pgrep -xq Hammerspoon && hs -c 'hs.reload()' >/dev/null 2>&1 || true
'''
```

`MISE_TOOL_INSTALL_PATH` is the version just installed,
so the link always points at the Spoon that matches the binary.
If `mise use` already added zeg, delete its line under `[tools]`
and run `mise install --force packslip:github.com/sahidvelji/zeg` once,
since mise runs the command only when it installs a version.

The last line reloads Hammerspoon's config so it loads the new Spoon,
which needs the `hs` command
(`hs.ipc.cliInstall()` in Hammerspoon's console)
and `require("hs.ipc")` in `init.lua`;
it does nothing when Hammerspoon isn't running,
rather than have `hs` offer to start it.
A reload stops a dictation in progress, so upgrade between dictations,
and leave `auto_update` off for zeg,
since an update in the background could land mid-dictation.
When building zeg yourself, link `Zeg.spoon` from your checkout instead.

Then load it in `~/.hammerspoon/init.lua` and bind the hotkeys:

```lua
hs.loadSpoon("Zeg")
spoon.Zeg:bindHotkeys({
  toggle = { { "ctrl", "shift" }, "d" },
  cleanup = { { "ctrl", "shift" }, "c" },
  pasteAgain = { { "ctrl", "shift" }, "v" },
})
```

`cleanup` starts a dictation like `toggle`,
but has zeg clean up the text before pasting it
(see [Cleanup](#cleanup)).
Either hotkey stops a dictation;
the one that started it decides whether it is cleaned up.

`pasteAgain` pastes the last dictation again into the focused window,
for when the first paste went to the wrong place.
It remembers dictations only since Hammerspoon started;
for older ones, browse the history file (see [History](#history)).

The Spoon finds `zeg` on your login shell's `PATH`;
set `spoon.Zeg.binary` to its full path to skip the lookup.
If zeg reports a mistake in a rule file,
the Spoon shows it and still pastes the unchanged text.

## Configuration

zeg reads `~/.config/zeg/config.toml`
(`$XDG_CONFIG_HOME/zeg/config.toml` if that variable is set),
or the file given with `--config`.
Every setting is optional; these are the defaults:

```toml
locale = "en-CA"  # BCP 47 tag; an unsupported locale is an error
replacements = ["replacements.tsv"]  # rule files, applied in order
history = "~/.local/share/zeg/history.jsonl"
voice_processing = true
microphones = []  # in order of preference; empty: the system default input
cleanup_command = [  # see Cleanup
  "claude", "-p", "--model", "haiku",
  "--tools", "", "--strict-mcp-config", "--no-session-persistence",
]
```

Relative paths are relative to the config file's directory,
so by default the rule file is `~/.config/zeg/replacements.tsv`,
next to `config.toml`.
Rule files that don't exist are skipped,
so one config works on machines with different rule files.

`voice_processing` cleans up the microphone signal
with Apple's voice processing, as video calls do.
It reduces echo and background noise
and keeps the microphone loud enough to transcribe
while a video call is using it.
Turning it off starts recording about half a second sooner,
so the first words are less likely to be cut off.

`microphones` names the input devices to record from, in order of preference,
as System Settings shows them under Sound:

```toml
microphones = ["Made-up USB Microphone", "MacBook Air Microphone"]
```

Before recording, `zeg listen` makes the first one that is connected
the system default input,
since voice processing records from the default;
it stays the default afterwards.
So a dictation starts on a USB microphone when it's plugged in
and on the built-in one otherwise,
never on a device that isn't listed, such as Bluetooth headphones,
unless none of the listed ones is connected:
then zeg warns and records from the default input,
and the Spoon's pill shows the microphone it is using.
The check happens only as recording starts:
if the default input changes during a dictation,
such as when headphones connect, zeg follows it without a warning,
and the history record lists every microphone used.

A mistake in the config or a rule file,
such as an unknown key, a value of the wrong type or a line without a tab,
is an error that names the file:
`zeg listen` stops before recording,
and `zeg finish` prints the text unchanged, saves nothing,
and exits with status 1, so the dictation can still be pasted.

[`schemas/config.schema.json`](schemas/config.schema.json) describes the file.
Editors and linters that read JSON Schema for TOML,
such as [tombi](https://tombi-toml.github.io/tombi/),
can check a config before zeg reads it
when a comment at the top names the schema,
which follows the latest release:

```toml
#:schema https://raw.githubusercontent.com/sahidvelji/zeg/main/schemas/config.schema.json
```

## Replacement rules

Each line of a rule file is `heard<TAB>meant`;
blank lines and lines starting with `#` are skipped.

```tsv
dynamo db	DynamoDB
dot md	.md
you know	
version (\d+) point (\d+)	v$1.$2	regex
```

Phrase rules match whole words, ignoring case and punctuation,
and the longest phrase wins.
A phrase matches across a sentence break
(a line break, or `.`, `?`, `!` or `…` followed by a space)
only where its first column has one too,
so `git hub` leaves "I use git. Hub is down" alone,
while `mr. smith` still matches "Mr. Smith".
An empty second column deletes the phrase
along with the commas and spaces that go with it,
so "It was, you know, fine" becomes "It was fine",
and a sentence that started with the phrase starts with a capital again.
Keep the tab after the phrase: some editors strip it on save.
A phrase that touches other text, as in `um.js` or `(um)`, is never deleted.
The tidying knows commas, sentence punctuation and line breaks only:
deleting between dashes or before a colon leaves them behind,
as in "Wait — — next."

A third column of `regex` makes the first column
a case-insensitive regular expression, applied after the phrase rules;
`$1` inserts a capture group, and `\$` a literal `$`.
Regex columns are used exactly as written, spaces included,
and an empty second column deletes only what the regex matched.
To start a regex with `#`, write `\#`,
since a line starting with `#` is a comment.
When two rules have the same first column, the later one wins.

### Snippets

In the second column, `\n` is a line break and `\t` a tab,
so a spoken phrase can insert longer text:

```tsv
sign off	Cheers,\nThe team
```

Saying "Thanks for the help. Sign off" then gives
"Thanks for the help. Cheers," and "The team" on two lines.
Write `\\` for a backslash and `\$` for a dollar sign;
any other backslash is an error, like any other mistake in a rule file.

## Cleanup

`zeg finish --cleanup` and `zeg listen --finish --cleanup`,
which the Spoon's `cleanup` hotkey runs,
send the text, after the replacement rules,
to a command that fixes misheard words, punctuation and grammar,
and print what it prints instead.
The command is `cleanup_command` in the config,
which by default runs Claude Code with its Haiku model,
no tools, no MCP servers from your settings, and no saved session:

```toml
cleanup_command = [
  "claude", "-p", "--model", "haiku",
  "--tools", "", "--strict-mcp-config", "--no-session-persistence",
]
```

zeg writes a prompt to the command's stdin:
instructions to correct the text while keeping its meaning and wording
and to print only the corrected text,
followed by the text between `<dictation>` tags,
marked as text to correct rather than instructions to follow,
and a reminder to print only the corrected text.
Any command that reads a prompt on stdin
and prints the answer on stdout works,
such as one running a local model.

With a cloud model like the default,
**the text leaves your Mac**:
it goes to the model's provider like any other prompt.
Dictate anything you wouldn't send there with the `toggle` hotkey.
Cleanup is meant for messages and documents, not prompts:
a model may act on dictated instructions instead of correcting them,
and a prompt for another model doesn't need the tidying.

If the command can't be found or started,
exits with an error, prints nothing,
prints less than half or more than twice as much as a longer text,
as a model that answered the text would,
or takes longer than 15 seconds,
zeg prints the text as the rules left it, so the dictation isn't lost,
and warns on stderr;
the Spoon shows the warning and pastes that text.
While the command runs, the Spoon's pill stays grey.

zeg saves the history record once the command has finished, before printing,
with the rules' output as `final`
and, when the cleanup worked, the command's as `cleaned`
(see [History](#history)).
If zeg gets SIGTERM or Ctrl-C while the command runs,
such as when Hammerspoon reloads,
it kills the command, saves the record without `cleaned`,
prints nothing and exits with an error.

The first element of `cleanup_command` is a name looked up on `PATH`
or an absolute path, as in `["/opt/homebrew/bin/claude", "-p"]`.
For cleanup dictations, the Spoon runs zeg with your login shell's `PATH`,
since Hammerspoon's own leaves out directories
such as `/opt/homebrew/bin`.

## History

`zeg finish` and `zeg listen --finish` append one JSON object per line
to the history file,
before printing, so a dictation is saved even if pasting goes wrong.
Records are never rewritten.
The file holds text only, never audio,
and is created readable by you alone.
Each record keeps the raw and final text,
the cleaned text when the dictation was cleaned up
(see [Cleanup](#cleanup)),
every replacement with the rule that made it and that rule's file,
and the zeg and macOS versions.
With `zeg finish --json` or `zeg listen --finish`,
it also keeps the locale and microphones used,
whether all the audio went through voice processing
(see [Configuration](#configuration)),
every word's confidence and timing,
about 60 bytes a word,
and the engine's alternative transcriptions.
Microphone names can include a person's name,
as Bluetooth headphones often do.
[`schemas/history-record.schema.json`](schemas/history-record.schema.json)
describes one record.
A reader should ignore fields it doesn't know,
since later versions may add fields.
Until zeg 1.0, a release may also rename or reshape fields,
and its release notes say so.

To copy an older dictation, pick it from the newest down
(this uses [fzf](https://github.com/junegunn/fzf)):

```sh
tail -r ~/.local/share/zeg/history.jsonl | jq -r '.cleaned // .final' | fzf | pbcopy
```

## Building

Requires macOS 26 on Apple silicon,
Xcode or the Command Line Tools (for the macOS SDK),
and [mise](https://mise.jdx.dev), which installs Swift.

```sh
mise install
mise run build   # builds .build/release/zeg
mise run test    # unit tests
mise run smoke   # tests the built binary
```

## Credits

The speech engine is adapted from [yap](https://github.com/finnvoor/yap)
by Finn Voorhees, released under CC0.

## License

[MIT](LICENSE).
