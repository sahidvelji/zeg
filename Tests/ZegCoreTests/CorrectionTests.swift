import Foundation
import Testing
import ZegCore

@Suite struct ChangeTests {
  @Test func parsesOneChangePerLineSkippingBlankLines() throws {
    let changes = try Change.parse("far gate\tFargate\n\n  \nsee you\t\n")
    #expect(
      changes == [Change(heard: "far gate", meant: "Fargate"), Change(heard: "see you", meant: "")]
    )
  }

  @Test func acceptsEmptyInput() throws {
    #expect(try Change.parse("") == [])
  }

  @Test(arguments: [
    ("far gate Fargate", "line 1: expected heard<TAB>meant with exactly one tab"),
    ("a\tb\n\na\tb\tc", "line 3: expected heard<TAB>meant with exactly one tab"),
    ("\tFargate", "line 1: the heard text is empty"),
  ])
  func rejectsMalformedLines(text: String, reason: String) {
    #expect(throws: CorrectionError(reason)) { try Change.parse(text) }
  }

  @Test func roundTripsAsATwoElementArray() throws {
    let change = Change(heard: "far gate", meant: "Fargate")
    #expect(try change.jsonLine() == #"["far gate","Fargate"]"#)
    let decoded = try JSONDecoder().decode(Change.self, from: Data(#"["a","b"]"#.utf8))
    #expect(decoded == Change(heard: "a", meant: "b"))
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(Change.self, from: Data(#"["a","b","c"]"#.utf8))
    }
  }
}

@Suite struct CorrectionRecordTests {
  private let history = HistoryRecord(
    raw: "Ship the far gate task, then the far gate service.",
    rules: try! RuleSet(files: []),
    id: "0190b5d2-0000-7000-8000-000000000000"
  )

  @Test func replacesEveryOccurrenceInOrder() throws {
    let record = try CorrectionRecord(
      correcting: history,
      changes: [
        Change(heard: "far gate", meant: "Fargate"), Change(heard: "task", meant: "job"),
      ],
      source: "review",
      platform: testPlatform,
      date: Date(timeIntervalSince1970: 1_800_000_000),
      timeZone: try #require(TimeZone(secondsFromGMT: -5 * 3600))
    )
    #expect(
      try record.jsonLine()
        == """
        {"changes":[["far gate","Fargate"],["task","job"]],\
        "corrected":"Ship the Fargate job, then the Fargate service.",\
        "id":"0190b5d2-0000-7000-8000-000000000000","source":"review",\
        "ts":"2027-01-15T03:00:00-05:00","zeg_version":"0.3.0"}
        """
    )
  }

  @Test func recordsAReviewWithNoChanges() throws {
    let record = try CorrectionRecord(correcting: history, changes: [], source: "manual")
    #expect(record.corrected == history.final)
    #expect(record.changes.isEmpty)
  }

  @Test func rejectsTextNotInTheFinalText() {
    #expect(
      throws: CorrectionError(
        "\"Far gate\" is not in the final text of 0190b5d2-0000-7000-8000-000000000000")
    ) {
      try CorrectionRecord(
        correcting: history, changes: [Change(heard: "Far gate", meant: "Fargate")],
        source: "manual")
    }
  }
}

@Suite struct CorrectTests {
  private func temporaryDirectory() -> String {
    FileManager.default.temporaryDirectory.appending(path: "zeg-tests-\(UUID().uuidString)").path
  }

  @Test func appendsACorrectionToAPrivateFile() throws {
    let directory = temporaryDirectory()
    let rules = try RuleSet(files: [])
    let target = HistoryRecord(raw: "Deploy it to far gate.", rules: rules)
    try History(path: directory + "/history.jsonl").append(
      HistoryRecord(raw: "Another made-up line.", rules: rules))
    try History(path: directory + "/history.jsonl").append(target)
    let corrections = directory + "/data/corrections.jsonl"

    for _ in 0..<2 {
      try correct(
        id: target.id, input: "far gate\tFargate\n", source: "manual",
        historyPath: directory + "/history.jsonl", correctionsPath: corrections)
    }

    let lines = try String(contentsOfFile: corrections, encoding: .utf8).split(separator: "\n")
    #expect(lines.count == 2)
    let record = try JSONDecoder().decode(CorrectionRecord.self, from: Data(lines[0].utf8))
    #expect(record.id == target.id)
    #expect(record.corrected == "Deploy it to Fargate.")
    let mode = try FileManager.default.attributesOfItem(atPath: corrections)[.posixPermissions]
    #expect(mode as? Int == 0o600)
  }

  @Test func rejectsAnUnknownId() throws {
    let directory = temporaryDirectory()
    try History(path: directory + "/history.jsonl").append(
      HistoryRecord(raw: "A made-up line.", rules: try RuleSet(files: [])))
    #expect(throws: CorrectionError("no history record has the id x in \(directory)/history.jsonl"))
    {
      try correct(
        id: "x", input: "", source: "manual", historyPath: directory + "/history.jsonl",
        correctionsPath: directory + "/corrections.jsonl")
    }
    #expect(!FileManager.default.fileExists(atPath: directory + "/corrections.jsonl"))
  }

  @Test func rejectsABrokenHistoryLine() throws {
    let directory = temporaryDirectory()
    try appendPrivately("not json", to: directory + "/history.jsonl")
    #expect(
      throws: HistoryReadError(
        path: directory + "/history.jsonl", line: 1, reason: "not a history record")
    ) {
      try History(path: directory + "/history.jsonl").record(id: "x")
    }
  }
}
