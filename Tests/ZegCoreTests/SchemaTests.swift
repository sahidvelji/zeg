import Foundation
import Testing
import ZegCore

/// Reads a JSON Schema from the repo's `schemas` directory,
/// found relative to this source file.
private func schema(_ name: String) throws -> [String: Any] {
  let url = URL(filePath: #filePath)
    .deletingLastPathComponent()  // ZegCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // the repo
    .appending(path: "schemas/\(name)")
  let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
  return try #require(object as? [String: Any])
}

private func properties(_ schema: [String: Any]) throws -> [String: [String: Any]] {
  try #require(schema["properties"] as? [String: [String: Any]])
}

/// The JSON Schema type of a value from JSONSerialization.
private func jsonType(_ value: Any) -> String {
  // JSONSerialization gives booleans as NSNumber, so tell them apart first.
  if CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() { return "boolean" }
  return switch value {
  case is String: "string"
  case is [Any]: "array"
  case is [String: Any]: "object"
  default: "number"
  }
}

/// Checks that each field of `object` has the type `schema` gives it.
private func expectTypes(of object: [String: Any], match schema: [String: Any]) throws {
  let properties = try properties(schema)
  for (field, value) in object {
    #expect(properties[field]?["type"] as? String == jsonType(value), "\(field)")
  }
}

@Suite struct ConfigSchemaTests {
  @Test func describesEveryConfigKey() throws {
    let schema = try schema("config.schema.json")
    #expect(Set(try properties(schema).keys) == Set(Config.keys))
    // zeg warns about unknown keys, so the schema rejects them too.
    #expect(schema["additionalProperties"] as? Bool == false)
  }

  @Test func rejectsUserHomePathsLikeZeg() throws {
    let properties = try properties(schema("config.schema.json"))
    let items = try #require(properties["replacements"]?["items"] as? [String: Any])
    for property in [
      items, try #require(properties["history"]), try #require(properties["corrections"]),
    ] {
      let not = try #require(property["not"] as? [String: Any])
      let pattern = try Regex(try #require(not["pattern"] as? String))
      #expect(try pattern.firstMatch(in: "~someone/rules.tsv") != nil)
      #expect(try pattern.firstMatch(in: "~/rules.tsv") == nil)
      #expect(try pattern.firstMatch(in: "~") == nil)
    }
  }

  @Test func givesTheDefaultLocale() throws {
    let locale = try #require(try properties(schema("config.schema.json"))["locale"])
    #expect(locale["default"] as? String == Config.defaults(environment: [:]).locale)
  }

  @Test func givesTheDefaultVoiceProcessing() throws {
    let property = try #require(try properties(schema("config.schema.json"))["voice_processing"])
    #expect(property["default"] as? Bool == Config.defaults(environment: [:]).voiceProcessing)
  }
}

@Suite struct HistoryRecordSchemaTests {
  /// A record with every optional field, or with none of them.
  private func record(full: Bool) throws -> [String: Any] {
    let rules = try RuleSet(files: [
      (source: "/r.tsv", contents: "dynamo db\tDynamoDB\ndai(ly)\tdai$1\tregex")
    ])
    var platform = testPlatform
    if !full { platform.macOSBuild = nil }
    let line = try HistoryRecord(
      raw: "I use dynamo db daily.",
      transcript: full ? testTranscript : nil,
      rules: rules,
      app: full ? "com.example.editor" : nil,
      durationSeconds: full ? 4.5 : nil,
      platform: platform
    ).jsonLine()
    return try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }

  @Test func describesEveryField() throws {
    let fields = HistoryRecord.CodingKeys.allCases.map(\.rawValue)
    #expect(Set(try properties(schema("history-record.schema.json")).keys) == Set(fields))
    let full = try record(full: true)
    #expect(Set(full.keys) == Set(fields))
  }

  @Test func typesEachFieldAsZegWritesIt() throws {
    let properties = try properties(schema("history-record.schema.json"))
    let full = try record(full: true)
    try expectTypes(of: full, match: schema("history-record.schema.json"))
    // zeg finish rejects a negative duration and keeps zero.
    #expect(properties["duration_s"]?["minimum"] as? Int == 0)
  }

  @Test func describesEachReplacementAndItsRule() throws {
    let replacements = try #require(
      try properties(schema("history-record.schema.json"))["replacements"])
    let item = try #require(replacements["items"] as? [String: Any])
    let ruleSchema = try #require(try properties(item)["rule"])
    let written = try #require(try record(full: false)["replacements"] as? [[String: Any]])
    // One phrase and one regex replacement, so every field is present in both shapes.
    #expect(written.count == 2)
    for replacement in written {
      #expect(Set(replacement.keys) == Set(try properties(item).keys))
      #expect(Set(replacement.keys) == Set(try #require(item["required"] as? [String])))
      let rule = try #require(replacement["rule"] as? [String: Any])
      #expect(Set(rule.keys) == Set(try properties(ruleSchema).keys))
      #expect(Set(rule.keys) == Set(try #require(ruleSchema["required"] as? [String])))
      try expectTypes(of: replacement, match: item)
      try expectTypes(of: rule, match: ruleSchema)
    }
  }

  @Test func describesEachSegmentAndWord() throws {
    let schema = try schema("history-record.schema.json")
    let definitions = try #require(schema["$defs"] as? [String: [String: Any]])
    let segmentSchema = try #require(definitions["segment"])
    let wordSchema = try #require(definitions["word"])
    let segments = try #require(try record(full: true)["segments"] as? [String: [[String: Any]]])
    let written = try #require(segments[testTranscript.engine])
    // The transcript has a segment with alternatives, so every field appears somewhere.
    #expect(
      Set(written.flatMap(\.keys)) == Set(try properties(segmentSchema).keys))
    for segment in written {
      #expect(
        Set(try #require(segmentSchema["required"] as? [String])).isSubset(of: segment.keys))
      try expectTypes(of: segment, match: segmentSchema)
      for word in try #require(segment["words"] as? [[String: Any]]) {
        #expect(Set(word.keys) == Set(try properties(wordSchema).keys))
        try expectTypes(of: word, match: wordSchema)
      }
    }
  }

  @Test func requiresAtLeastThePrimaryOutput() throws {
    let outputs = try #require(try properties(schema("history-record.schema.json"))["outputs"])
    #expect(outputs["minProperties"] as? Int == 1)
    let record = try record(full: false)
    let primary = try #require(record["primary"] as? String)
    #expect((record["outputs"] as? [String: String])?[primary] != nil)
  }

  @Test func requiresTheFieldsEveryRecordHas() throws {
    let schema = try schema("history-record.schema.json")
    let required = try #require(schema["required"] as? [String])
    #expect(Set(try record(full: false).keys) == Set(required))
  }

  @Test func matchesTheMacOSVersionZegRecords() throws {
    let version = try #require(
      try properties(schema("history-record.schema.json"))["macos_version"])
    let pattern = try Regex(try #require(version["pattern"] as? String))
    #expect(try pattern.wholeMatch(in: Platform.current.macOSVersion) != nil)
  }

  @Test func matchesTheIdsZegMakes() throws {
    let id = try #require(try properties(schema("history-record.schema.json"))["id"])
    let pattern = try Regex(try #require(id["pattern"] as? String))
    #expect(try pattern.wholeMatch(in: makeUUIDv7()) != nil)
  }

  @Test func allowsFieldsAddedLater() throws {
    // Readers of old records must accept new fields, so the schema can't forbid them.
    #expect(try schema("history-record.schema.json")["additionalProperties"] == nil)
  }
}

@Suite struct CorrectionRecordSchemaTests {
  private func record() throws -> [String: Any] {
    let line = try CorrectionRecord(
      id: makeUUIDv7(), final: "Deploy it to far gate.",
      changes: [Change(heard: "far gate", meant: "Fargate")], source: .manual,
      platform: testPlatform
    ).jsonLine()
    return try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }

  @Test func describesAndRequiresEveryField() throws {
    let schema = try schema("correction-record.schema.json")
    let fields = CorrectionRecord.CodingKeys.allCases.map(\.rawValue)
    #expect(Set(try properties(schema).keys) == Set(fields))
    #expect(Set(try #require(schema["required"] as? [String])) == Set(fields))
    #expect(Set(try record().keys) == Set(fields))
  }

  @Test func typesEachFieldAsZegWritesIt() throws {
    try expectTypes(of: record(), match: schema("correction-record.schema.json"))
    let changes = try #require(try record()["changes"] as? [[String]])
    #expect(changes == [["far gate", "Fargate"]])
  }

  @Test func listsEverySource() throws {
    let source = try #require(try properties(schema("correction-record.schema.json"))["source"])
    #expect(source["enum"] as? [String] == CorrectionSource.allCases.map(\.rawValue))
  }

  @Test func matchesTheHistoryIds() throws {
    let correction = try #require(try properties(schema("correction-record.schema.json"))["id"])
    let history = try #require(try properties(schema("history-record.schema.json"))["id"])
    #expect(correction["pattern"] as? String == history["pattern"] as? String)
  }

  @Test func allowsFieldsAddedLater() throws {
    #expect(try schema("correction-record.schema.json")["additionalProperties"] == nil)
  }
}
