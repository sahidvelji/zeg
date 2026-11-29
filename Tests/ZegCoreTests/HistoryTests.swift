import Foundation
import Testing
import ZegCore

@Suite struct HistoryRecordTests {
  @Test func appliesRulesAndRecordsTheReplacements() throws {
    let rules = try RuleSet(files: [(source: "r.tsv", contents: "dynamo db\tDynamoDB")])
    let record = HistoryRecord(
      raw: "I use dynamo db daily.",
      rules: rules,
      app: "com.example.editor",
      durationSeconds: 4.5,
      date: Date(timeIntervalSince1970: 1_800_000_000),
      timeZone: try #require(TimeZone(secondsFromGMT: -5 * 3600)),
      id: "0190b5d2-0000-7000-8000-000000000000"
    )
    #expect(
      try record.jsonLine()
        == """
        {"app":"com.example.editor","duration_s":4.5,"final":"I use DynamoDB daily.",\
        "id":"0190b5d2-0000-7000-8000-000000000000","outputs":{"speechtranscriber":\
        "I use dynamo db daily."},"primary":"speechtranscriber","replacements":[["dynamo db",\
        "DynamoDB"]],"ts":"2027-01-15T03:00:00-05:00"}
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

  @Test func omitsUnknownAppAndDuration() throws {
    let record = HistoryRecord(raw: "hello", rules: try RuleSet(files: []), id: "x")
    let line = try record.jsonLine()
    #expect(!line.contains("\"app\""))
    #expect(!line.contains("duration_s"))
    #expect(line.contains("\"replacements\":[]"))
  }
}

@Suite struct HistoryFileTests {
  fileprivate func temporaryPath() -> String {
    FileManager.default.temporaryDirectory
      .appending(path: "zeg-tests-\(UUID().uuidString)/zeg/history.jsonl").path
  }

  @Test func appendsOneLinePerRecordToAPrivateFile() throws {
    let path = temporaryPath()
    let history = History(path: path)
    let rules = try RuleSet(files: [])
    try history.append(HistoryRecord(raw: "first", rules: rules))
    try history.append(HistoryRecord(raw: "second", rules: rules))

    let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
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
