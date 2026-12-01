import Foundation

/// What `zeg finish` prints, and the problem it worked around.
package struct FinishResult: Equatable, Sendable {
  /// The text to print, or nil when the input was empty or the cleanup was interrupted.
  package var output: String?
  /// Problems that didn't stop the dictation, for stderr.
  package var warnings: [String]
  /// The signal that interrupted the cleanup, after which zeg saved the text and should exit.
  package var interruption: Int32?

  package init(output: String?, warnings: [String], interruption: Int32? = nil) {
    self.output = output
    self.warnings = warnings
    self.interruption = interruption
  }
}

/// The input isn't what `zeg listen --json` prints.
package struct InvalidTranscript: Error, CustomStringConvertible {
  package let reason: String

  package var description: String { "the input is not zeg listen --json output: \(reason)" }
}

/// The dictation in `input`, trimmed, with no rules applied: what `zeg finish` prints
/// when it can't load the config or rules, so the dictation isn't lost.
/// Empty when `json` is true and `input` isn't a transcript.
package func unchangedText(of input: String, json: Bool = false) -> String {
  let text = json ? ((try? Transcript.parse(input))?.text ?? "") : input
  return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Applies `rules` to `input`, cleans the result up with `cleanup` if given,
/// appends a history record, and returns the text.
///
/// When `json` is true, `input` is what `zeg listen --json` printed,
/// and anything else throws ``InvalidTranscript``.
/// A history file that can't be written is a warning, so the text is still returned.
package func finish(
  input: String,
  json: Bool = false,
  rules: RuleSet,
  cleanup: Cleanup? = nil,
  historyPath: String,
  app: String? = nil,
  durationSeconds: Double? = nil,
  platform: Platform = .current,
  date: Date = Date()
) throws -> FinishResult {
  var text = input
  var transcript: Transcript?
  if json, !input.allSatisfy(\.isWhitespace) {
    do {
      transcript = try Transcript.parse(input)
    } catch {
      throw InvalidTranscript(reason: "\(error)")
    }
    text = transcript?.text ?? input
  }
  return finish(
    text: text, transcript: transcript, rules: rules, cleanup: cleanup, historyPath: historyPath,
    app: app, durationSeconds: durationSeconds, platform: platform, date: date)
}

/// Applies `rules` to `text`, cleans the result up with `cleanup` if given,
/// appends a history record that keeps what `transcript` says
/// about how the text was heard, and returns the text.
/// A failed cleanup or a history file that can't be written is a warning,
/// so text is still returned: the rules' output if the cleanup failed.
package func finish(
  text: String,
  transcript: Transcript?,
  rules: RuleSet,
  cleanup: Cleanup? = nil,
  historyPath: String,
  app: String? = nil,
  durationSeconds: Double? = nil,
  platform: Platform = .current,
  date: Date = Date()
) -> FinishResult {
  let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !raw.isEmpty else { return FinishResult(output: nil, warnings: []) }

  let app = app?.trimmingCharacters(in: .whitespacesAndNewlines)
  var record = HistoryRecord(
    raw: raw,
    transcript: transcript,
    rules: rules,
    app: app?.isEmpty == false ? app : nil,
    // Records -0.0 as 0.
    durationSeconds: durationSeconds.map { $0 == 0 ? 0 : $0 },
    platform: platform,
    date: date
  )
  var warnings: [String] = []
  var interruption: Int32?
  switch cleanup?.run(on: record.final) {
  case .cleaned(let text):
    record.cleaned = text
  case .failed(let reason):
    warnings.append("\(reason), so the text was not cleaned up")
  case .interrupted(let signal):
    warnings.append("the cleanup was interrupted, so the text was saved but not cleaned up")
    interruption = signal
  case nil:
    break
  }
  do {
    try History(path: historyPath).append(record)
  } catch {
    warnings.append("\(error); the text was not saved to history")
  }
  guard interruption == nil else {
    return FinishResult(output: nil, warnings: warnings, interruption: interruption)
  }
  return FinishResult(output: record.cleaned ?? record.final, warnings: warnings)
}
