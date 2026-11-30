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
  printf 'replacements = ["rules.tsv"]\nhistory = "history.jsonl"\ncorrections = "corrections.jsonl"\n' >config.toml
}

# Dictates a made-up line through zeg finish and prints its history id.
dictate() {
  "$zeg" finish --config config.toml <<<"$1" >/dev/null
  jq --raw-output .id <<<"$(tail --lines=1 history.jsonl)"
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

@test "zeg correct appends a correction record silently" {
  id="$(dictate 'Ship the far gate task to far gate.')"
  run --separate-stderr "$zeg" correct --config config.toml --source review "$id" \
    <<<$'far gate\tFargate\n\ntask\tjob'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  # shellcheck disable=SC2016 # $id and $version are jq variables.
  jq --exit-status --arg id "$id" --arg version "$("$zeg" --version)" \
    '.id == $id and .corrected == "Ship the Fargate job to Fargate."
      and .changes == [["far gate", "Fargate"], ["task", "job"]] and .source == "review"
      and .zeg_version == $version and (.ts | test("^[0-9]{4}-"))' corrections.jsonl
}

@test "zeg correct records a reviewed dictation with no changes" {
  id="$(dictate 'A made-up line.')"
  "$zeg" correct --config config.toml "$id" </dev/null
  jq --exit-status '.corrected == "A made-up line." and .changes == [] and .source == "manual"' \
    corrections.jsonl
}

@test "zeg correct fails on an unknown id" {
  dictate 'A made-up line.' >/dev/null
  run --separate-stderr "$zeg" correct --config config.toml 0190b5d2-0000-7000-8000-000000000000 \
    </dev/null
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no history record has the id 0190b5d2-0000-7000-8000-000000000000"* ]]
  [ ! -e corrections.jsonl ]
}

@test "zeg correct fails on a broken history line before the record, naming the line" {
  echo 'not json' >history.jsonl
  id="$(dictate 'A made-up line.')"
  run --separate-stderr "$zeg" correct --config config.toml "$id" </dev/null
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"history.jsonl:1: not a history record"* ]]
  [ ! -e corrections.jsonl ]
}

@test "zeg correct fails on text not in the final text" {
  id="$(dictate 'A made-up line.')"
  run --separate-stderr "$zeg" correct --config config.toml "$id" <<<$'made-Up\tmade-up'
  [ "$status" -eq 1 ]
  [[ "$stderr" == *'"made-Up" is not in the final text'* ]]
  [ ! -e corrections.jsonl ]
}

@test "zeg correct fails on a line without exactly one tab, naming the line" {
  id="$(dictate 'A made-up line.')"
  run --separate-stderr "$zeg" correct --config config.toml "$id" <<<$'made-up\tinvented\nline'
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"line 2: expected heard<TAB>meant"* ]]
  [ ! -e corrections.jsonl ]
}

@test "zeg accuracy says so when no dictation is reviewed" {
  dictate 'A made-up line.' >/dev/null
  run --separate-stderr "$zeg" accuracy --config config.toml
  [ "$status" -eq 0 ]
  [ "$output" = "No reviewed dictations." ]
  [ -z "$stderr" ]
}

@test "zeg accuracy scores the engine and the rules" {
  id="$(dictate 'Save it in dynamo db, then ship the far gate task.')"
  dictate 'Not reviewed.' >/dev/null
  printf 'far gate\tFargate\n' | "$zeg" correct --config config.toml "$id"
  run --separate-stderr "$zeg" accuracy --config config.toml
  [ "$status" -eq 0 ]
  [ "$output" = "$(
    cat <<'EOF'
locale   microphone  engine                   dictations  words    WER  right
unknown  unknown     speechtranscriber                 1      9  44.4%    0/1
unknown  unknown     speechtranscriber+rules           1      9  22.2%      -
EOF
  )" ]
}

@test "zeg accuracy compares every engine in a record's outputs" {
  cat >history.jsonl <<'EOF'
{"id":"0190b5d2-0000-7000-8000-000000000001","ts":"2027-01-15T03:00:00-05:00","primary":"speechtranscriber","outputs":{"speechtranscriber":"Ship the far gate task.","shadow":"ship the Fargate task"},"final":"Ship the far gate task.","replacements":[],"zeg_version":"0.3.0","macos_version":"26.1.0","locale":"en-CA","microphones":["Made-up Mic"]}
EOF
  printf 'far gate\tFargate\n' |
    "$zeg" correct --config config.toml 0190b5d2-0000-7000-8000-000000000001
  run --separate-stderr "$zeg" accuracy --config config.toml
  [ "$status" -eq 0 ]
  [ "$output" = "$(
    cat <<'EOF'
locale  microphone   engine                   dictations  words    WER  right
en-CA   Made-up Mic  shadow                            1      4   0.0%    1/1
en-CA   Made-up Mic  speechtranscriber                 1      4  50.0%    0/1
en-CA   Made-up Mic  speechtranscriber+rules           1      4  50.0%      -
EOF
  )" ]
}

@test "zeg accuracy uses the latest correction of a dictation" {
  id="$(dictate 'Ship the far gate task.')"
  printf 'far gate\tFargate\n' | "$zeg" correct --config config.toml "$id"
  "$zeg" correct --config config.toml "$id" </dev/null
  run --separate-stderr "$zeg" accuracy --config config.toml
  [ "$status" -eq 0 ]
  [ "$output" = "$(
    cat <<'EOF'
locale   microphone  engine                   dictations  words   WER  right
unknown  unknown     speechtranscriber                 1      5  0.0%    0/0
unknown  unknown     speechtranscriber+rules           1      5  0.0%      -
EOF
  )" ]
}

@test "zeg accuracy fails on a broken corrections line, naming it" {
  dictate 'A made-up line.' >/dev/null
  echo 'not json' >corrections.jsonl
  run --separate-stderr "$zeg" accuracy --config config.toml
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"corrections.jsonl:1: not a correction record"* ]]
}

@test "review digest lists unreviewed entries with unsure words from the final text" {
  reviewed="$(dictate 'A made-up line.')"
  "$zeg" correct --config config.toml "$reviewed" </dev/null
  # "dynamo" is unsure too, but a rule rewrote it, so the digest leaves it out.
  "$zeg" finish --json --config config.toml >/dev/null <<'EOF'
{"engine":"speechtranscriber","locale":"en-CA","microphones":["Made-up Mic"],"voice_processing":true,"segments":[{"alternatives":["Deploy Fargate, to dynamo db."],"words":[{"confidence":0.9,"text":"Deploy"},{"confidence":0.3,"text":" far gate,"},{"confidence":0.9,"text":" to"},{"confidence":0.2,"text":" dynamo"},{"confidence":0.9,"text":" db."}]}],"text":"Deploy far gate, to dynamo db."}
EOF
  dictate 'Another made-up line.' >/dev/null
  run --separate-stderr jq --compact-output --null-input --rawfile corrections corrections.jsonl \
    --argjson limit 1 --argjson threshold 0.5 \
    --from-file "$BATS_TEST_DIRNAME/../skills/zeg-review/digest.jq" history.jsonl
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  jq --exit-status '.final == "Deploy far gate, to DynamoDB."
    and .low == [{word: "far gate", confidence: 0.3}]
    and .alternatives == ["Deploy Fargate, to dynamo db."]
    and .replacements[0].rule == "dynamo db"' <<<"$output"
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
