# zeg

On-device dictation for macOS:
a Swift CLI that turns speech into text with Apple's SpeechTranscriber,
driven from Hammerspoon.
The name is Dutch for "say".

**Experimental.**
I build zeg for my own use.
It may change without notice, and no support is promised.

## Status

Early development; nothing is released yet.

- `zeg listen`: transcribes the microphone until Ctrl-C (SIGINT),
  printing the text on stdout with no trailing newline.
  The first run downloads Apple's speech model for the locale.

Planned:

- `zeg finish`: apply replacement rules and save a history record
- `zeg history`: browse past dictations
- `zeg doctor`: check the microphone, speech model, permissions and config

## Configuration

zeg reads `$XDG_CONFIG_HOME/zeg/config.toml`
(`~/.config/zeg/config.toml` by default),
or the file given with `--config`.
Every setting is optional:

```toml
locale = "en-CA"  # BCP 47 tag; falls back to en-US if unsupported
replacements = ["replacements.tsv"]  # rule files, applied in order
history = "~/.local/share/zeg/history.jsonl"
```

Relative paths are relative to the config file's directory.
Rule files that don't exist are skipped,
so one config works on machines with different rule files.
Unknown keys are an error, to catch typos.

## Building

Requires macOS 26 on Apple silicon,
Xcode or the Command Line Tools (for the macOS SDK),
and [mise](https://mise.jdx.dev), which installs Swift.

```sh
mise install
mise run build   # builds and signs .build/release/zeg
mise run test
```

Don't use `swift run`: it skips code signing.

## Credits

The speech engine is adapted from [yap](https://github.com/finnvoor/yap)
by Finn Voorhees, released under CC0.

## License

[MIT](LICENSE).
