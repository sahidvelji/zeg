# Prints one compact JSON line per history record not yet reviewed,
# oldest first, with only what a review needs.
# Run with: jq --compact-output --null-input --rawfile corrections <corrections>
#   --argjson limit <n> --argjson threshold <confidence> --from-file digest.jq <history>
# A history record is reviewed once any correction record names its id.
# Suspect words always come from the final text:
# the engine's words are raw, so a word a replacement changed is left out.

def bare: gsub("^[^[:alnum:]]+|[^[:alnum:]]+$"; "");
def tokens: [splits("\\s+") | bare | select(. != "")];

($corrections | split("\n") | map(select(. != "") | fromjson | {(.id): true}) | add // {}) as $reviewed
| limit($limit; inputs | select($reviewed[.id] | not))
| (.final | tokens) as $final
| ([.replacements[].heard | ascii_downcase | tokens[]]) as $replaced
| [
    .segments[.primary] // [] | .[]
    | {
        low: [
          .words[]
          | select(.confidence != null and .confidence < $threshold)
          | {word: (.text | bare), confidence}
          | select(.word != "")
          | select(.word | ascii_downcase | tokens | any(IN($replaced[])) | not)
          | select(.word | tokens | all(IN($final[])))
        ],
        alternatives
      }
    | select(.low != [])
  ] as $unsure
| {
    id,
    final,
    low: [$unsure[].low[]],
    alternatives: [$unsure[].alternatives // [] | .[]],
    replacements: [
      .replacements[]
      | {heard, meant, rule: .rule.heard, regex: .rule.regex, file: .rule.file}
    ]
  }
| with_entries(select(.value != []))
