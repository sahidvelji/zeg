import Foundation

/// What the accuracy report reads of a history record.
package struct DictationText: Decodable, Equatable, Sendable {
  package var id: String
  package var primary: String
  package var outputs: [String: String]
  package var final: String
  package var locale: String?
  package var microphones: [String]?

  package init(_ record: HistoryRecord) {
    id = record.id
    primary = record.primary
    outputs = record.outputs
    final = record.final
    locale = record.locale
    microphones = record.microphones
  }
}

/// How one engine did on the reviewed dictations with one locale and microphone,
/// scored against their corrections.
package struct AccuracyRow: Equatable, Sendable {
  package var locale: String
  package var microphone: String
  /// An engine name, or the primary engine's name with `+rules` for the final text.
  package var engine: String
  /// Reviewed dictations with text from this engine.
  package var dictations = 0
  /// Words in their corrected text.
  package var words = 0
  /// Words substituted, deleted or inserted to turn the engine's text into the corrected text.
  package var wordErrors = 0
  /// Corrected phrases: changes in their corrections that change words,
  /// not only punctuation or case.
  package var phrases = 0
  /// Corrected phrases the engine got right: its words have the meant words
  /// at least as often as the corrected text, and the heard words no more often.
  package var phrasesRight = 0

  package init(
    locale: String, microphone: String, engine: String, dictations: Int = 0, words: Int = 0,
    wordErrors: Int = 0, phrases: Int = 0, phrasesRight: Int = 0
  ) {
    self.locale = locale
    self.microphone = microphone
    self.engine = engine
    self.dictations = dictations
    self.words = words
    self.wordErrors = wordErrors
    self.phrases = phrases
    self.phrasesRight = phrasesRight
  }

  /// The suffix marking the row for the final text, after replacement rules.
  package static let rulesSuffix = "+rules"

  /// Whether this is the row for the final text, which corrections fix,
  /// so it gets no phrase right by construction.
  package var isRules: Bool { engine.hasSuffix(Self.rulesSuffix) }
}

/// Scores each engine's raw text, and the final text, of every reviewed dictation
/// against its correction, grouped by locale, microphone and engine and sorted by them.
///
/// Every correction must belong to the history record it is paired with.
package func accuracy(of reviewed: [(DictationText, CorrectionRecord)]) -> [AccuracyRow] {
  var rows: [[String]: AccuracyRow] = [:]
  for (history, correction) in reviewed {
    let locale = history.locale ?? "unknown"
    let microphones = (history.microphones ?? []).joined(separator: " + ")
    let microphone = microphones.isEmpty ? "unknown" : microphones
    let reference = words(correction.corrected)
    let phrases = correction.changes.filter { words($0.heard) != words($0.meant) }
    let texts =
      history.outputs.map { ($0.key, $0.value) }
      + [(history.primary + AccuracyRow.rulesSuffix, history.final)]
    for (engine, text) in texts {
      let heard = words(text)
      let key = [locale, microphone, engine]
      var row = rows[key] ?? AccuracyRow(locale: locale, microphone: microphone, engine: engine)
      row.dictations += 1
      row.words += reference.count
      row.wordErrors += editDistance(heard, reference)
      row.phrases += phrases.count
      row.phrasesRight +=
        phrases.filter { change in
          let meant = words(change.meant)
          let wrong = words(change.heard)
          return count(meant, in: heard) >= count(meant, in: reference)
            && count(wrong, in: heard) <= count(wrong, in: reference)
        }.count
      rows[key] = row
    }
  }
  return rows.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.value)
}

/// How often `phrase` occurs as consecutive words in `words`, overlaps included;
/// never for an empty phrase.
private func count(_ phrase: [String], in words: [String]) -> Int {
  guard !phrase.isEmpty, phrase.count <= words.count else { return 0 }
  return (0...(words.count - phrase.count)).count {
    words[$0..<($0 + phrase.count)].elementsEqual(phrase)
  }
}

/// The words of `text`, split on whitespace, lowercased and trimmed of punctuation,
/// with curly apostrophes made straight, so engines are compared on words alone.
package func words(_ text: String) -> [String] {
  text.split(whereSeparator: \.isWhitespace)
    .map {
      $0.lowercased().replacing("\u{2019}", with: "'")
        .trimmingCharacters(in: .punctuationCharacters)
    }
    .filter { !$0.isEmpty }
}

/// The fewest words substituted, deleted or inserted to turn `source` into `target`.
package func editDistance(_ source: [String], _ target: [String]) -> Int {
  var previous = Array(0...target.count)
  for (row, word) in source.enumerated() {
    var current = [row + 1]
    for (column, other) in target.enumerated() {
      current.append(
        min(
          previous[column] + (word == other ? 0 : 1), previous[column + 1] + 1, current[column] + 1)
      )
    }
    previous = current
  }
  return previous[target.count]
}

/// Pairs every history record in the file at `historyPath` with its latest correction
/// in the file at `correctionsPath` and scores them.
///
/// Corrections of records no longer in history are left out.
package func accuracy(historyPath: String, correctionsPath: String) throws -> [AccuracyRow] {
  let corrections = try latestCorrections(path: correctionsPath)
  let history = try History(path: historyPath).texts(ids: Set(corrections.keys))
  return accuracy(
    of: history.values.compactMap { record in corrections[record.id].map { (record, $0) } })
}

/// Formats `rows` as a plain-text table with a header,
/// or says there is nothing to report when there are no rows.
package func accuracyTable(_ rows: [AccuracyRow]) -> String {
  guard !rows.isEmpty else { return "No reviewed dictations." }
  let header = ["locale", "microphone", "engine", "dictations", "words", "WER", "right"]
  let cells =
    [header]
    + rows.map { row in
      [
        row.locale, row.microphone, row.engine, String(row.dictations), String(row.words),
        row.words == 0
          ? "-" : String(format: "%.1f%%", 100 * Double(row.wordErrors) / Double(row.words)),
        row.isRules ? "-" : "\(row.phrasesRight)/\(row.phrases)",
      ]
    }
  let widths = header.indices.map { column in cells.map { $0[column].count }.max() ?? 0 }
  return cells.map { line in
    line.enumerated().map { column, cell in
      let padding = String(repeating: " ", count: widths[column] - cell.count)
      // Text columns line up on the left, numbers on the right.
      return column < 3 ? cell + padding : padding + cell
    }
    .joined(separator: "  ")
    .replacing(/\s+$/, with: "")
  }
  .joined(separator: "\n")
}
