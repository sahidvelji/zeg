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
    let result = finish(input: "  I use dynamo db.\n", config: config, historyPath: history)
    #expect(result == FinishResult(output: "I use DynamoDB.", warnings: []))
    #expect(try historyLines(history).count == 1)
  }

  @Test(arguments: ["", "  \n\t"])
  func ignoresEmptyInput(input: String) throws {
    let (config, history) = try setUp()
    #expect(finish(input: input, config: config, historyPath: history).output == nil)
    #expect(!FileManager.default.fileExists(atPath: history))
  }

  @Test func keepsTheTextWhenARuleFileIsBroken() throws {
    let (config, history) = try setUp(rules: "no tab here")
    let result = finish(input: "I use dynamo db.", config: config, historyPath: history)
    #expect(result.output == "I use dynamo db.")
    #expect(result.warnings.count == 1)
    #expect(result.warnings.first?.hasSuffix("; applying no replacement rules") == true)
    // The record says why no rule matched.
    #expect(try onlyRecord(history).warnings == result.warnings)
  }

  @Test func recordsConfigWarningsBeforeItsOwn() throws {
    let (config, history) = try setUp(rules: "no tab here")
    let result = finish(
      input: "hello",
      config: config,
      configWarnings: ["a made-up config warning"],
      historyPath: history
    )
    // The caller shows config warnings itself, so finish returns only its own.
    #expect(result.warnings.count == 1)
    #expect(try onlyRecord(history).warnings == ["a made-up config warning"] + result.warnings)
  }

  @Test func recordsTheRuleBehindEachReplacementAndThePlatform() throws {
    let (config, history) = try setUp()
    _ = finish(
      input: "I use dynamo db.", config: config, historyPath: history, platform: testPlatform)
    let record = try onlyRecord(history)
    #expect(
      record.replacements.map(\.rule) == [
        Rule(heard: "dynamo db", meant: "DynamoDB", regex: false, file: config.replacements[0])
      ])
    #expect(record.warnings.isEmpty)
    #expect(record.zegVersion == "0.3.0")
    #expect(record.macOSVersion == "26.1.0")
    #expect(record.macOSBuild == "25B78")
  }

  @Test func recordsHowAJSONTranscriptWasHeard() throws {
    let (config, history) = try setUp(rules: "far gate\tFargate")
    let result = finish(
      input: try testTranscript.jsonLine() + "\n", json: true, config: config,
      historyPath: history)
    #expect(result == FinishResult(output: "Deploy the Fargate service.", warnings: []))
    let record = try onlyRecord(history)
    #expect(record.primary == "speechtranscriber")
    #expect(record.outputs == ["speechtranscriber": "Deploy the Fargate service."])
    #expect(record.locale == "en-CA")
    #expect(record.microphones == ["Made-up Microphone"])
    #expect(record.segments == ["speechtranscriber": testTranscript.segments])
  }

  @Test func recordsTheEngineTheTranscriptNames() throws {
    let (config, history) = try setUp()
    var transcript = testTranscript
    transcript.engine = "dictationtranscriber"
    _ = finish(
      input: try transcript.jsonLine(), json: true, config: config, historyPath: history)
    let record = try onlyRecord(history)
    #expect(record.primary == "dictationtranscriber")
    #expect(Array(record.outputs.keys) == ["dictationtranscriber"])
    #expect(record.segments.map { Array($0.keys) } == ["dictationtranscriber"])
  }

  @Test func dropsValuesOutsideTheirRange() throws {
    let (config, history) = try setUp()
    var transcript = testTranscript
    transcript.segments = [
      Segment(
        start: -1, end: 2,
        words: [Word(text: "Deploy the Fargate service.", confidence: 1.5, start: -0.5, end: 2)])
    ]
    _ = finish(
      input: try transcript.jsonLine(), json: true, config: config, historyPath: history)
    #expect(
      try onlyRecord(history).segments == [
        "speechtranscriber": [
          Segment(
            start: nil, end: 2, words: [Word(text: "Deploy the Fargate service.", end: 2)])
        ]
      ])
  }

  @Test func usesInputThatIsNotJSONAsPlainText() throws {
    let (config, history) = try setUp()
    let result = finish(
      input: "I use dynamo db.", json: true, config: config, historyPath: history)
    #expect(result.output == "I use DynamoDB.")
    #expect(
      result.warnings == [
        "cannot read the input as zeg listen --json output; using it as plain text"
      ])
    let record = try onlyRecord(history)
    #expect(record.warnings == result.warnings)
    #expect(record.segments == nil)
  }

  @Test func keepsTheTextOfJSONThatIsNotATranscript() throws {
    let (config, history) = try setUp()
    let result = finish(
      input: #"{"text":"I use dynamo db.","engine":"speechtranscriber"}"#, json: true,
      config: config, historyPath: history)
    #expect(result.output == "I use DynamoDB.")
    #expect(
      result.warnings == [
        "the input is not a whole zeg listen --json transcript; keeping only its text"
      ])
    #expect(try onlyRecord(history).segments == nil)
  }

  @Test(arguments: [true, false])
  func savesNothingForAnEmptyJSONTranscript(emptyInput: Bool) throws {
    let (config, history) = try setUp()
    var transcript = testTranscript
    transcript.text = "  "
    let input = emptyInput ? "\n" : try transcript.jsonLine()
    let result = finish(input: input, json: true, config: config, historyPath: history)
    #expect(result == FinishResult(output: nil, warnings: []))
    #expect(!FileManager.default.fileExists(atPath: history))
  }

  @Test(arguments: ["", "  ", "\n"])
  func dropsAnEmptyApp(app: String) throws {
    let (config, history) = try setUp()
    _ = finish(input: "hello", config: config, historyPath: history, app: app)
    #expect(try onlyRecord(history).app == nil)
  }

  @Test func trimsTheApp() throws {
    let (config, history) = try setUp()
    _ = finish(input: "hello", config: config, historyPath: history, app: " com.example.editor\n")
    #expect(try onlyRecord(history).app == "com.example.editor")
  }

  @Test func keepsTheTextWhenHistoryCantBeWritten() throws {
    let (config, _) = try setUp()
    let result = finish(
      input: "I use dynamo db.", config: config, historyPath: "/dev/null/history.jsonl")
    #expect(result.output == "I use DynamoDB.")
    #expect(result.warnings.count == 1)
  }

  @Test(arguments: [
    (Double.nan, "nan"), (.infinity, "inf"), (-.infinity, "-inf"), (-2.5, "-2.5"),
    (-Double.leastNonzeroMagnitude, "-5e-324"),
  ])
  func dropsAnInvalidDuration(seconds: Double, shown: String) throws {
    let (config, history) = try setUp()
    let result = finish(
      input: "hello",
      config: config,
      historyPath: history,
      durationSeconds: seconds
    )
    #expect(result.output == "hello")
    #expect(
      result.warnings == [
        "ignoring duration \(shown); it must be a finite number of seconds, zero or more"
      ])
    let record = try onlyRecord(history)
    #expect(record.durationSeconds == nil)
    #expect(record.warnings == result.warnings)
  }

  @Test(arguments: [0.0, -0.0])
  func recordsAZeroDurationAsZero(seconds: Double) throws {
    let (config, history) = try setUp()
    let result = finish(
      input: "hello", config: config, historyPath: history, durationSeconds: seconds)
    #expect(result.warnings.isEmpty)
    #expect(try historyLines(history)[0].contains(#""duration_s":0,"#))
  }
}
