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
    #expect(try historyLines(history).count == 1)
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
    #expect(try !historyLines(history)[0].contains("duration_s"))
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
