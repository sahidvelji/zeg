# zeg

On-device dictation for macOS.
A Swift CLI holds all the logic;
a thin Hammerspoon Spoon handles the hotkeys, recording pill and paste-back.
See `README.md` for the user-facing side.

Swift and the other tools are pinned in `mise.toml` and `mise.lock`;
the macOS SDK comes from Xcode or the Command Line Tools.
Run everything through the mise tasks (`mise tasks` lists them)
rather than calling `swift` or the linters directly.

## Building

`mise run build` builds the release binary at `.build/release/zeg`.
It needs no code signing or entitlements:
the microphone permission belongs to the app that launches zeg
(the terminal or Hammerspoon), not to zeg itself.
Tasks longer than a line are scripts in `mise-tasks/`,
configured by their `#MISE` comments.

## Code layout

- `Sources/ZegCore`: logic that needs no microphone or speech model,
  such as replacement rules, config and history.
  Unit-tested with swift-testing in `Tests/ZegCoreTests`.
- `Sources/zeg`: the command-line interface and the speech engine.
  CI has no microphone, so check `zeg listen` changes by hand:
  run it, speak a made-up sentence, and stop it with Ctrl-C.
- `Zeg.spoon`: the Hammerspoon Spoon, kept to running zeg and pasting.
  Linted with selene and stylua; it has no tests in CI,
  so check changes with `mise run spoon-check`.
  It loads the working tree's Spoon into Hammerspoon,
  dictates made-up sentences with `say`
  into NeoVim in a new tab of the front Ghostty window,
  presses Escape through System Events,
  and puts the installed Spoon back when it exits.
  It takes about 30 seconds and takes over the keyboard focus,
  so leave the Mac alone while it runs.
  It needs Hammerspoon running with `hs.ipc`, Ghostty, nvim,
  audible speakers and a quiet room;
  its output is kept in `$TMPDIR/zeg-spoon-check.txt`.
  Add a step when the Spoon gains a behaviour,
  reading its state through `spoon.Zeg:status()`.

## Testing

- Logic goes in ZegCore and is unit-tested with swift-testing:
  `mise run test`.
- The built binary is tested with bats in `test/zeg.bats`:
  arguments, stdin and stdout, exit codes, files and completions.
  `mise run smoke` builds, then runs them.
  Write one `@test` per behaviour, working in its own `$BATS_TEST_TMPDIR`,
  and add one when a command gains something worth guarding.
- When logic starts piling up in `Sources/zeg`,
  move it into ZegCore rather than testing it through the binary.

## Test data and privacy

Dictations are private.
Use only made-up sentences as test data, never real dictations,
and keep the names of people, companies and internal systems
out of code, fixtures, commit messages and issues.
Public product names (for example AWS services) are fine.

## Linting

The pre-commit hook runs `hk.pkl`'s linters and formatters on staged files,
so a commit may restage reformatted files or fail on a lint error.
Fix the cause rather than skipping the hook with `HK=0` or `--no-verify`.
The commit-msg hook rejects messages that are not conventional commits.

## Git

Changes go through pull requests against `main`.
Merging releases automatically:
the release workflow publishes a new version
whenever `main` gains a `feat`, `fix` or `perf` commit since the last release
(`fix` and `perf` bump the patch version, `feat` the minor,
and a breaking change the minor while below 1.0; see `cliff.toml`).
So pick the commit type by what users get:
`docs`, `ci`, `build`, `test`, `refactor`, `style` and `chore` don't release
unless marked breaking.
The squash-merged commit takes the PR title, so that is the type that counts.
Title a revert `fix: revert …`, since GitHub's `Revert "…"` title never releases.
`mise run next-version` prints the version the next release would get.
Renovate opens pull requests for tool, action and package bumps
and automerges minor and patch updates;
major updates wait for review.
