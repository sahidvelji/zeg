import Foundation
import System

/// One dictation in the history file: a single line of JSON.
///
/// Records are append-only and never rewritten, so once zeg leaves 0.x
/// the format must stay compatible: add fields, but never rename or remove them.
package struct HistoryRecord: Codable, Equatable, Sendable {
  /// A UUIDv7, so ids sort by time; corrections refer to records by it.
  package var id: String
  /// When the record was made, in ISO 8601 with the local UTC offset.
  package var ts: String
  /// The engine whose text was used.
  package var primary: String
  /// The raw text from each engine, keyed by engine name,
  /// trimmed of surrounding whitespace: exactly what the rules saw.
  package var outputs: [String: String]
  /// The text after replacement rules: what was pasted.
  package var final: String
  /// The bundle id of the app the text was for, if known.
  package var app: String?
  /// How long the recording lasted, if known.
  package var durationSeconds: Double?
  /// The replacements made, in order, each with the rule that made it.
  package var replacements: [Replacement]
  /// The zeg version that made the record.
  package var zegVersion: String
  /// The macOS version, such as `26.1.0`; the speech model changes with it.
  package var macOSVersion: String
  /// The macOS build, such as `25B78`, which tells apart updates with the same version.
  package var macOSBuild: String?
  /// The locale actually transcribed, as a BCP 47 tag, when known.
  package var locale: String?
  /// The input devices that recorded, in the order used, when known.
  package var microphones: [String]?
  /// Whether all the audio was voice processed, when known.
  package var voiceProcessing: Bool?
  /// Each engine's finalized segments, with every word's confidence and timing,
  /// keyed by engine name, when known.
  package var segments: [String: [Segment]]?

  /// The record's JSON field names, which schemas/history-record.schema.json describes.
  package enum CodingKeys: String, CodingKey, CaseIterable {
    case id, ts, primary, outputs, final, app, replacements, locale, microphones
    case segments
    case voiceProcessing = "voice_processing"
    case durationSeconds = "duration_s"
    case zegVersion = "zeg_version"
    case macOSVersion = "macos_version"
    case macOSBuild = "macos_build"
  }

  /// The engine `zeg listen` uses.
  package static let speechTranscriber = "speechtranscriber"

  /// Applies `rules` to the primary engine's raw text and builds the record,
  /// taking the engine, locale, microphones, voice processing and segments from `transcript` when given.
  package init(
    raw: String,
    transcript: Transcript? = nil,
    rules: RuleSet,
    app: String? = nil,
    durationSeconds: Double? = nil,
    platform: Platform = .current,
    date: Date = Date(),
    timeZone: TimeZone = .current,
    id: String = makeUUIDv7()
  ) {
    let result = rules.apply(to: raw)
    self.id = id
    ts = timestamp(date, timeZone: timeZone)
    primary = transcript?.engine ?? Self.speechTranscriber
    outputs = [primary: raw]
    final = result.text
    self.app = app
    self.durationSeconds = durationSeconds
    replacements = result.replacements
    zegVersion = platform.zegVersion
    macOSVersion = platform.macOSVersion
    macOSBuild = platform.macOSBuild
    locale = transcript?.locale
    microphones = transcript?.microphones
    voiceProcessing = transcript?.voiceProcessing
    segments = transcript.map { [$0.engine: $0.segments] }
  }
}

/// The software a record was made with, which affects what was heard and how rules applied.
package struct Platform: Equatable, Sendable {
  package var zegVersion: String
  package var macOSVersion: String
  package var macOSBuild: String?

  package init(zegVersion: String, macOSVersion: String, macOSBuild: String?) {
    self.zegVersion = zegVersion
    self.macOSVersion = macOSVersion
    self.macOSBuild = macOSBuild
  }

  /// The running zeg and macOS.
  package static let current: Platform = {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    return Platform(
      zegVersion: ZegCore.zegVersion,
      macOSVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
      macOSBuild: sysctlString("kern.osversion")
    )
  }()
}

/// Reads a string value from sysctl, such as `kern.osversion`, or nil if it can't.
private func sysctlString(_ name: String) -> String? {
  var size = 0
  guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
  var buffer = [CChar](repeating: 0, count: size)
  guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
  let value = String(
    decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
  return value.isEmpty ? nil : value
}

/// The append-only history file.
package struct History: Sendable {
  package let path: String

  package init(path: String) {
    self.path = path
  }

  /// Appends `record` as one line and flushes it to disk before returning.
  package func append(_ record: HistoryRecord) throws {
    try appendPrivately(record.jsonLine(), to: path)
  }

  /// Returns the final text of the first record with `id`,
  /// or nil if there is none or no history file.
  ///
  /// Lines before the match must be JSON objects with a string `id`,
  /// and the match must have a string `final`; the first line that doesn't is an error.
  /// Other fields aren't read, so records of any shape work, and lines after the match
  /// aren't read at all.
  package func finalText(id: String) throws -> String? {
    guard FileManager.default.fileExists(atPath: path) else { return nil }
    let text: String
    do {
      text = try String(contentsOfFile: path, encoding: .utf8)
    } catch {
      throw ReadError(path: path, line: nil, reason: "cannot read the history file")
    }
    struct Identified: Decodable { let id: String }
    struct Final: Decodable { let final: String }
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    for (index, line) in lines.enumerated() where !line.isEmpty {
      let data = Data(line.utf8)
      do {
        guard try JSONDecoder().decode(Identified.self, from: data).id == id else { continue }
        return try JSONDecoder().decode(Final.self, from: data).final
      } catch {
        throw ReadError(path: path, line: index + 1, reason: "not a history record")
      }
    }
    return nil
  }

  /// Returns the first record with each of `ids`, keyed by id,
  /// leaving out ids with no record; there are none without a history file.
  ///
  /// Every line must be a history record; the first one that isn't is an error.
  package func records(ids: Set<String>) throws -> [String: HistoryRecord] {
    struct Identified: Decodable { let id: String }
    var found: [String: HistoryRecord] = [:]
    for (number, line) in try readLines(path, kind: "history") {
      let data = Data(line.utf8)
      do {
        // Decode only the id of the other records, which is all that's needed.
        let id = try JSONDecoder().decode(Identified.self, from: data).id
        guard ids.contains(id), found[id] == nil else { continue }
        found[id] = try JSONDecoder().decode(HistoryRecord.self, from: data)
      } catch {
        throw ReadError(path: path, line: number, reason: "not a history record")
      }
    }
    return found
  }
}

/// Returns the non-empty lines of the file at `path` with their line numbers,
/// or none if there is no file; `kind` names the file in errors.
func readLines(_ path: String, kind: String) throws -> [(number: Int, line: Substring)] {
  guard FileManager.default.fileExists(atPath: path) else { return [] }
  let text: String
  do {
    text = try String(contentsOfFile: path, encoding: .utf8)
  } catch {
    throw ReadError(path: path, line: nil, reason: "cannot read the \(kind) file")
  }
  return text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
    .filter { !$0.element.isEmpty }
    .map { (number: $0.offset + 1, line: $0.element) }
}

/// A history or corrections file could not be read.
package struct ReadError: Error, Equatable, CustomStringConvertible {
  package let path: String
  /// The line with the problem, when the problem is in one line.
  package let line: Int?
  package let reason: String

  package init(path: String, line: Int?, reason: String) {
    self.path = path
    self.line = line
    self.reason = reason
  }

  package var description: String {
    "\(path)\(line.map { ":\($0)" } ?? ""): \(reason)"
  }
}

/// Appends `line` and a newline to the file at `path`,
/// flushing it to disk before returning.
///
/// The directory is created private (0700) and the file private (0600),
/// since dictations can contain anything.
package func appendPrivately(_ line: String, to path: String) throws {
  let directory = (path as NSString).deletingLastPathComponent
  try FileManager.default.createDirectory(
    atPath: directory,
    withIntermediateDirectories: true,
    attributes: [.posixPermissions: 0o700]
  )

  do {
    let fd = try FileDescriptor.open(
      FilePath(path), .writeOnly, options: [.append, .create, .closeOnExec],
      permissions: .ownerReadWrite)
    try fd.closeAfter {
      // Keep the file private even if it was created with a looser mode.
      fchmod(fd.rawValue, 0o600)
      _ = try fd.writeAll((line + "\n").utf8)
      // F_FULLFSYNC also flushes the drive's cache; fall back to fsync where unsupported.
      guard fcntl(fd.rawValue, F_FULLFSYNC) == 0 || fsync(fd.rawValue) == 0 else {
        throw Errno(rawValue: errno)
      }
    }
  } catch let error as Errno {
    throw WriteError(path: path, error: error)
  }
}

/// A file could not be written.
package struct WriteError: Error, Equatable, CustomStringConvertible {
  package let path: String
  package let error: Errno

  package var description: String { "cannot write \(path): \(error)" }
}

/// Formats `date` in ISO 8601 with the UTC offset of `timeZone`, as records' ts fields are.
package func timestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
  let formatter = ISO8601DateFormatter()
  formatter.timeZone = timeZone
  return formatter.string(from: date)
}

/// Returns a new UUIDv7 (RFC 9562): a millisecond timestamp followed by random bits,
/// so ids sort in creation order.
package func makeUUIDv7(date: Date = Date()) -> String {
  let milliseconds = UInt64(date.timeIntervalSince1970 * 1000)
  var bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max) }
  for index in 0..<6 {
    bytes[index] = UInt8(truncatingIfNeeded: milliseconds >> (8 * (5 - index)))
  }
  bytes[6] = 0x70 | (bytes[6] & 0x0F)  // version 7
  bytes[8] = 0x80 | (bytes[8] & 0x3F)  // RFC 9562 variant
  let uuid = UUID(
    uuid: (
      bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
      bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
    )
  )
  return uuid.uuidString.lowercased()
}
