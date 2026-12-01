#!/usr/bin/env bats
# Tests for the built binary: arguments, stdin and stdout, exit codes,
# files and completions. `mise run smoke` builds zeg, then runs these.
# History records are checked with jq, which macOS ships in /usr/bin.

bats_require_minimum_version 1.5.0

setup() {
  zeg="$BATS_TEST_DIRNAME/../.build/release/zeg"
  # Each test gets its own config, rules and history,
  # and never reads or writes the real ones.
  cd "$BATS_TEST_TMPDIR" || exit
  export HOME="$BATS_TEST_TMPDIR"
  export XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/config" XDG_DATA_HOME="$BATS_TEST_TMPDIR/data"
  printf 'dynamo db\tDynamoDB\n' >rules.tsv
  printf 'replacements = ["rules.tsv"]\nhistory = "history.jsonl"\n' >config.toml
}

# Passes if the jq filter is true for the newest history record,
# and otherwise prints the record so the failure shows it.
newest_record_matches() {
  local record
  record="$(tail --lines=1 history.jsonl)"
  jq --exit-status "$@" <<<"$record" >/dev/null || {
    echo "newest history record: $record"
    return 1
  }
}

# The subcommands that `zeg --help` lists.
subcommands() {
  local help
  help="$("$zeg" --help)"
  awk '/^SUBCOMMANDS:/ { found = 1; next } found && /^  [a-z]/ { print $1 }' <<<"$help"
}

# Passes if the completion script for a shell offers every subcommand.
completion_offers_every_subcommand() {
  local shell="$1" script="$2" command pattern commands
  commands="$(subcommands)"
  [ -n "$commands" ]
  for command in $commands; do
    # fish names subcommands in other strings too, so match its offer of one.
    case "$shell" in
    fish) pattern="-fa '$command'" ;;
    *) pattern="$command" ;;
    esac
    grep --quiet --word-regexp --fixed-strings -e "$pattern" "$script" || {
      echo "$shell completion script lacks $command"
      return 1
    }
  done
}

@test "zeg --version prints a version" {
  run "$zeg" --version
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]
}

@test "zeg listen offers --json" {
  run "$zeg" listen --help
  [ "$status" -eq 0 ]
  [[ "$output" == *--json* ]]
}

@test "zeg listen rejects --finish with --json" {
  run --separate-stderr "$zeg" listen --finish --json
  [ "$status" -eq 64 ]
  [[ "$stderr" == *"--finish and --json can't be used together"* ]]
}

@test "zeg listen rejects --app without --finish" {
  run --separate-stderr "$zeg" listen --app com.example.editor
  [ "$status" -eq 64 ]
  [[ "$stderr" == *"--app needs --finish"* ]]
}

@test "zeg finish applies rules and prints no trailing newline" {
  "$zeg" finish --config config.toml --app com.example.editor \
    <<<'I use dynamo db daily.' >out
  # cmp compares bytes, so a trailing newline fails it.
  printf 'I use DynamoDB daily.' | cmp - out
}

@test "zeg finish expands escapes in a rule into a snippet" {
  printf 'sign off\tCheers,\\nThe team\n' >rules.tsv
  "$zeg" finish --config config.toml <<<'Thanks for the help. Sign off' >out
  printf 'Thanks for the help. Cheers,\nThe team' | cmp - out
}

@test "zeg finish appends a history record" {
  "$zeg" finish --config config.toml --app com.example.editor \
    <<<'I use dynamo db daily.' >/dev/null
  newest_record_matches '.final == "I use DynamoDB daily." and .app == "com.example.editor"'
}

@test "zeg finish records the rule and file behind each replacement" {
  "$zeg" finish --config config.toml <<<'I use dynamo db daily.' >/dev/null
  # shellcheck disable=SC2016 # $file is a jq variable.
  newest_record_matches --arg file "$PWD/rules.tsv" \
    '.replacements == [{heard: "dynamo db", meant: "DynamoDB", rule: {heard: "dynamo db", meant: "DynamoDB", regex: false, file: $file}}]'
}

@test "zeg finish records the zeg and macOS versions" {
  "$zeg" finish --config config.toml <<<'A made-up line.' >/dev/null
  # shellcheck disable=SC2016 # $version is a jq variable.
  newest_record_matches --arg version "$("$zeg" --version)" \
    '.zeg_version == $version and (.macos_version | test("^[0-9]+\\.[0-9]+\\.[0-9]+$"))'
}

@test "zeg finish rejects a negative duration" {
  run --separate-stderr "$zeg" finish --config config.toml --duration=-2.5 <<<'A made-up line.'
  [ "$status" -eq 64 ]
  [ ! -e history.jsonl ]
  [[ "$stderr" == *"--duration must be a finite number"* ]]
}

@test "zeg finish records no empty app" {
  run "$zeg" finish --config config.toml --app '' <<<'A made-up line.'
  [ "$status" -eq 0 ]
  newest_record_matches '.final == "A made-up line." and (has("app") | not)'
}

@test "zeg finish fails on an unknown config key, printing the text unchanged" {
  printf 'replacements = ["rules.tsv"]\nhistory = "history.jsonl"\nbogus = 1\n' >config.toml
  run --separate-stderr "$zeg" finish --config config.toml <<<'I use dynamo db daily.'
  [ "$status" -eq 1 ]
  [ "$output" = "I use dynamo db daily." ]
  [ ! -e history.jsonl ]
  [[ "$stderr" == *'unknown key "bogus"'* ]]
}

@test "zeg finish fails on a broken rule file, printing the text unchanged" {
  printf 'no tab here\n' >rules.tsv
  run --separate-stderr "$zeg" finish --config config.toml <<<'I use dynamo db daily.'
  [ "$status" -eq 1 ]
  [ "$output" = "I use dynamo db daily." ]
  [ ! -e history.jsonl ]
  [[ "$stderr" == *"rules.tsv:1:"* ]]
}

@test "zeg finish fails on a directory given to --history, printing the text unchanged" {
  run --separate-stderr "$zeg" finish --config config.toml --history logs/ <<<'I use dynamo db daily.'
  [ "$status" -eq 1 ]
  [ "$output" = "I use dynamo db daily." ]
  [ ! -e logs ]
  [[ "$stderr" == *"must be a file, not a directory"* ]]
}

@test "zeg finish fails on an invalid --history, printing the text unchanged" {
  run --separate-stderr "$zeg" finish --config config.toml --history '~nobody-made-up/h.jsonl' \
    <<<'I use dynamo db daily.'
  [ "$status" -eq 1 ]
  [ "$output" = "I use dynamo db daily." ]
  [ ! -e history.jsonl ]
  [[ "$stderr" == *"~user paths are not supported"* ]]
}

@test "zeg finish --json applies rules to the transcript text" {
  "$zeg" finish --json --config config.toml >out <<'EOF'
{"engine":"speechtranscriber","locale":"en-CA","microphones":["Made-up Mic"],"segments":[{"end":1.2,"start":0,"words":[{"confidence":0.9,"end":1.2,"start":0,"text":"I use dynamo db."}]}],"text":"I use dynamo db.","voice_processing":false}
EOF
  [ "$(cat out)" = "I use DynamoDB." ]
}

@test "zeg finish --json fails on input that isn't a transcript" {
  run --separate-stderr "$zeg" finish --json --config config.toml <<<'I use dynamo db daily.'
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ ! -e history.jsonl ]
  [[ "$stderr" == *"not zeg listen --json output"* ]]
}

@test "zeg finish --json records how the text was heard" {
  "$zeg" finish --json --config config.toml >/dev/null <<'EOF'
{"engine":"speechtranscriber","locale":"en-CA","microphones":["Made-up Mic"],"segments":[{"end":1.2,"start":0,"words":[{"confidence":0.9,"end":1.2,"start":0,"text":"I use dynamo db."}]}],"text":"I use dynamo db.","voice_processing":false}
EOF
  newest_record_matches '.locale == "en-CA" and .microphones == ["Made-up Mic"] and .voice_processing == false'
  newest_record_matches '.segments.speechtranscriber == [{end: 1.2, start: 0, words: [{confidence: 0.9, end: 1.2, start: 0, text: "I use dynamo db."}]}]'
}

# Writes an executable script at the path given, running the shell code given,
# and points the config's cleanup_command at its absolute path,
# or at the name given third.
use_cleanup_command() {
  local path="$PWD/$1" body="$2" command="${3:-$PWD/$1}"
  mkdir -p "$(dirname "$path")"
  printf '#!/bin/sh\n%s\n' "$body" >"$path"
  chmod +x "$path"
  printf 'cleanup_command = ["%s"]\n' "$command" >>config.toml
}

@test "zeg finish --cleanup prints and records what the cleanup command printed" {
  # Prints the dictation's line, capitalized, only if the prompt wraps it in tags.
  use_cleanup_command clean "sed -n '/^<dictation>$/{n;s/^i use/I use/p;}'"
  run --separate-stderr "$zeg" finish --config config.toml --cleanup <<<'i use dynamo db daily'
  [ "$status" -eq 0 ]
  [ "$output" = "I use DynamoDB daily" ]
  [ -z "$stderr" ]
  newest_record_matches '.final == "i use DynamoDB daily" and .cleaned == "I use DynamoDB daily"'
}

@test "zeg finish --cleanup finds the cleanup command on PATH" {
  use_cleanup_command bin/made-up-clean 'cat >/dev/null; echo A made-up line!' made-up-clean
  PATH="$PWD/bin:$PATH" run "$zeg" finish --config config.toml --cleanup <<<'A made-up line.'
  [ "$status" -eq 0 ]
  [ "$output" = "A made-up line!" ]
}

@test "zeg finish --cleanup prints the rules' output when the cleanup command fails" {
  use_cleanup_command clean 'cat >/dev/null; exit 3'
  run --separate-stderr "$zeg" finish --config config.toml --cleanup <<<'I use dynamo db daily.'
  [ "$status" -eq 0 ]
  [ "$output" = "I use DynamoDB daily." ]
  [[ "$stderr" == "warning: the cleanup command exited with status 3, so the text was not cleaned up" ]]
  newest_record_matches '.final == "I use DynamoDB daily." and (has("cleaned") | not)'
}

@test "zeg finish --cleanup prints the rules' output when the cleanup command prints nothing" {
  use_cleanup_command clean 'cat >/dev/null'
  run --separate-stderr "$zeg" finish --config config.toml --cleanup <<<'I use dynamo db daily.'
  [ "$status" -eq 0 ]
  [ "$output" = "I use DynamoDB daily." ]
  [[ "$stderr" == *"the cleanup command printed nothing"* ]]
  newest_record_matches 'has("cleaned") | not'
}

@test "zeg finish --cleanup prints the rules' output when the cleanup command is missing" {
  printf 'cleanup_command = ["made-up-missing-command"]\n' >>config.toml
  run --separate-stderr "$zeg" finish --config config.toml --cleanup <<<'I use dynamo db daily.'
  [ "$status" -eq 0 ]
  [ "$output" = "I use DynamoDB daily." ]
  [[ "$stderr" == *"the cleanup command exited with status 127"* ]]
}

# Sends zeg finish --cleanup the signal given while a sleeping cleanup command runs,
# and passes if zeg exits with the status given, prints nothing,
# saves the text without cleaning it up, and leaves no command running.
interrupt_cleanup() {
  local signal="$1" expected="$2" zeg_pid status=0 child
  # shellcheck disable=SC2016 # $$ is for the script to expand.
  use_cleanup_command clean 'echo $$ >child.pid; exec sleep 30'
  "$zeg" finish --config config.toml --cleanup <<<'I use dynamo db daily.' >out &
  zeg_pid=$!
  for _ in $(seq 50); do
    [ -s child.pid ] && break
    sleep 0.1
  done
  child="$(cat child.pid)"
  kill -"$signal" "$zeg_pid"
  wait "$zeg_pid" || status=$?
  [ "$status" -eq "$expected" ]
  [ ! -s out ]
  newest_record_matches '.final == "I use DynamoDB daily." and (has("cleaned") | not)'
  # The command is gone, once something has reaped it.
  for _ in $(seq 10); do
    kill -0 "$child" 2>/dev/null || break
    sleep 0.1
  done
  run ! kill -0 "$child"
}

@test "zeg finish --cleanup saves the text and kills the command on SIGTERM" {
  interrupt_cleanup TERM 143
}

@test "zeg finish --cleanup saves the text and kills the command on SIGINT" {
  interrupt_cleanup INT 130
}

@test "zeg listen rejects --cleanup without --finish" {
  run --separate-stderr "$zeg" listen --cleanup
  [ "$status" -eq 64 ]
  [[ "$stderr" == *"--cleanup needs --finish"* ]]
}

@test "zeg check prints nothing when the config and rules load" {
  run --separate-stderr "$zeg" check --config config.toml
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
}

@test "zeg check fails on a broken rule file, naming the file and line" {
  printf 'dynamo db\tDynamoDB\nno tab here\n' >rules.tsv
  run --separate-stderr "$zeg" check --config config.toml
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rules.tsv:2:"* ]]
}

@test "zeg check fails on a mistake in the config" {
  printf 'replacements = ["rules.tsv"]\nbogus = 1\n' >config.toml
  run --separate-stderr "$zeg" check --config config.toml
  [ "$status" -eq 1 ]
  [[ "$stderr" == *'unknown key "bogus"'* ]]
}

@test "zsh completion script parses and offers every subcommand" {
  "$zeg" --generate-completion-script zsh >completion.zsh
  [ "$(head --lines=1 completion.zsh)" = "#compdef zeg" ]
  zsh --no-exec completion.zsh
  completion_offers_every_subcommand zsh completion.zsh
}

@test "bash completion script registers and offers every subcommand" {
  "$zeg" --generate-completion-script bash >completion.bash
  # shellcheck disable=SC2016 # $1 is for the inner bash to expand.
  bash -c '. "$1" && complete -p zeg' _ completion.bash >/dev/null
  completion_offers_every_subcommand bash completion.bash
}

@test "fish completion script parses and offers every subcommand" {
  "$zeg" --generate-completion-script fish >completion.fish
  # fish isn't installed on macOS, so it is parsed only where it is.
  if command -v fish >/dev/null; then fish --no-execute completion.fish; fi
  completion_offers_every_subcommand fish completion.fish
}
