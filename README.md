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
  Without `--json`, `--engine` names the engine that made the text,
  defaulting to the `engine` setting.
- `zeg check`: loads the config and rule files the way `zeg finish` does,
  printing nothing if they load,
  or the first mistake and exit status 1 if not.
  Run it after editing a rule file.
- `zeg config get <key>`: prints a setting after defaults,
  such as `zeg config get engine`,
  or the config's first mistake and exit status 1.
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

Install [Hammerspoon](https://www.hammerspoon.org),
for example with `brew install --cask hammerspoon`, and open it once.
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
Once you stop, the dot turns grey and the pill says "transcribing"
until zeg has finished the text, which can take a few seconds.
Escape cancels: nothing is pasted,
and while recording nothing is saved either.
Once you've stopped,
zeg may already have saved the dictation to history.
If zeg heard no speech, the Spoon says so instead of pasting.

With `engine = "devin"` in the config,
the hotkey drives the Devin desktop app's dictation instead,
which runs on Devin's servers.
The Spoon brings Devin to the front, clears its input,
discarding anything typed there,
and presses Devin's Cmd-Shift-M,
then turns the pill red;
the second press stops Devin.
It copies Devin's text out of its input with Cmd-A and Cmd-C,
clears the input,
and passes the text through `zeg finish --engine devin`,
so replacement rules, history and pasting work as before,
and the clipboard is put back afterwards.
Keep Devin in front until the text is pasted:
if another app comes to the front first,
the Spoon stops with an error rather than press keys in it.
Devin stops recording by itself after 60 seconds,
so the pill counts down over the last 10,
and the Spoon collects the text when the time runs out.
Escape while recording stops Devin and saves nothing.
If Devin returns no text within 90 seconds,
the Spoon says so;
set `engine` back to `speechtranscriber` to dictate on this Mac.
Set `spoon.Zeg.devinApp` if the app has another name.
History gets only Devin's text,
without the word timings and confidences `zeg listen` records.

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
(the Homebrew cask links it;
otherwise run `hs.ipc.cliInstall()` in Hammerspoon's console)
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
  pasteAgain = { { "ctrl", "shift" }, "v" },
})
```

`pasteAgain` pastes the last dictation again into the focused window,
for when the first paste went to the wrong place.
It remembers dictations only since Hammerspoon started;
for older ones, browse the history file (see [History](#history)).

The Spoon finds `zeg` on your login shell's `PATH`;
set `spoon.Zeg.binary` to its full path to skip the lookup.
Errors from zeg, and the Spoon's own, also go to the Hammerspoon console,
tagged `Zeg`,
with zeg's exit status and its error output when it has any,
so one missed in an alert can be read later;
the dictated text is never logged.

### Permissions

macOS grants the microphone to the app that starts zeg, not to zeg itself:
Hammerspoon when you use the hotkey,
or your terminal when you run `zeg listen` by hand.
Set up Hammerspoon once:

1. In System Settings, under Privacy & Security, then Accessibility,
   turn on Hammerspoon, so the Spoon can press Cmd-V.
2. Quit and reopen Hammerspoon so the access takes effect.
3. Press the hotkey and allow the microphone when macOS asks.
   The first dictation also downloads Apple's speech model,
   so the pill can stay grey for a while;
   wait for it to turn red before speaking.

To change either permission later,
use the same Privacy & Security pages, under Microphone or Accessibility.
See [Troubleshooting](#troubleshooting) for what a missing one looks like.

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
engine = "speechtranscriber"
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

`engine` picks what transcribes a dictation:
`speechtranscriber`, Apple's on-device engine, which `zeg listen` runs,
or `devin`, the Devin desktop app's dictation, which the Spoon drives.
`zeg listen` refuses to record when `engine` is `devin`,
and `zeg config get engine` prints the setting in effect.

A mistake in the config or a rule file,
such as an unknown key, a value of the wrong type or a line without a tab,
is an error that names the file.
A mistake in the config stops `zeg listen` before recording.
A mistake in a rule file shows up only once the dictation ends,
in `zeg finish` or `zeg listen --finish`:
they print the text unchanged, save nothing, and exit with status 1,
so the dictation can still be pasted.
`zeg finish` also stops this way on a mistake in the config.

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

## Using zeg with AI agents

Dictated prompts can carry transcription errors,
such as a misheard product name or the wrong homophone.
To tell an AI coding agent so, and to have it help with rules,
add a note like this to its user-level instructions:
the file it reads in every project,
rather than one checked into a repository.

```markdown
I often dictate prompts with zeg, an on-device dictation tool,
so they may contain transcription errors,
such as misheard words or homophones.
Read for what I meant, and ask when a misheard word could change the task.
When I correct a misheard term, or the same one recurs,
suggest a replacement rule: one `heard<TAB>meant` line.
If I agree, add it to a rule file listed under `replacements`
in `~/.config/zeg/config.toml`
(by default `~/.config/zeg/replacements.tsv`;
both are under `$XDG_CONFIG_HOME/zeg/` if that is set),
run `zeg check`, and try the rule with
`echo 'a made-up sentence' | zeg finish --history /dev/null`.
Phrase rules match whole words anywhere, ignoring case,
so suggest only phrases that won't occur in ordinary speech.
```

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

## Troubleshooting

zeg has no command that checks permissions or setup,
so problems show up during a dictation:

- **The Spoon says "copied; press Cmd-V,
  and give Hammerspoon Accessibility access to paste".**
  Hammerspoon lacks Accessibility access, so the text is on the clipboard only.
  Turn it on (see [Permissions](#permissions)),
  then quit and reopen Hammerspoon.
- **The Spoon says the microphone could not be started,
  or every dictation ends in "no speech captured".**
  Check that Hammerspoon is on under Privacy & Security, then Microphone.
  If you clicked Don't Allow at the first prompt,
  macOS doesn't ask again; turn it on there,
  then quit and reopen Hammerspoon.
- **The Spoon sometimes says "no speech captured".**
  zeg heard nothing it could transcribe.
  Wait for the dot to turn red before speaking,
  and check the input under System Settings, then Sound.
- **The Spoon says listen didn't stop within 10 seconds,
  so the text was lost.**
  zeg didn't finish in time, usually because it was still starting up,
  such as while downloading the speech model on the first dictation.
  Wait for the dot to turn red before speaking.
- **The Spoon says it can't find the zeg binary.**
  It looks zeg up on your login shell's `PATH`,
  so check that `command -v zeg` finds it in a new terminal,
  or set `spoon.Zeg.binary` to its full path.
- **The Spoon shows a mistake in the config or a rule file.**
  A config mistake stops the dictation before recording, so nothing is pasted.
  A rule-file mistake pastes the unchanged text but doesn't save it to history.
  Fix what it names, then run `zeg check`.
- **The pill shows a warning and a microphone name.**
  None of the configured `microphones` is connected,
  or a name doesn't match exactly;
  copy it from System Settings, under Sound, then Input.

An alert disappears after a few seconds;
open Hammerspoon's console and look for lines tagged `Zeg`
to read an error again, with zeg's exit status.
The Accessibility and "no speech captured" alerts aren't logged.

To tell zeg's problems apart from Hammerspoon's,
run `zeg listen` in a terminal, speak, and press Ctrl-C:
the terminal gets its own microphone prompt the first time.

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
