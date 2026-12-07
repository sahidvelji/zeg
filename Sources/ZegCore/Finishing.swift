import Foundation

/// What `zeg finish` prints, and the problem it worked around.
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

/// Applies `rules` to `input`, appends a history record, and returns the text.
///
/// When `json` is true, `input` is what `zeg listen --json` printed,
/// and anything else throws ``InvalidTranscript``; otherwise `engine` made the text.
/// A history file that can't be written is a warning, so the text is still returned.
package func finish(
  input: String,
  json: Bool = false,
  engine: Engine = .speechTranscriber,
  rules: RuleSet,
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
    text: text, transcript: transcript, engine: engine, rules: rules, historyPath: historyPath,
    app: app,
    durationSeconds: durationSeconds, platform: platform, date: date)
}

/// Applies `rules` to `text`, appends a history record that keeps what `transcript` says
/// about how the text was heard, or else that `engine` made it, and returns the text.
/// A history file that can't be written is a warning, so the text is still returned.
package func finish(
  text: String,
  transcript: Transcript?,
  engine: Engine = .speechTranscriber,
  rules: RuleSet,
  historyPath: String,
  app: String? = nil,
  durationSeconds: Double? = nil,
  platform: Platform = .current,
  date: Date = Date()
) -> FinishResult {
  let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !raw.isEmpty else { return FinishResult(output: nil, warnings: []) }

  let app = app?.trimmingCharacters(in: .whitespacesAndNewlines)
  let record = HistoryRecord(
    raw: raw,
    transcript: transcript,
    engine: engine,
    rules: rules,
    app: app?.isEmpty == false ? app : nil,
    // Records -0.0 as 0.
    durationSeconds: durationSeconds.map { $0 == 0 ? 0 : $0 },
    platform: platform,
    date: date
  )
  do {
    try History(path: historyPath).append(record)
  } catch {
    return FinishResult(
      output: record.final, warnings: ["\(error); the text was not saved to history"])
  }
  return FinishResult(output: record.final, warnings: [])
}
