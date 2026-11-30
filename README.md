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
Corrections to it go in a separate file (see [Corrections](#corrections)).
That is the groundwork for what's planned next:
an agent skill for reviewing dictations,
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
- `zeg correct <id>`: records what a dictation in history should have said,
  reading `heard<TAB>meant` changes from stdin
  (see [Corrections](#corrections)).
- `zeg accuracy`: reports how accurate each engine was
  on the corrected dictations
  (see [Accuracy](#accuracy)).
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
mkdir -p ~/.claude/skills
ln -sfn "$MISE_TOOL_INSTALL_PATH/skills/zeg-review" ~/.claude/skills/zeg-review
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
The two lines before it link the review skill into Claude Code
(see [Reviewing dictations](#reviewing-dictations)).
When building zeg yourself, link `Zeg.spoon` and `skills/zeg-review`
from your checkout instead.

Then load it in `~/.hammerspoon/init.lua` and bind the hotkeys:

```lua
hs.loadSpoon("Zeg")
spoon.Zeg:bindHotkeys({
  toggle = { { "ctrl", "shift" }, "d" },
  pasteAgain = { { "ctrl", "shift" }, "v" },
})
```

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
corrections = "~/.local/share/zeg/corrections.jsonl"
voice_processing = true
microphones = []  # in order of preference; empty: the system default input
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

## History

`zeg finish` and `zeg listen --finish` append one JSON object per line
to the history file,
before printing, so a dictation is saved even if pasting goes wrong.
Records are never rewritten.
The file holds text only, never audio,
and is created readable by you alone.
Each record keeps the raw and final text,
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
tail -r ~/.local/share/zeg/history.jsonl | jq -r .final | fzf | pbcopy
```

## Corrections

The corrections file records what dictations should have said,
one JSON object per line, keyed by the history record's `id`.
Each record keeps the corrected text,
the changes as `[heard, meant]` pairs,
and what made the correction.
History itself is never changed.
When a dictation has several corrections,
the latest replaces the earlier ones entirely,
so a follow-up correction must repeat every change it still wants.
[`schemas/correction-record.schema.json`](schemas/correction-record.schema.json)
describes one record.

`zeg correct` appends a correction,
reading one `heard<TAB>meant` change per line from stdin,
and prints nothing on success.
Each heard text must appear in the dictation's final text as whole words,
with the same case,
and every occurrence is replaced in one pass,
so `cat` changes "the cat" but not "the catalog".
No two heard texts may be the same or overlap.

```sh
printf 'far gate\tFargate\n' | zeg correct 0190b5d2-0000-7000-8000-000000000000
```

Empty input records that the dictation was right.
The review skill writes corrections with `--source review`
(see [Reviewing dictations](#reviewing-dictations));
by hand, the source is `manual`.
Like history, the file is created readable by you alone.

## Accuracy

`zeg accuracy` scores each engine against the corrections,
taking the latest corrected text of each reviewed dictation as the answer key:

```text
locale  microphone   engine                   dictations  words   WER  right
en-CA   Made-up Mic  speechtranscriber                12    180  6.1%    0/9
en-CA   Made-up Mic  speechtranscriber+rules          12    180  5.0%      -
```

There is a row for each locale, microphone and engine,
so engines are compared on the same dictations;
a dictation with no locale or microphone recorded is grouped under `unknown`.
Each engine gets a row for its raw text,
and the primary engine a `+rules` row for the final text,
which shows how much the replacement rules help.
The answer key is the primary engine's final text plus the reviewer's fixes,
so it favours the primary engine wherever nobody corrected it.
Words are split on whitespace, lowercased, trimmed of punctuation,
and have curly apostrophes made straight.

- **dictations**: reviewed dictations with text from the engine.
- **words**: words in their corrected text.
- **WER**: the word error rate,
  the fewest words substituted, deleted or inserted
  to turn the engine's text into the corrected text, over **words**.
  It can exceed 100%.
  The `+rules` row's WER is the share of words the corrections changed.
- **right**: the corrected phrases the engine got right, out of all of them.
  A corrected phrase is a change `[heard, meant]` that changes words,
  not only punctuation or case.
  The engine got it right when its text has the meant words in a row
  at least as often as the corrected text does,
  and the heard words no more often.
  The `+rules` row shows `-`, since corrections fix the final text.
  On the primary engine's raw row, the right phrases are ones the rules broke;
  another engine's are ones the primary engine missed.

## Reviewing dictations

Each release carries `zeg-review`,
a [Claude Code](https://claude.com/claude-code) skill
that reviews the dictations no correction covers yet, oldest first.
It looks for low-confidence words, the engine's alternative transcriptions,
words missing from the dictionary and your rule files,
and words that sound like terms from your repositories,
then asks what you meant, one question per distinct phrase.
It records the answers with `zeg correct --source review`,
marks the rest as right once you agree,
and proposes replacement rules for repeated mistakes,
adding them only when you approve and then running `zeg check`.
It needs `jq`, which macOS includes,
and uses [ripgrep](https://github.com/BurntSushi/ripgrep) when installed
to search your repositories, or `grep` otherwise.

Link it into `~/.claude/skills` with the `postinstall` lines
under [Hammerspoon](#hammerspoon), then ask Claude Code
to review your zeg dictations, or run `/zeg-review`,
optionally with a batch size such as `/zeg-review 10`;
the default is 20.
Claude Code sends what Claude reads to its model, as with any file;
the skill tells Claude to send dictations nowhere else
and to quote only the phrases it asks about.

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
