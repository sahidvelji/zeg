import Foundation
import Testing
import ZegCore

/// A fresh directory standing in for the home directory.
private func temporaryHome() throws -> String {
  let url = FileManager.default.temporaryDirectory.appending(path: "zeg-tests-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url.path
}

private func write(_ contents: String, to path: String) throws {
  let directory = (path as NSString).deletingLastPathComponent
  try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
  try contents.write(toFile: path, atomically: true, encoding: .utf8)
}

@Suite struct ConfigTests {
  @Test func usesDefaultsWithoutAConfigFile() throws {
    let home = try temporaryHome()
    let config = try Config.load(path: nil, environment: ["HOME": home])
    #expect(
      config
        == Config(
          locale: "en-CA",
          replacements: [home + "/.config/zeg/replacements.tsv"],
          history: home + "/.local/share/zeg/history.jsonl"
        )
    )
  }

  @Test func followsTheXDGDirectories() throws {
    let home = try temporaryHome()
    let environment = [
      "HOME": home, "XDG_CONFIG_HOME": home + "/cfg", "XDG_DATA_HOME": home + "/data",
    ]
    try write("locale = \"en-GB\"", to: home + "/cfg/zeg/config.toml")
    let config = try Config.load(path: nil, environment: environment)
    #expect(config.locale == "en-GB")
    #expect(config.replacements == [home + "/cfg/zeg/replacements.tsv"])
    #expect(config.history == home + "/data/zeg/history.jsonl")
  }

  @Test func ignoresRelativeXDGDirectories() throws {
    let home = try temporaryHome()
    let config = try Config.load(path: nil, environment: ["HOME": home, "XDG_DATA_HOME": "data"])
    #expect(config.history == home + "/.local/share/zeg/history.jsonl")
  }

  @Test func resolvesHomeRelativeAndAbsolutePaths() throws {
    let config = try Config.parse(
      """
      replacements = ["general.tsv", "~/private/extra.tsv", "/etc/zeg.tsv"]
      history = "~/notes/history.jsonl"
      """,
      path: "/configs/zeg/config.toml",
      environment: ["HOME": "/home/me"]
    )
    #expect(
      config.replacements == [
        "/configs/zeg/general.tsv", "/home/me/private/extra.tsv", "/etc/zeg.tsv",
      ]
    )
    #expect(config.history == "/home/me/notes/history.jsonl")
  }

  @Test func rejectsUnknownKeys() {
    #expect(
      throws: ConfigError(
        path: "/c/config.toml",
        reason: "unknown key \"replacement\"; expected locale, replacements, history",
        setting: "replacement"
      )
    ) {
      try Config.parse("replacement = []", path: "/c/config.toml", environment: ["HOME": "/h"])
    }
  }

  @Test(arguments: [
    ("locale = 5", "locale", "locale must be a string"),
    ("locale = {a = 1}", "locale", "locale must be a string"),
    ("history.x = \"a\"", "history", "history must be a string"),
    ("replacements = \"one.tsv\"", "replacements", "replacements must be an array of strings"),
    ("replacements = [1]", "replacements", "replacements must be an array of strings"),
    ("[replacements]\na = 1", "replacements", "replacements must be an array of strings"),
  ])
  func explainsValuesOfTheWrongType(text: String, setting: String, reason: String) {
    #expect(throws: ConfigError(path: "/c/config.toml", reason: reason, setting: setting)) {
      try Config.parse(text, path: "/c/config.toml", environment: ["HOME": "/h"])
    }
  }

  @Test func rejectsInvalidTOMLAsAProblemWithTheWholeFile() throws {
    let error = try #require(throws: ConfigError.self) {
      try Config.parse("history = [", path: "/c/config.toml", environment: ["HOME": "/h"])
    }
    #expect(error.setting == nil)
  }

  @Test func leniencyKeepsGoodSettingsAndReportsBadOnes() throws {
    let home = try temporaryHome()
    try write(
      """
      locale = "en-GB"
      history = 5
      replacement = []
      """,
      to: home + "/.config/zeg/config.toml"
    )
    let (config, problems) = Config.loadLeniently(path: nil, environment: ["HOME": home])
    #expect(config.locale == "en-GB")
    #expect(config.history == home + "/.local/share/zeg/history.jsonl")
    #expect(
      problems.map(\.reason) == [
        "unknown key \"replacement\"; expected locale, replacements, history",
        "history must be a string",
      ]
    )
  }

  @Test func leniencyFallsBackToDefaultsForAMissingExplicitFile() throws {
    let home = try temporaryHome()
    let (config, problems) = Config.loadLeniently(
      path: home + "/nope.toml",
      environment: ["HOME": home]
    )
    #expect(config == Config.defaults(environment: ["HOME": home]))
    #expect(problems.map(\.reason) == ["no such file"])
  }

  @Test func rejectsOtherUsersHomeDirectories() {
    #expect(
      throws: ConfigError(
        path: "/c/config.toml",
        reason: "history: ~user paths are not supported; use ~/ or an absolute path",
        setting: "history"
      )
    ) {
      try Config.parse(
        "history = \"~bob/h.jsonl\"", path: "/c/config.toml", environment: ["HOME": "/h"])
    }
  }

  @Test func rejectsAHistoryDirectory() {
    #expect(
      throws: ConfigError(
        path: "/c/config.toml", reason: "history must be a file, not a directory",
        setting: "history")
    ) {
      try Config.parse("history = \"logs/\"", path: "/c/config.toml", environment: ["HOME": "/h"])
    }
  }

  @Test func standardizesXDGDirectories() {
    let config = Config.defaults(environment: ["HOME": "/h", "XDG_DATA_HOME": "/data/"])
    #expect(config.history == "/data/zeg/history.jsonl")
  }

  @Test func rejectsAMissingExplicitFile() throws {
    let home = try temporaryHome()
    #expect(throws: ConfigError(path: home + "/nope.toml", reason: "no such file")) {
      try Config.load(path: home + "/nope.toml", environment: ["HOME": home])
    }
  }

  @Test func loadsTheRuleFilesThatExistInOrder() throws {
    let home = try temporaryHome()
    try write("far gate\tfar gate", to: home + "/general.tsv")
    try write("far gate\tFargate", to: home + "/extra.tsv")
    let config = Config(
      locale: "en-CA",
      replacements: [home + "/general.tsv", home + "/missing.tsv", home + "/extra.tsv"],
      history: home + "/history.jsonl"
    )
    #expect(try config.loadRules().apply(to: "a far gate").text == "a Fargate")
  }
}
