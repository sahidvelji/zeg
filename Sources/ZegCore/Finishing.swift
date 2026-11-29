import Foundation

/// What `zeg finish` prints, and the problems it worked around.
package struct FinishResult: Equatable, Sendable {
  /// The text to print, or nil when the input was empty.
  package var output: String?
  /// Problems that didn't stop the dictation, for stderr.
  package var warnings: [String]

  package init(output: String?, warnings: [String]) {
    self.output = output
    self.warnings = warnings
  }
}

/// The dictation in `input`, trimmed, with no rules applied: what `zeg finish` prints
/// when it can't load the config or rules, so the dictation isn't lost.
package func unchangedText(of input: String, json: Bool = false) -> String {
  readInput(input, json: json).text.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Applies `rules` to `input`, appends a history record, and returns the text.
///
/// A problem with the input or the history file becomes a warning rather than an error,
/// so the text is always returned.
/// When `json` is true, `input` is what `zeg listen --json` printed.
package func finish(
  input: String,
  json: Bool = false,
  rules: RuleSet,
  historyPath: String,
  app: String? = nil,
  durationSeconds: Double? = nil,
  platform: Platform = .current,
  date: Date = Date()
) -> FinishResult {
  let (text, transcript, inputWarnings) = readInput(input, json: json)
  var warnings = inputWarnings
  let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !raw.isEmpty else { return FinishResult(output: nil, warnings: []) }

  var duration = durationSeconds
  if let value = duration, !value.isFinite || value < 0 {
    warnings.append(
      "ignoring duration \(value); it must be a finite number of seconds, zero or more")
    duration = nil
  } else if duration == 0 {
    duration = 0  // records -0.0 as 0
  }

  let app = app?.trimmingCharacters(in: .whitespacesAndNewlines)
  let record = HistoryRecord(
    raw: raw,
    transcript: transcript,
    rules: rules,
    app: app?.isEmpty == false ? app : nil,
    durationSeconds: duration,
    warnings: warnings,
    platform: platform,
    date: date
  )
  do {
    try History(path: historyPath).append(record)
  } catch {
    warnings.append("\(error); the text was not saved to history")
  }
  return FinishResult(output: record.final, warnings: warnings)
}

/// The text in `input`, and with `json` the transcript it came from,
/// keeping whatever text arrived if the JSON is incomplete or isn't JSON at all.
private func readInput(
  _ input: String,
  json: Bool
) -> (text: String, transcript: Transcript?, warnings: [String]) {
  guard json, !input.allSatisfy(\.isWhitespace) else { return (input, nil, []) }
  do {
    // Keep the record within its schema whatever produced the input.
    let transcript = try Transcript.parse(input).droppingInvalidValues()
    return (transcript.text, transcript, [])
  } catch {
    if let partial = Transcript.text(ofPartial: input) {
      return (
        partial, nil,
        ["the input is not a whole zeg listen --json transcript; keeping only its text"]
      )
    }
    return (
      input, nil, ["cannot read the input as zeg listen --json output; using it as plain text"]
    )
  }
}
