import Foundation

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
  /// Problems zeg worked around for this dictation, such as a rule file that failed to load.
  package var warnings: [String]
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
  /// Each engine's finalized segments, with every word's confidence and timing,
  /// keyed by engine name, when known.
  package var segments: [String: [Segment]]?

  /// The record's JSON field names, which schemas/history-record.schema.json describes.
  package enum CodingKeys: String, CodingKey, CaseIterable {
    case id, ts, primary, outputs, final, app, replacements, warnings, locale, microphones
    case segments
    case durationSeconds = "duration_s"
    case zegVersion = "zeg_version"
    case macOSVersion = "macos_version"
    case macOSBuild = "macos_build"
  }

  /// The engine `zeg listen` uses.
  package static let speechTranscriber = "speechtranscriber"

  /// Applies `rules` to the primary engine's raw text and builds the record,
  /// taking the engine, locale, microphones and segments from `transcript` when given.
  package init(
    raw: String,
    transcript: Transcript? = nil,
    rules: RuleSet,
    app: String? = nil,
    durationSeconds: Double? = nil,
    warnings: [String] = [],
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
    self.warnings = warnings
    zegVersion = platform.zegVersion
    macOSVersion = platform.macOSVersion
    macOSBuild = platform.macOSBuild
    locale = transcript?.locale
    microphones = transcript?.microphones
    segments = transcript.map { [$0.engine: $0.segments] }
  }

  /// The record as one line of JSON, without the trailing newline.
  package func jsonLine() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(self), as: UTF8.self)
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

    var line = Array((try record.jsonLine() + "\n").utf8)
    let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw HistoryError.cannotOpen(path, errno) }
    defer { close(fd) }
    // Keep the file private even if it was created with a looser mode.
    fchmod(fd, 0o600)
    // Another zeg appending at the same moment waits, so a failed write
    // truncates only this record. The lock is released when fd is closed.
    while flock(fd, LOCK_EX) != 0, errno == EINTR {}

    var status = stat()
    guard fstat(fd, &status) == 0 else { throw HistoryError.cannotWrite(path, errno) }
    // A crash can leave a last line with no line break; start a new line
    // so the record isn't glued onto it. If the last byte can't be read,
    // start one anyway rather than lose the record: readers skip blank lines.
    if status.st_size > 0, (try? lastByte(at: status.st_size - 1)) != UInt8(ascii: "\n") {
      line.insert(UInt8(ascii: "\n"), at: 0)
    }
    do {
      try writeAll(line, to: fd)
    } catch {
      // Never leave half a line for the next record to be glued onto.
      ftruncate(fd, status.st_size)
      throw error
    }
    // F_FULLFSYNC also flushes the drive's cache; fall back to fsync where unsupported.
    guard fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 else {
      throw HistoryError.cannotWrite(path, errno)
    }
  }

  /// The byte at `offset`, read through a descriptor of its own,
  /// since the one appending is write-only so a file that isn't readable can still be repaired.
  private func lastByte(at offset: off_t) throws -> UInt8? {
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { throw HistoryError.cannotOpen(path, errno) }
    defer { close(fd) }
    return try readBytes(1, at: offset, from: fd).first
  }

  /// The newest record's `final` text, or nil if the file is missing or holds no records.
  ///
  /// Only the end of the file is read, `chunkSize` bytes at a time,
  /// since records carry word detail and the file is kept forever.
  /// Only `final` is decoded, so a record from another zeg version still reads.
  /// A newest line longer than `maxRecordLength` bytes, counting the blanks after it,
  /// is not a record.
  package func newestFinal(
    chunkSize: Int = 64 * 1024,
    maxRecordLength: Int = 16 * 1024 * 1024
  ) throws -> String? {
    precondition(chunkSize > 0, "chunkSize must be positive")
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else {
      if errno == ENOENT { return nil }
      throw HistoryError.cannotOpen(path, errno)
    }
    defer { close(fd) }
    let size = lseek(fd, 0, SEEK_END)
    guard size >= 0 else { throw HistoryError.cannotRead(path, errno) }

    func line(before end: off_t) throws -> Line? {
      try lastLine(before: end, in: fd, chunkSize: chunkSize, maxLength: maxRecordLength)
    }
    guard let newest = try line(before: size) else { return nil }
    if let final = Self.decodeFinal(newest.bytes) { return final }
    // A line with no line break after it was cut short by a crash while it was written,
    // before zeg printed it, so the record before it is the newest dictation that was.
    if !newest.isTerminated {
      guard let previous = try line(before: newest.start) else { return nil }
      if let final = Self.decodeFinal(previous.bytes) { return final }
    }
    throw HistoryError.malformedRecord(path)
  }

  private static func decodeFinal(_ line: [UInt8]) -> String? {
    struct FinalText: Decodable { let final: String }
    return try? JSONDecoder().decode(FinalText.self, from: Data(line)).final
  }

  /// A line of the history file, without its line break or trailing blanks.
  private struct Line {
    var bytes: [UInt8]
    /// The file offset of its first byte.
    var start: off_t
    /// Whether a line break follows it.
    var isTerminated: Bool
  }

  /// The last line before offset `end` that isn't blank, or nil if there is none.
  ///
  /// Scans backwards for the line's last non-blank byte, then for the line break before it,
  /// looking at each byte once, and reads the line itself at the end.
  /// The line and the blanks after it must fit in `maxLength` bytes,
  /// so a damaged file can't make it read far.
  private func lastLine(
    before end: off_t,
    in fd: Int32,
    chunkSize: Int,
    maxLength: Int
  ) throws -> Line? {
    var offset = end
    // File offsets just past the line's last non-blank byte, and of its first byte.
    var lineEnd: off_t?
    var lineStart: off_t = 0
    var isTerminated = false
    search: while offset > 0 {
      let count = Int(min(off_t(chunkSize), offset))
      offset -= off_t(count)
      let chunk = try readBytes(count, at: offset, from: fd)
      for index in chunk.indices.reversed() {
        let byte = chunk[index]
        if lineEnd == nil {
          if !Self.isBlank(byte) {
            lineEnd = offset + off_t(index) + 1
          } else if byte == UInt8(ascii: "\n") {
            isTerminated = true
          }
        } else if byte == UInt8(ascii: "\n") {
          lineStart = offset + off_t(index) + 1
          break search
        }
      }
      if end - offset > maxLength { throw HistoryError.malformedRecord(path) }
    }
    guard let lineEnd else { return nil }
    guard end - lineStart <= maxLength else { throw HistoryError.malformedRecord(path) }
    return Line(
      bytes: try readBytes(Int(lineEnd - lineStart), at: lineStart, from: fd),
      start: lineStart,
      isTerminated: isTerminated
    )
  }

  private static func isBlank(_ byte: UInt8) -> Bool {
    byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") || byte == UInt8(ascii: " ")
      || byte == UInt8(ascii: "\t")
  }

  /// Reads exactly `count` bytes starting at `offset`.
  private func readBytes(_ count: Int, at offset: off_t, from fd: Int32) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: count)
    var filled = 0
    while filled < count {
      let got = bytes.withUnsafeMutableBytes { buffer in
        pread(fd, buffer.baseAddress?.advanced(by: filled), count - filled, offset + off_t(filled))
      }
      if got < 0 {
        if errno == EINTR { continue }
        throw HistoryError.cannotRead(path, errno)
      }
      // The file shrank while reading, though history is only ever appended to.
      guard got > 0 else { throw HistoryError.changedWhileReading(path) }
      filled += got
    }
    return bytes
  }

  private func writeAll(_ bytes: [UInt8], to fd: Int32) throws {
    var offset = 0
    while offset < bytes.count {
      let written = bytes.withUnsafeBytes { buffer in
        write(fd, buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
      }
      if written < 0 {
        if errno == EINTR { continue }
        throw HistoryError.cannotWrite(path, errno)
      }
      offset += written
    }
  }
}

package enum HistoryError: Error, Equatable, CustomStringConvertible {
  case cannotOpen(String, Int32)
  case cannotWrite(String, Int32)
  case cannotRead(String, Int32)
  case malformedRecord(String)
  case changedWhileReading(String)

  package var description: String {
    switch self {
    case .cannotOpen(let path, let code):
      "cannot open \(path): \(String(cString: strerror(code)))"
    case .cannotWrite(let path, let code):
      "cannot write \(path): \(String(cString: strerror(code)))"
    case .cannotRead(let path, let code):
      "cannot read \(path): \(String(cString: strerror(code)))"
    case .malformedRecord(let path):
      "the newest record in \(path) is not a zeg history record"
    case .changedWhileReading(let path):
      "\(path) shrank while zeg was reading it"
    }
  }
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
