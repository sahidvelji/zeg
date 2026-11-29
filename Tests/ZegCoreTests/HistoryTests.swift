import Foundation
import Testing
import ZegCore

/// A fixed platform, so records don't depend on the machine running the tests.
let testPlatform = Platform(zegVersion: "0.3.0", macOSVersion: "26.1.0", macOSBuild: "25B78")

@Suite struct HistoryRecordTests {
  @Test func appliesRulesAndRecordsTheReplacements() throws {
    let rules = try RuleSet(files: [(source: "r.tsv", contents: "dynamo db\tDynamoDB")])
    let record = HistoryRecord(
      raw: "I use dynamo db daily.",
      rules: rules,
      app: "com.example.editor",
      durationSeconds: 4.5,
      warnings: ["a made-up warning"],
      platform: testPlatform,
      date: Date(timeIntervalSince1970: 1_800_000_000),
      timeZone: try #require(TimeZone(secondsFromGMT: -5 * 3600)),
      id: "0190b5d2-0000-7000-8000-000000000000"
    )
    #expect(
      try record.jsonLine()
        == """
        {"app":"com.example.editor","duration_s":4.5,"final":"I use DynamoDB daily.",\
        "id":"0190b5d2-0000-7000-8000-000000000000","macos_build":"25B78",\
        "macos_version":"26.1.0","outputs":{"speechtranscriber":"I use dynamo db daily."},\
        "primary":"speechtranscriber","replacements":[{"heard":"dynamo db","meant":"DynamoDB",\
        "rule":{"file":"r.tsv","heard":"dynamo db","meant":"DynamoDB","regex":false}}],\
        "ts":"2027-01-15T03:00:00-05:00","warnings":["a made-up warning"],\
        "zeg_version":"0.3.0"}
        """
    )
  }

  @Test func keepsEachRecordOnOneLine() throws {
    let record = HistoryRecord(
      raw: "line one\nline two\u{1} calf\u{E9}",
      rules: try RuleSet(files: []),
      id: "x"
    )
    let line = try record.jsonLine()
    #expect(!line.contains("\n"))
    #expect(line.contains("calf\u{E9}"))
    let decoded = try JSONDecoder().decode(HistoryRecord.self, from: Data(line.utf8))
    #expect(decoded.final == "line one\nline two\u{1} calf\u{E9}")
  }

  @Test func omitsUnknownAppDurationAndBuild() throws {
    var platform = testPlatform
    platform.macOSBuild = nil
    let record = HistoryRecord(
      raw: "hello", rules: try RuleSet(files: []), platform: platform, id: "x")
    let line = try record.jsonLine()
    #expect(!line.contains("\"app\""))
    #expect(!line.contains("duration_s"))
    #expect(!line.contains("macos_build"))
    #expect(line.contains("\"replacements\":[]"))
    #expect(line.contains("\"warnings\":[]"))
  }

  @Test func recordsTheRunningMacOS() throws {
    let current = Platform.current
    #expect(current.zegVersion == zegVersion)
    #expect(current.macOSVersion.wholeMatch(of: /\d+\.\d+\.\d+/) != nil)
    #expect(current.macOSBuild?.wholeMatch(of: /\d+[A-Z]\d+[a-z]?/) != nil)
  }
}

/// A history file path in a new temporary directory.
private func temporaryPath() -> String {
  FileManager.default.temporaryDirectory
    .appending(path: "zeg-tests-\(UUID().uuidString)/zeg/history.jsonl").path
}

@Suite struct HistoryFileTests {
  @Test func appendsOneLinePerRecordToAPrivateFile() throws {
    let path = temporaryPath()
    let history = History(path: path)
    let rules = try RuleSet(files: [])
    try history.append(HistoryRecord(raw: "first", rules: rules))
    try history.append(HistoryRecord(raw: "second", rules: rules))

    let contents = try String(contentsOfFile: path, encoding: .utf8)
    #expect(!contents.contains("\n\n"))
    #expect(contents.hasSuffix("}\n"))
    let lines = contents.split(separator: "\n")
    let decoded = try lines.map {
      try JSONDecoder().decode(HistoryRecord.self, from: Data($0.utf8))
    }
    #expect(decoded.map(\.final) == ["first", "second"])

    let fileMode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
    let directory = (path as NSString).deletingLastPathComponent
    let directoryMode = try FileManager.default.attributesOfItem(atPath: directory)[
      .posixPermissions]
    #expect(fileMode as? Int == 0o600)
    #expect(lines.count == 2)
    #expect(directoryMode as? Int == 0o700)
  }
}

extension HistoryFileTests {
  @Test func tightensALooseExistingFileMode() throws {
    let path = temporaryPath()
    let directory = (path as NSString).deletingLastPathComponent
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: path,
      contents: nil,
      attributes: [.posixPermissions: 0o644]
    )
    try History(path: path).append(HistoryRecord(raw: "text", rules: try RuleSet(files: [])))
    let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
    #expect(mode as? Int == 0o600)
  }
}

@Suite struct NewestFinalTests {
  /// Writes `contents` to a new history file and returns it.
  private func history(_ contents: String) throws -> History {
    let path = temporaryPath()
    let directory = (path as NSString).deletingLastPathComponent
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try contents.write(toFile: path, atomically: true, encoding: .utf8)
    return History(path: path)
  }

  @Test func readsTheNewestAppendedRecord() throws {
    let history = History(path: temporaryPath())
    let rules = try RuleSet(files: [(source: "r.tsv", contents: "dynamo db\tDynamoDB")])
    try history.append(HistoryRecord(raw: "A first line.", rules: rules))
    try history.append(HistoryRecord(raw: "I use dynamo db.", rules: rules))
    #expect(try history.newestFinal() == "I use DynamoDB.")
  }

  @Test func isNilForAMissingFile() throws {
    #expect(try History(path: temporaryPath()).newestFinal() == nil)
  }

  @Test(arguments: ["", "\n", "\n\n  \r\n"])
  func isNilForAFileWithNoRecords(contents: String) throws {
    #expect(try history(contents).newestFinal() == nil)
  }

  @Test func skipsTrailingBlankLines() throws {
    let history = try history(#"{"final":"old"}"# + "\n" + #"{"final":"new"}"# + "\n\n \r\n")
    #expect(try history.newestFinal() == "new")
  }

  @Test func readsAFileWithoutATrailingLineBreak() throws {
    #expect(try history(#"{"final":"only"}"#).newestFinal() == "only")
  }

  @Test func keepsLineBreaksAndUnicodeInTheText() throws {
    let history = try history(#"{"final":"line one\nline two calf\u00e9 \ud83c\udf89"}"# + "\n")
    #expect(try history.newestFinal() == "line one\nline two calf\u{E9} \u{1F389}")
  }

  /// Small chunks make the reader cross chunk boundaries within a record,
  /// within a multi-byte character, and within the blank lines after it.
  @Test(arguments: [1, 2, 3, 7, 64])
  func readsAcrossChunkBoundaries(chunkSize: Int) throws {
    let older = #"{"final":"an older line that is longer than any chunk"}"#
    let newest = #"{"final":"calf\#u{E9} \#u{1F389} newest","words":[1,2,3]}"#
    let history = try history(older + "\n" + newest + "\n\n\n")
    #expect(try history.newestFinal(chunkSize: chunkSize) == "calf\u{E9} \u{1F389} newest")
  }

  @Test func readsARecordWithWindowsLineEndingsOrLeadingSpaces() throws {
    #expect(
      try history(#"{"final":"old"}"# + "\r\n" + #"{"final":"new"}"# + "\r\n").newestFinal()
        == "new")
    #expect(try history(#"{"final":"old"}"# + "\n  " + #"{"final":"new"}"#).newestFinal() == "new")
  }

  @Test(arguments: [1, 4, 64])
  func rejectsANewestLineLongerThanTheLimit(chunkSize: Int) throws {
    // The line break after the record counts, so the limit is 23 bytes.
    let history = try history(#"{"final":"old"}"# + "\n" + #"{"final":"0123456789"}"# + "\n")
    #expect(throws: HistoryError.malformedRecord(history.path)) {
      try history.newestFinal(chunkSize: chunkSize, maxRecordLength: 22)
    }
    #expect(try history.newestFinal(chunkSize: chunkSize, maxRecordLength: 23) == "0123456789")
  }

  @Test(arguments: [1, 4, 64])
  func rejectsAnOnlyLineLongerThanTheLimit(chunkSize: Int) throws {
    let history = try history(#"{"final":"0123456789"}"#)
    #expect(throws: HistoryError.malformedRecord(history.path)) {
      try history.newestFinal(chunkSize: chunkSize, maxRecordLength: 21)
    }
    #expect(try history.newestFinal(chunkSize: chunkSize, maxRecordLength: 22) == "0123456789")
  }

  @Test(arguments: [1, 4, 64])
  func rejectsTrailingBlanksBeyondTheLimit(chunkSize: Int) throws {
    let history = try history(#"{"final":"x"}"# + "\n" + String(repeating: "\n", count: 30))
    #expect(throws: HistoryError.malformedRecord(history.path)) {
      try history.newestFinal(chunkSize: chunkSize, maxRecordLength: 20)
    }
  }

  /// A crash while appending leaves a line with no line break after it;
  /// that dictation was never printed, so the one before it is the newest.
  @Test(arguments: [1, 7, 64])
  func skipsALineCutShortByACrash(chunkSize: Int) throws {
    let history = try history(#"{"final":"pasted"}"# + "\n" + #"{"final":"cut sh"#)
    #expect(try history.newestFinal(chunkSize: chunkSize) == "pasted")
  }

  @Test func skipsACutShortLineFollowedOnlyBySpaces() throws {
    let history = try history(#"{"final":"pasted"}"# + "\n" + #"{"final":"cut sh"# + " \t ")
    #expect(try history.newestFinal() == "pasted")
  }

  @Test func rejectsACutShortLineAfterAMalformedRecord() throws {
    let history = try history("not json\n" + #"{"final":"cut sh"#)
    #expect(throws: HistoryError.malformedRecord(history.path)) {
      try history.newestFinal()
    }
  }

  @Test func appendsOnANewLineAfterALineCutShort() throws {
    let history = try history(#"{"final":"pasted"}"# + "\n" + #"{"final":"cut sh"#)
    try history.append(HistoryRecord(raw: "A made-up line.", rules: try RuleSet(files: [])))
    #expect(try history.newestFinal() == "A made-up line.")
    let lines = try String(contentsOfFile: history.path, encoding: .utf8)
      .split(separator: "\n", omittingEmptySubsequences: false)
    #expect(lines.count == 4)
    #expect(lines[1] == #"{"final":"cut sh"#)
    #expect(lines[3] == "")
  }

  @Test func isNilWhenTheOnlyLineWasCutShort() throws {
    #expect(try history(#"{"final":"cut sh"#).newestFinal() == nil)
  }

  @Test func readsOnlyFinalSoOtherFieldsMayChange() throws {
    let history = try history(#"{"final":"text","id":7,"something_new":{"a":[1]}}"# + "\n")
    #expect(try history.newestFinal() == "text")
  }

  @Test(arguments: [#"{"final":"half a rec"#, #"{"text":"no final"}"#, "not json"])
  func rejectsAMalformedNewestRecord(line: String) throws {
    let history = try history(#"{"final":"good"}"# + "\n" + line + "\n")
    #expect(throws: HistoryError.malformedRecord(history.path)) {
      try history.newestFinal()
    }
  }
}

@Suite struct UUIDv7Tests {
  @Test func hasVersionSevenAndTheVariantBits() throws {
    let id = makeUUIDv7()
    #expect(
      id.wholeMatch(of: /[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}/)
        != nil)
  }

  @Test func startsWithTheMillisecondTimestamp() {
    let id = makeUUIDv7(date: Date(timeIntervalSince1970: 1_800_000_000.123))
    // 1_800_000_000_123 ms is 0x01A3185C507B.
    #expect(id.hasPrefix("01a3185c-507b-7"))
  }

  @Test func sortsInCreationOrder() {
    let earlier = makeUUIDv7(date: Date(timeIntervalSince1970: 1_800_000_000))
    let later = makeUUIDv7(date: Date(timeIntervalSince1970: 1_800_000_001))
    #expect(earlier < later)
  }
}
