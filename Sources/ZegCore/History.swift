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
  /// The text after replacement rules: what was pasted, unless it was cleaned up.
  package var final: String
  /// What the cleanup command made of `final`: what was pasted instead, when cleaned up.
  package var cleaned: String?
  /// Problems that changed what was pasted, such as a failed cleanup, when there were any.
  package var warnings: [String]?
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
    case id, ts, primary, outputs, final, cleaned, warnings, app, replacements, locale
    case microphones, segments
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
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = timeZone
    self.id = id
    ts = formatter.string(from: date)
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
  ///
  /// The directory is created private (0700) and the file private (0600),
  /// since dictations can contain anything.
  package func append(_ record: HistoryRecord) throws {
    let directory = (path as NSString).deletingLastPathComponent
    try FileManager.default.createDirectory(
      atPath: directory,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )

    let line = try record.jsonLine() + "\n"
    do {
      let fd = try FileDescriptor.open(
        FilePath(path), .writeOnly, options: [.append, .create, .closeOnExec],
        permissions: .ownerReadWrite)
      try fd.closeAfter {
        // Keep the file private even if it was created with a looser mode.
        fchmod(fd.rawValue, 0o600)
        _ = try fd.writeAll(line.utf8)
        // F_FULLFSYNC also flushes the drive's cache; fall back to fsync where unsupported.
        guard fcntl(fd.rawValue, F_FULLFSYNC) == 0 || fsync(fd.rawValue) == 0 else {
          throw Errno(rawValue: errno)
        }
      }
    } catch let error as Errno {
      throw HistoryError(path: path, error: error)
    }
  }
}

/// The history file could not be written.
package struct HistoryError: Error, Equatable, CustomStringConvertible {
  package let path: String
  package let error: Errno

  package var description: String { "cannot write \(path): \(error)" }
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
