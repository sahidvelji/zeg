# zeg

On-device dictation for macOS:
a Swift CLI that turns speech into text with Apple's SpeechTranscriber,
driven from Hammerspoon.
The name is Dutch for "say".

**Experimental.**
I build zeg for my own use.
It may change without notice, and no support is promised.

## Status

Early development.

- `zeg listen`: transcribes the microphone until Ctrl-C (SIGINT),
  printing the text on stdout with no trailing newline.
  The first run downloads Apple's speech model for the locale.
- `zeg finish`: applies replacement rules to text on stdin,
  appends a record to the history file, then prints the result.
  `zeg listen | zeg finish` is the whole pipeline.
  With `--json` on both,
  `zeg listen` hands over each word's confidence and timing,
  the engine's alternative transcriptions,
  and the locale and microphones used,
  and `zeg finish` keeps them in history.

Planned:

- `zeg history`: browse past dictations
- `zeg doctor`: check the microphone, speech model, permissions and config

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

## Configuration

zeg reads `~/.config/zeg/config.toml`
(`$XDG_CONFIG_HOME/zeg/config.toml` if that variable is set),
or the file given with `--config`.
Every setting is optional; these are the defaults:

```toml
locale = "en-CA"  # BCP 47 tag; falls back to en-US if unsupported
replacements = ["replacements.tsv"]  # rule files, applied in order
history = "~/.local/share/zeg/history.jsonl"
```

Relative paths are relative to the config file's directory,
so by default the rule file is `~/.config/zeg/replacements.tsv`,
next to `config.toml`.
Rule files that don't exist are skipped,
so one config works on machines with different rule files.
A mistake in the config, such as an unknown key or a value of the wrong type,
prints a warning and uses that setting's default,
so it never stops a dictation.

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
Regex columns keep their spaces exactly as written,
and an empty second column deletes only what the regex matched.
To start a regex with `#`, write `\#`,
since a line starting with `#` is a comment.
When two rules have the same first column, the later one wins.

### Snippets

A rule can insert longer text, such as a sign-off,
when you say a trigger phrase.
In the second column, `\n` is a line break and `\t` a tab:

```tsv
sign off	Cheers,\nThe team
\s*todo (\w+)\.?	\n- [ ] $1	regex
```

Saying "Thanks for the help. Sign off" then gives two lines:
"Thanks for the help. Cheers," and "The team".
The text is inserted exactly as written, never capitalized,
and only the spoken phrase is replaced:
the spaces and punctuation around it stay,
so "Sign off." ends in "The team.",
and a phrase rule whose snippet starts with `\n`
leaves a space at the end of the line before it,
as one ending in `\n` does at the start of the next line.
The regex rule takes the spaces before "todo"
and the period that usually ends a dictation,
so "Buy milk. Todo laundry." becomes "Buy milk." and "- [ ] laundry"
on two lines.

Write `\\` for a backslash, so `C:\\new` gives `C:\new`,
and `\$` for a dollar sign, which only matters in regex rules,
where `$1` inserts a capture group.
Any other backslash stays as written in a phrase rule, as in `C:\Users`,
and makes the next character literal in a regex rule,
where a trailing backslash stays.

## History

`zeg finish` appends one JSON object per line to the history file,
before printing, so a dictation is saved even if pasting goes wrong.
Records are never rewritten.
The file holds text only, never audio,
and is created readable by you alone.
Each record keeps the raw and final text,
every replacement with the rule that made it and that rule's file,
any warnings, such as a rule file that failed to load,
and the zeg and macOS versions.
With `zeg finish --json`, it also keeps the locale and microphones used,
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
