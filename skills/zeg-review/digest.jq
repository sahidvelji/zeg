# Prints one compact JSON line per history record not yet reviewed,
# oldest first, with only what a review needs.
# Run with: jq --compact-output --null-input --rawfile corrections <corrections>
#   --argjson limit <n> --argjson threshold <confidence> --from-file digest.jq <history>
# A history record is reviewed once any correction record names its id.
($corrections | split("\n") | map(select(. != "") | fromjson | {(.id): true}) | add // {}) as $reviewed
| limit($limit; inputs | select($reviewed[.id] | not))
| .primary as $primary
| (.segments[$primary] // []) as $segments
| {
    id,
    final,
    low: [
      $segments[].words[]
      | select(.confidence != null and .confidence < $threshold)
      | {word: (.text | ltrimstr(" ")), confidence}
    ],
    alternatives: [
      $segments[]
      | select(.alternatives)
      | {heard: (.words | map(.text) | join("") | ltrimstr(" ")), alternatives}
    ],
    engines: (if (.outputs | length) > 1 then .outputs else null end),
    replacements: [
      .replacements[]
      | {heard, meant, rule: .rule.heard, regex: .rule.regex, file: .rule.file}
    ],
    warnings
  }
| with_entries(select(.value != null and .value != []))
