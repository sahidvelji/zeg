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
  /// Any line ending, `\r\n` included, ends a line.
  package static func parse(_ text: String) throws -> [Change] {
    var changes: [Change] = []
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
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

  /// Where `heard` occurs in `text` as whole words: not touching a letter or digit
  /// at either edge. Case-sensitive.
  func ranges(in text: NSString) throws -> [NSRange] {
    let pattern =
      "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: heard)
      + "(?![\\p{L}\\p{N}])"
    let regex = try NSRegularExpression(pattern: pattern)
    return regex.matches(in: text as String, range: NSRange(location: 0, length: text.length))
      .map(\.range)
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

/// What made a correction.
package enum CorrectionSource: String, Codable, CaseIterable, Sendable {
  /// Someone running `zeg correct` by hand.
  case manual
  /// The review skill.
  case review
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
/// The latest record for a history record replaces any earlier ones.
/// Like history, records are append-only: add fields, but never rename or remove them.
package struct CorrectionRecord: Codable, Equatable, Sendable {
  /// The id of the history record corrected.
  package var id: String
  /// When the correction was made, in ISO 8601 with the local UTC offset.
  package var ts: String
  /// The history record's final text with every change made.
  package var corrected: String
  /// The changes, as given.
  package var changes: [Change]
  /// What made the correction.
  package var source: CorrectionSource
  /// The zeg version that made the record.
  package var zegVersion: String

  /// The record's JSON field names, which schemas/correction-record.schema.json describes.
  package enum CodingKeys: String, CodingKey, CaseIterable {
    case id, ts, corrected, changes, source
    case zegVersion = "zeg_version"
  }

  /// Makes `changes` to `final`, the final text of the history record `id`,
  /// replacing every occurrence of each heard text in one pass.
  ///
  /// Each heard text must occur in `final` as whole words, with the same case,
  /// and must not be listed twice or overlap another change's occurrences.
  package init(
    id: String,
    final: String,
    changes: [Change],
    source: CorrectionSource,
    platform: Platform = .current,
    date: Date = Date(),
    timeZone: TimeZone = .current
  ) throws {
    let text = final as NSString
    var matches: [(range: NSRange, meant: String)] = []
    var owners: [(range: NSRange, heard: String)] = []
    for (index, change) in changes.enumerated() {
      if changes[..<index].contains(where: { $0.heard == change.heard }) {
        throw CorrectionError("\"\(change.heard)\" is listed twice")
      }
      let ranges = try change.ranges(in: text)
      guard !ranges.isEmpty else {
        throw CorrectionError(
          "\"\(change.heard)\" is not in the final text of \(id) as whole words")
      }
      for range in ranges {
        if let other = owners.first(where: { NSIntersectionRange($0.range, range).length > 0 }) {
          throw CorrectionError("\"\(change.heard)\" overlaps \"\(other.heard)\"")
        }
        owners.append((range, change.heard))
        matches.append((range, change.meant))
      }
    }

    var corrected = ""
    var position = 0
    for match in matches.sorted(by: { $0.range.location < $1.range.location }) {
      corrected += text.substring(
        with: NSRange(location: position, length: match.range.location - position))
      corrected += match.meant
      position = NSMaxRange(match.range)
    }
    corrected += text.substring(from: position)

    self.id = id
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
  source: CorrectionSource,
  historyPath: String,
  correctionsPath: String,
  platform: Platform = .current,
  date: Date = Date()
) throws {
  let changes = try Change.parse(input)
  guard let final = try History(path: historyPath).finalText(id: id) else {
    throw CorrectionError("no history record has the id \(id) in \(historyPath)")
  }
  let record = try CorrectionRecord(
    id: id, final: final, changes: changes, source: source, platform: platform, date: date)
  try appendPrivately(record.jsonLine(), to: correctionsPath)
}

/// Returns the latest correction of each history record in the file at `path`, keyed by id:
/// the last line for that id. There are none without a corrections file.
///
/// Every line must be a correction record; the first one that isn't is an error.
package func latestCorrections(path: String) throws -> [String: CorrectionRecord] {
  var latest: [String: CorrectionRecord] = [:]
  for (number, line) in try readLines(path, kind: "corrections") {
    do {
      let record = try JSONDecoder().decode(CorrectionRecord.self, from: Data(line.utf8))
      latest[record.id] = record
    } catch {
      throw ReadError(path: path, line: number, reason: "not a correction record")
    }
  }
  return latest
}
