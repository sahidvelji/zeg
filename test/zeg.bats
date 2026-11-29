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

@test "zeg finish applies rules and prints no trailing newline" {
  "$zeg" finish --config config.toml --app com.example.editor \
    <<<'I use dynamo db daily.' >out
  # cmp compares bytes, so a trailing newline fails it.
  printf 'I use DynamoDB daily.' | cmp - out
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

@test "zeg finish drops a negative duration, not the dictation" {
  # The value is a separate argument, so it must not parse as an option.
  run "$zeg" finish --config config.toml --duration -2.5 <<<'A made-up line.'
  [ "$status" -eq 0 ]
  newest_record_matches '.final == "A made-up line." and (has("duration_s") | not)'
  newest_record_matches '.warnings[0] | startswith("ignoring duration -2.5")'
}

@test "zeg finish records no empty app" {
  run "$zeg" finish --config config.toml --app '' <<<'A made-up line.'
  [ "$status" -eq 0 ]
  newest_record_matches '.final == "A made-up line." and (has("app") | not)'
}

@test "zeg finish records an unknown config key as a warning" {
  printf 'replacements = ["rules.tsv"]\nhistory = "history.jsonl"\nbogus = 1\n' >config.toml
  run "$zeg" finish --config config.toml <<<'A made-up line.'
  [ "$status" -eq 0 ]
  newest_record_matches 'any(.warnings[]; contains("unknown key \"bogus\"") and endswith("using the default instead"))'
}

@test "zeg finish records a broken rule file as a warning" {
  printf 'no tab here\n' >rules.tsv
  run "$zeg" finish --config config.toml <<<'A made-up line.'
  [ "$status" -eq 0 ]
  newest_record_matches '.final == "A made-up line." and any(.warnings[]; contains("applying no replacement rules"))'
}

@test "zeg finish --json applies rules to the transcript text" {
  "$zeg" finish --json --config config.toml >out <<'EOF'
{"engine":"speechtranscriber","locale":"en-CA","microphones":["Made-up Mic"],"segments":[{"end":1.2,"start":0,"words":[{"confidence":0.9,"end":1.2,"start":0,"text":"I use dynamo db."}]}],"text":"I use dynamo db."}
EOF
  [ "$(cat out)" = "I use DynamoDB." ]
}

@test "zeg finish --json records how the text was heard" {
  "$zeg" finish --json --config config.toml >/dev/null <<'EOF'
{"engine":"speechtranscriber","locale":"en-CA","microphones":["Made-up Mic"],"segments":[{"end":1.2,"start":0,"words":[{"confidence":0.9,"end":1.2,"start":0,"text":"I use dynamo db."}]}],"text":"I use dynamo db."}
EOF
  newest_record_matches '.locale == "en-CA" and .microphones == ["Made-up Mic"]'
  newest_record_matches '.segments.speechtranscriber == [{end: 1.2, start: 0, words: [{confidence: 0.9, end: 1.2, start: 0, text: "I use dynamo db."}]}]'
}

@test "zeg history --last prints the newest dictation with no trailing newline" {
  "$zeg" finish --config config.toml <<<'A first made-up line.' >/dev/null
  "$zeg" finish --config config.toml <<<'I use dynamo db daily.' >/dev/null
  "$zeg" history --config config.toml --last >out
  printf 'I use DynamoDB daily.' | cmp - out
}

@test "zeg history --last fails with a message when there is no history file" {
  run --separate-stderr "$zeg" history --config config.toml --last
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"no dictations in $PWD/history.jsonl"* ]]
}

@test "zeg history --last fails with a message when the history file is empty" {
  : >history.jsonl
  run --separate-stderr "$zeg" history --config config.toml --last
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"no dictations in $PWD/history.jsonl"* ]]
}

@test "zeg history --last fails with a message when the newest record is malformed" {
  printf '{"final":"A made-up line."}\n{"final":"torn\n' >history.jsonl
  run --separate-stderr "$zeg" history --config config.toml --last
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"is not a zeg history record"* ]]
}

@test "zeg history --last reads the file given with --history" {
  "$zeg" finish --config config.toml --history other.jsonl <<<'A made-up line.' >/dev/null
  "$zeg" history --config config.toml --history other.jsonl --last >out
  printf 'A made-up line.' | cmp - out
}

@test "zeg history --last fails on an invalid --history rather than reading another file" {
  "$zeg" finish --config config.toml <<<'A made-up line.' >/dev/null
  run --separate-stderr "$zeg" history --config config.toml --history '~nobody-made-up/h.jsonl' --last
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"~nobody-made-up"* ]]
}

@test "zeg finish saves to the config's history when --history is invalid" {
  run --separate-stderr "$zeg" finish --config config.toml --history '~nobody-made-up/h.jsonl' \
    <<<'A made-up line.'
  [ "$status" -eq 0 ]
  [ "$output" = "A made-up line." ]
  newest_record_matches '.final == "A made-up line."'
  [[ "$stderr" == *"warning:"*"using $PWD/history.jsonl"* ]]
}

@test "zeg history --last skips a last record cut short by a crash" {
  "$zeg" finish --config config.toml <<<'A made-up line.' >/dev/null
  printf '{"final":"cut sh' >>history.jsonl
  "$zeg" history --config config.toml --last >out
  printf 'A made-up line.' | cmp - out
}

@test "zeg finish starts a new line after a record cut short by a crash" {
  printf '{"final":"cut sh' >history.jsonl
  "$zeg" finish --config config.toml <<<'A made-up line.' >/dev/null
  "$zeg" history --config config.toml --last >out
  printf 'A made-up line.' | cmp - out
}

@test "zeg history --last fails on a config problem rather than reading another file" {
  run --separate-stderr "$zeg" history --config missing.toml --last
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"missing.toml: no such file"* ]]
}

@test "zeg history --last fails on an invalid history setting" {
  printf 'history = 5\n' >config.toml
  run --separate-stderr "$zeg" history --config config.toml --last
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"history must be a string"* ]]
}

@test "zeg history --last only warns about other config mistakes" {
  "$zeg" finish --config config.toml <<<'A made-up line.' >/dev/null
  printf 'replacements = ["rules.tsv"]\nhistory = "history.jsonl"\nlocal = "en"\n' >config.toml
  run --separate-stderr "$zeg" history --config config.toml --last
  [ "$status" -eq 0 ]
  [ "$output" = "A made-up line." ]
  [[ "$stderr" == *'unknown key "local"'* ]]
}

@test "zeg history --last with --history doesn't read the config" {
  "$zeg" finish --config config.toml --history other.jsonl <<<'A made-up line.' >/dev/null
  printf 'not toml [\n' >config.toml
  run --separate-stderr "$zeg" history --config config.toml --history other.jsonl --last
  [ "$status" -eq 0 ]
  [ "$output" = "A made-up line." ]
  [ -z "$stderr" ]
}

@test "zeg history without --last is a usage error" {
  run --separate-stderr "$zeg" history --config config.toml
  [ "$status" -eq 64 ]
  [[ "$stderr" == *--last* ]]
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
