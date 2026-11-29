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
    for property in [items, try #require(properties["history"])] {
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
}

@Suite struct HistoryRecordSchemaTests {
  private func record(app: String?, durationSeconds: Double?) throws -> [String: Any] {
    let rules = try RuleSet(files: [(source: "r.tsv", contents: "dynamo db\tDynamoDB")])
    let line = try HistoryRecord(
      raw: "I use dynamo db daily.", rules: rules, app: app, durationSeconds: durationSeconds
    ).jsonLine()
    return try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }

  @Test func describesEveryField() throws {
    let fields = HistoryRecord.CodingKeys.allCases.map(\.rawValue)
    #expect(Set(try properties(schema("history-record.schema.json")).keys) == Set(fields))
    let full = try record(app: "com.example.editor", durationSeconds: 4.5)
    #expect(Set(full.keys) == Set(fields))
  }

  @Test func typesEachFieldAsZegWritesIt() throws {
    let properties = try properties(schema("history-record.schema.json"))
    let full = try record(app: "com.example.editor", durationSeconds: 4.5)
    for (field, value) in full {
      let type =
        switch value {
        case is String: "string"
        case is [Any]: "array"
        case is [String: Any]: "object"
        default: "number"
        }
      #expect(properties[field]?["type"] as? String == type, "\(field)")
    }
    // finish drops a negative duration and keeps zero.
    #expect(properties["duration_s"]?["minimum"] as? Int == 0)
  }

  @Test func requiresAtLeastThePrimaryOutput() throws {
    let outputs = try #require(try properties(schema("history-record.schema.json"))["outputs"])
    #expect(outputs["minProperties"] as? Int == 1)
    let record = try record(app: nil, durationSeconds: nil)
    let primary = try #require(record["primary"] as? String)
    #expect((record["outputs"] as? [String: String])?[primary] != nil)
  }

  @Test func requiresTheFieldsEveryRecordHas() throws {
    let schema = try schema("history-record.schema.json")
    let required = try #require(schema["required"] as? [String])
    #expect(Set(try record(app: nil, durationSeconds: nil).keys) == Set(required))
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
