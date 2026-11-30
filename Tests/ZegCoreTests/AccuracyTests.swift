import Foundation
import Testing
import ZegCore

@Suite struct AccuracyTests {
  private let rules = try! RuleSet(files: [
    (source: "rules.tsv", contents: "dynamo db\tDynamoDB\n")
  ])

  private func dictation(
    _ raw: String, locale: String? = "en-CA", microphones: [String]? = ["Made-up Mic"]
  ) -> DictationText {
    var record = DictationText(HistoryRecord(raw: raw, rules: rules))
    record.locale = locale
    record.microphones = microphones
    return record
  }

  private func reviewed(_ history: DictationText, _ changes: [Change]) throws -> (
    DictationText, CorrectionRecord
  ) {
    (
      history,
      try CorrectionRecord(
        id: history.id, final: history.final, changes: changes, source: .review)
    )
  }

  private func temporaryDirectory() -> String {
    FileManager.default.temporaryDirectory.appending(path: "zeg-tests-\(UUID().uuidString)").path
  }

  @Test func scoresTheEngineAndTheRules() throws {
    let rows = accuracy(of: [
      try reviewed(
        dictation("Save it in dynamo db, then ship the far gate task."),
        [Change(heard: "far gate", meant: "Fargate")]),
      try reviewed(dictation("A made-up line."), []),
    ])
    #expect(
      rows == [
        AccuracyRow(
          locale: "en-CA", microphone: "Made-up Mic", engine: "speechtranscriber",
          dictations: 2, words: 12, wordErrors: 4, phrases: 1, phrasesRight: 0),
        AccuracyRow(
          locale: "en-CA", microphone: "Made-up Mic", engine: "speechtranscriber+rules",
          dictations: 2, words: 12, wordErrors: 2, phrases: 1, phrasesRight: 0),
      ])
  }

  @Test func comparesEnginesLikeForLike() throws {
    var both = dictation("Ship the far gate task.", microphones: ["Made-up Mic", "Other Mic"])
    both.outputs["shadow"] = "ship the Fargate task"
    let rows = accuracy(of: [
      try reviewed(both, [Change(heard: "far gate", meant: "Fargate")]),
      try reviewed(dictation("A made-up line.", locale: nil, microphones: []), []),
    ])
    #expect(
      rows.map { [$0.locale, $0.microphone, $0.engine] } == [
        ["en-CA", "Made-up Mic + Other Mic", "shadow"],
        ["en-CA", "Made-up Mic + Other Mic", "speechtranscriber"],
        ["en-CA", "Made-up Mic + Other Mic", "speechtranscriber+rules"],
        ["unknown", "unknown", "speechtranscriber"],
        ["unknown", "unknown", "speechtranscriber+rules"],
      ])
    #expect(rows[0].wordErrors == 0)
    #expect(rows[0].phrasesRight == 1)
    #expect(rows[1].phrasesRight == 0)
  }

  @Test func scoresADeletionByWhetherTheHeardWordsAreGone() throws {
    var record = dictation("Well, um, ship it.")
    record.outputs["shadow"] = "Well, ship it."
    let rows = accuracy(of: [try reviewed(record, [Change(heard: "um,", meant: "")])])
    #expect(rows.map(\.phrasesRight) == [1, 0, 0])
  }

  @Test func needsTheMeantWordsAsOftenAsTheCorrectedText() throws {
    // "there" is elsewhere in the text, so having it once is not enough.
    var record = dictation("Leave it their, then walk there.")
    record.outputs["shadow"] = "leave it there then walk there"
    let rows = accuracy(of: [try reviewed(record, [Change(heard: "their", meant: "there")])])
    #expect(rows.map(\.phrasesRight) == [1, 0, 0])
  }

  @Test func needsTheHeardWordsNoMoreOftenThanTheCorrectedText() throws {
    // Dropping a repeated word keeps the meant word, so only losing the repeat counts.
    var record = dictation("I saw the the cat.")
    record.outputs["shadow"] = "I saw the cat."
    let rows = accuracy(of: [try reviewed(record, [Change(heard: "the the", meant: "the")])])
    #expect(rows.map(\.phrasesRight) == [1, 0, 0])
  }

  @Test func ignoresPunctuationOnlyChanges() throws {
    let rows = accuracy(of: [
      try reviewed(dictation("Ship it, then rest"), [Change(heard: "rest", meant: "rest.")])
    ])
    #expect(rows.map(\.phrases) == [0, 0])
    #expect(rows.map(\.wordErrors) == [0, 0])
  }

  @Test func comparesWordsWithoutCaseOrPunctuation() {
    #expect(words("  Ship it,\tthen REST. ") == ["ship", "it", "then", "rest"])
    #expect(words("It\u{2019}s") == ["it's"])
    #expect(editDistance(["a", "b", "c"], ["a", "x", "c", "d"]) == 2)
    #expect(editDistance([], ["a"]) == 1)
  }

  @Test func formatsATable() {
    let table = accuracyTable([
      AccuracyRow(
        locale: "en-CA", microphone: "Made-up Mic", engine: "speechtranscriber",
        dictations: 2, words: 12, wordErrors: 1, phrases: 9, phrasesRight: 3),
      AccuracyRow(
        locale: "en-CA", microphone: "Made-up Mic", engine: "speechtranscriber+rules",
        dictations: 2, words: 12, wordErrors: 0, phrases: 9, phrasesRight: 0),
    ])
    #expect(
      table == """
        locale  microphone   engine                   dictations  words   WER  right
        en-CA   Made-up Mic  speechtranscriber                 2     12  8.3%    3/9
        en-CA   Made-up Mic  speechtranscriber+rules           2     12  0.0%      -
        """)
    #expect(accuracyTable([]) == "No reviewed dictations.")
  }

  @Test func readsTheLatestCorrectionOfEachRecord() throws {
    let directory = temporaryDirectory()
    let history = HistoryRecord(raw: "Ship the far gate task.", rules: rules)
    try History(path: directory + "/history.jsonl").append(history)
    try History(path: directory + "/history.jsonl").append(
      HistoryRecord(raw: "Not reviewed.", rules: rules))
    for changes in [[Change(heard: "far gate", meant: "Fargate")], []] {
      let record = try CorrectionRecord(
        id: history.id, final: history.final, changes: changes, source: .review)
      try appendPrivately(record.jsonLine(), to: directory + "/corrections.jsonl")
    }
    let rows = try accuracy(
      historyPath: directory + "/history.jsonl", correctionsPath: directory + "/corrections.jsonl")
    #expect(rows.map(\.dictations) == [1, 1])
    #expect(rows.map(\.phrases) == [0, 0])
  }

  @Test func skipsACorrectionOfARecordNotInHistory() throws {
    let directory = temporaryDirectory()
    try History(path: directory + "/history.jsonl").append(
      HistoryRecord(raw: "A made-up line.", rules: rules))
    let record = try CorrectionRecord(
      id: "0190b5d2-0000-7000-8000-000000000000", final: "A made-up line.", changes: [],
      source: .review)
    try appendPrivately(record.jsonLine(), to: directory + "/corrections.jsonl")
    let rows = try accuracy(
      historyPath: directory + "/history.jsonl", correctionsPath: directory + "/corrections.jsonl")
    #expect(rows.isEmpty)
  }

  @Test func readsOnlyTheFieldsItNeedsAndRejectsAReviewedRecordWithoutThem() throws {
    let directory = temporaryDirectory()
    let path = directory + "/history.jsonl"
    try appendPrivately(#"{"id":"other"}"#, to: path)
    try appendPrivately(
      #"{"id":"a","primary":"speechtranscriber","outputs":{"speechtranscriber":"A line."},"#
        + #""final":"A line."}"#,
      to: path)
    try appendPrivately(#"{"id":"b","final":"A line."}"#, to: path)
    let history = History(path: path)
    #expect(try history.texts(ids: ["a"])["a"]?.final == "A line.")
    #expect(throws: ReadError(path: path, line: 3, reason: "not a history record")) {
      try history.texts(ids: ["a", "b"])
    }
  }

  @Test func rejectsABrokenCorrectionLine() throws {
    let directory = temporaryDirectory()
    try appendPrivately("{}", to: directory + "/corrections.jsonl")
    #expect(
      throws: ReadError(
        path: directory + "/corrections.jsonl", line: 1, reason: "not a correction record")
    ) {
      try latestCorrections(path: directory + "/corrections.jsonl")
    }
  }
}
