import Foundation

/// A fix to one dictation: text it got wrong and what was meant.
package struct Change: Equatable, Sendable {
  /// Text as it appears in the history record's final text.
  package var heard: String
  /// What it should have been. Empty means the text should be deleted.
  package var meant: String

  package init(heard: String, meant: String) {
    self.heard = heard
    self.meant = meant
  }

  /// Parses changes given one per line as `heard<TAB>meant`, skipping blank lines.
  package static func parse(_ text: String) throws -> [Change] {
    var changes: [Change] = []
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    for (index, line) in lines.enumerated() where !line.allSatisfy(\.isWhitespace) {
      let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
      guard columns.count == 2 else {
        throw CorrectionError("line \(index + 1): expected heard<TAB>meant with exactly one tab")
      }
      guard !columns[0].isEmpty else {
        throw CorrectionError("line \(index + 1): the heard text is empty")
      }
      changes.append(Change(heard: String(columns[0]), meant: String(columns[1])))
    }
    return changes
  }
}

/// A change is written as a two-element array, `[heard, meant]`.
extension Change: Codable {
  package init(from decoder: any Decoder) throws {
    var container = try decoder.unkeyedContainer()
    heard = try container.decode(String.self)
    meant = try container.decode(String.self)
    guard container.isAtEnd else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "a change has exactly two elements")
    }
  }

  package func encode(to encoder: any Encoder) throws {
    var container = encoder.unkeyedContainer()
    try container.encode(heard)
    try container.encode(meant)
  }
}

/// A correction or change could not be made.
package struct CorrectionError: Error, Equatable, CustomStringConvertible {
  package let description: String

  package init(_ description: String) {
    self.description = description
  }
}

/// What a history record should have said: a single line of JSON in the corrections file.
///
/// A record with no changes says the dictation was reviewed and was right.
/// Several records may refer to one history record; the latest wins.
/// Like history, records are append-only: add fields, but never rename or remove them.
package struct CorrectionRecord: Codable, Equatable, Sendable {
  /// The id of the history record corrected.
  package var id: String
  /// When the correction was made, in ISO 8601 with the local UTC offset.
  package var ts: String
  /// The history record's final text with every change made.
  package var corrected: String
  /// The changes, in the order they were made.
  package var changes: [Change]
  /// What made the correction, such as `manual` or `review`.
  package var source: String
  /// The zeg version that made the record.
  package var zegVersion: String

  /// The record's JSON field names, which schemas/correction-record.schema.json describes.
  package enum CodingKeys: String, CodingKey, CaseIterable {
    case id, ts, corrected, changes, source
    case zegVersion = "zeg_version"
  }

  /// Makes `changes` to `history`'s final text, in order,
  /// replacing every occurrence of each heard text.
  ///
  /// Each heard text must occur in the final text, exactly and with the same case.
  package init(
    correcting history: HistoryRecord,
    changes: [Change],
    source: String,
    platform: Platform = .current,
    date: Date = Date(),
    timeZone: TimeZone = .current
  ) throws {
    var corrected = history.final
    for change in changes {
      guard history.final.contains(change.heard) else {
        throw CorrectionError("\"\(change.heard)\" is not in the final text of \(history.id)")
      }
      corrected = corrected.replacing(change.heard, with: change.meant)
    }
    id = history.id
    ts = timestamp(date, timeZone: timeZone)
    self.corrected = corrected
    self.changes = changes
    self.source = source
    zegVersion = platform.zegVersion
  }
}

/// Finds the history record with `id` in the file at `historyPath`,
/// makes the changes given in `input`, and appends the correction to `correctionsPath`.
package func correct(
  id: String,
  input: String,
  source: String,
  historyPath: String,
  correctionsPath: String,
  platform: Platform = .current,
  date: Date = Date()
) throws {
  let changes = try Change.parse(input)
  guard let history = try History(path: historyPath).record(id: id) else {
    throw CorrectionError("no history record has the id \(id) in \(historyPath)")
  }
  let record = try CorrectionRecord(
    correcting: history, changes: changes, source: source, platform: platform, date: date)
  try appendPrivately(record.jsonLine(), to: correctionsPath)
}
