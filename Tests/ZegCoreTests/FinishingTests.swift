import Foundation
import Testing
import ZegCore

@Suite struct FinishingTests {
  /// A config whose rule file and history live in a fresh temporary directory.
  private func setUp(rules: String = "dynamo db\tDynamoDB") throws -> (Config, String) {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "zeg-tests-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try rules.write(toFile: directory + "/rules.tsv", atomically: true, encoding: .utf8)
    let config = Config(
      locale: "en-CA",
      replacements: [directory + "/rules.tsv"],
      history: directory + "/history.jsonl"
    )
    return (config, directory + "/history.jsonl")
  }

  private func historyLines(_ path: String) throws -> [Substring] {
    try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
  }

  private func onlyRecord(_ path: String) throws -> HistoryRecord {
    let lines = try historyLines(path)
    #expect(lines.count == 1)
    return try JSONDecoder().decode(HistoryRecord.self, from: Data(try #require(lines.first).utf8))
  }

  @Test func appliesRulesSavesTheRecordAndReturnsTheText() throws {
    let (config, history) = try setUp()
    let result = try finish(
      input: "  I use dynamo db.\n", rules: try config.loadRules(), historyPath: history)
    #expect(result == FinishResult(output: "I use DynamoDB.", warnings: []))
    #expect(try historyLines(history).count == 1)
  }

  @Test func warnsAndReturnsTheTextWhenHistoryCantBeWritten() throws {
    let (config, history) = try setUp()
    // A directory where the history file should be can't be opened for writing.
    try FileManager.default.createDirectory(atPath: history, withIntermediateDirectories: true)
    let result = try finish(
      input: "I use dynamo db.", rules: try config.loadRules(), historyPath: history)
    #expect(result.output == "I use DynamoDB.")
    #expect(
      result.warnings == [
        "cannot write \(history): Is a directory; the text was not saved to history"
      ])
  }

  @Test(arguments: ["", "  \n\t"])
  func ignoresEmptyInput(input: String) throws {
    let (config, history) = try setUp()
    #expect(
      try finish(input: input, rules: try config.loadRules(), historyPath: history).output == nil)
    #expect(!FileManager.default.fileExists(atPath: history))
  }

  @Test func recordsTheRuleBehindEachReplacementAndThePlatform() throws {
    let (config, history) = try setUp()
    _ = try finish(
      input: "I use dynamo db.", rules: try config.loadRules(), historyPath: history,
      platform: testPlatform)
    let record = try onlyRecord(history)
    #expect(
      record.replacements.map(\.rule) == [
        Rule(heard: "dynamo db", meant: "DynamoDB", regex: false, file: config.replacements[0])
      ])
    #expect(record.zegVersion == "0.3.0")
    #expect(record.macOSVersion == "26.1.0")
    #expect(record.macOSBuild == "25B78")
  }

  @Test func recordsHowAJSONTranscriptWasHeard() throws {
    let (config, history) = try setUp(rules: "far gate\tFargate")
    let result = try finish(
      input: try testTranscript.jsonLine() + "\n", json: true, rules: try config.loadRules(),
      historyPath: history)
    #expect(result == FinishResult(output: "Deploy the Fargate service.", warnings: []))
    let record = try onlyRecord(history)
    #expect(record.primary == "speechtranscriber")
    #expect(record.outputs == ["speechtranscriber": "Deploy the Fargate service."])
    #expect(record.locale == "en-CA")
    #expect(record.microphones == ["Made-up Microphone"])
    #expect(record.voiceProcessing == true)
    #expect(record.segments == ["speechtranscriber": testTranscript.segments])
  }

  @Test func recordsTheEngineTheTranscriptNames() throws {
    let (config, history) = try setUp()
    var transcript = testTranscript
    transcript.engine = "dictationtranscriber"
    _ = try finish(
      input: try transcript.jsonLine(), json: true, rules: try config.loadRules(),
      historyPath: history)
    let record = try onlyRecord(history)
    #expect(record.primary == "dictationtranscriber")
    #expect(Array(record.outputs.keys) == ["dictationtranscriber"])
    #expect(record.segments.map { Array($0.keys) } == ["dictationtranscriber"])
  }

  @Test func recordsTheEngineGivenForPlainText() throws {
    let (config, history) = try setUp()
    _ = try finish(
      input: "I use dynamo db.", engine: .devin, rules: try config.loadRules(),
      historyPath: history)
    let record = try onlyRecord(history)
    #expect(record.primary == "devin")
    #expect(record.outputs == ["devin": "I use dynamo db."])
    #expect(record.final == "I use DynamoDB.")
    #expect(record.segments == nil)
  }

  @Test(arguments: [
    "I use dynamo db.", #"{"text":"I use dynamo db.","engine":"speechtranscriber"}"#,
  ])
  func rejectsInputThatIsNotATranscript(input: String) throws {
    let (config, history) = try setUp()
    #expect(throws: InvalidTranscript.self) {
      try finish(input: input, json: true, rules: try config.loadRules(), historyPath: history)
    }
    #expect(!FileManager.default.fileExists(atPath: history))
  }

  @Test(arguments: [true, false])
  func savesNothingForAnEmptyJSONTranscript(emptyInput: Bool) throws {
    let (config, history) = try setUp()
    var transcript = testTranscript
    transcript.text = "  "
    let input = emptyInput ? "\n" : try transcript.jsonLine()
    let result = try finish(
      input: input, json: true, rules: try config.loadRules(), historyPath: history)
    #expect(result == FinishResult(output: nil, warnings: []))
    #expect(!FileManager.default.fileExists(atPath: history))
  }

  @Test(arguments: ["", "  ", "\n"])
  func dropsAnEmptyApp(app: String) throws {
    let (config, history) = try setUp()
    _ = try finish(input: "hello", rules: try config.loadRules(), historyPath: history, app: app)
    #expect(try onlyRecord(history).app == nil)
  }

  @Test func trimsTheApp() throws {
    let (config, history) = try setUp()
    _ = try finish(
      input: "hello", rules: try config.loadRules(), historyPath: history,
      app: " com.example.editor\n")
    #expect(try onlyRecord(history).app == "com.example.editor")
  }

  @Test func keepsTheTextWhenHistoryCantBeWritten() throws {
    let (config, _) = try setUp()
    let result = try finish(
      input: "I use dynamo db.", rules: try config.loadRules(),
      historyPath: "/dev/null/history.jsonl")
    #expect(result.output == "I use DynamoDB.")
    #expect(result.warnings.count == 1)
  }

  @Test(arguments: [0.0, -0.0])
  func recordsAZeroDurationAsZero(seconds: Double) throws {
    let (config, history) = try setUp()
    let result = try finish(
      input: "hello", rules: try config.loadRules(), historyPath: history, durationSeconds: seconds)
    #expect(result.warnings.isEmpty)
    #expect(try historyLines(history)[0].contains(#""duration_s":0,"#))
  }

  @Test func givesTheUnchangedTextOfPlainOrJSONInput() throws {
    #expect(unchangedText(of: "  I use dynamo db.\n") == "I use dynamo db.")
    #expect(unchangedText(of: try testTranscript.jsonLine(), json: true) == testTranscript.text)
    #expect(unchangedText(of: "not json", json: true) == "")
  }
}
