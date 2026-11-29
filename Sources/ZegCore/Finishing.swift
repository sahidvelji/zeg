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

/// Applies the replacement rules to `input`, appends a history record, and returns the text.
///
/// A problem with the rules or the history file becomes a warning rather than an error,
/// so the text is always returned: losing a dictation is worse than any of those problems.
/// `configWarnings`, from loading the config, are recorded with the rest.
/// When `json` is true, `input` is what `zeg listen --json` printed.
package func finish(
  input: String,
  json: Bool = false,
  config: Config,
  configWarnings: [String] = [],
  historyPath: String,
  app: String? = nil,
  durationSeconds: Double? = nil,
  platform: Platform = .current,
  date: Date = Date()
) -> FinishResult {
  var warnings: [String] = []
  var text = input
  var transcript: Transcript?
  if json, !input.allSatisfy(\.isWhitespace) {
    do {
      // Keep the record within its schema whatever produced the input.
      transcript = try Transcript.parse(input).droppingInvalidValues()
      text = transcript?.text ?? input
    } catch {
      // Keep whatever text arrived rather than lose the dictation.
      if let partial = Transcript.text(ofPartial: input) {
        text = partial
        warnings.append(
          "the input is not a whole zeg listen --json transcript; keeping only its text")
      } else {
        warnings.append(
          "cannot read the input as zeg listen --json output; using it as plain text")
      }
    }
  }
  let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !raw.isEmpty else { return FinishResult(output: nil, warnings: []) }

  let rules: RuleSet
  do {
    rules = try config.loadRules()
  } catch {
    warnings.append("\(error); applying no replacement rules")
    rules = RuleSet.empty
  }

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
    // Every problem so far, including the config's, which the caller has already shown.
    warnings: configWarnings + warnings,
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
