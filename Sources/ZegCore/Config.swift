import Foundation
import TOMLDecoder

/// A config file that could not be read.
package struct ConfigError: Error, Equatable, CustomStringConvertible {
  /// The config file's path.
  package let path: String
  /// What is wrong with it.
  package let reason: String
  /// The setting the problem is in, or nil for a problem with the whole file,
  /// such as a missing file or invalid TOML.
  package let setting: String?

  package init(path: String, reason: String, setting: String? = nil) {
    self.path = path
    self.reason = reason
    self.setting = setting
  }

  package var description: String { "\(path): \(reason)" }
}

/// Settings from `config.toml`, with every path resolved.
///
/// The file lives at `$XDG_CONFIG_HOME/zeg/config.toml` (default `~/.config/zeg/config.toml`)
/// and every setting is optional:
///
/// ```toml
/// locale = "en-CA"
/// replacements = ["replacements.tsv", "~/private/replacements.tsv"]
/// history = "~/.local/share/zeg/history.jsonl"
/// ```
///
/// Relative paths are relative to the config file's directory, and `~` is the home directory.
package struct Config: Equatable, Sendable {
  /// The locale to transcribe, as a BCP 47 tag.
  package var locale: String
  /// Rule files, applied in order; files that don't exist are skipped.
  package var replacements: [String]
  /// The history file.
  package var history: String

  /// The settings a config file may contain.
  package static let keys = ["locale", "replacements", "history"]

  package init(locale: String, replacements: [String], history: String) {
    self.locale = locale
    self.replacements = replacements
    self.history = history
  }

  /// Loads the config file at `path`, or the default file if `path` is nil,
  /// throwing the first problem found.
  ///
  /// A missing default file gives the defaults; a missing explicit file is an error.
  package static func load(path: String?, environment: [String: String]) throws -> Config {
    try load(path: path, environment: environment) { throw $0 }
  }

  /// Loads like ``load(path:environment:)``, but uses the default for any setting
  /// that has a problem and returns the problems, so a typo never stops a dictation.
  package static func loadLeniently(
    path: String?,
    environment: [String: String]
  ) -> (config: Config, problems: [ConfigError]) {
    var problems: [ConfigError] = []
    let config =
      (try? load(path: path, environment: environment) { problems.append($0) })
      ?? defaults(environment: environment)
    return (config, problems)
  }

  /// Parses config file contents, throwing the first problem found;
  /// `path` locates relative paths and names the file in errors.
  package static func parse(
    _ text: String,
    path: String,
    environment: [String: String]
  ) throws -> Config {
    try parse(text, path: path, environment: environment) { throw $0 }
  }

  /// Loads the config, passing each problem to `report`.
  /// If `report` returns, the affected setting keeps its default.
  private static func load(
    path: String?,
    environment: [String: String],
    report: (ConfigError) throws -> Void
  ) throws -> Config {
    let paths = Paths(environment: environment)
    var configPath = paths.configDirectory + "/config.toml"
    if let path {
      guard let file = paths.resolve(path, relativeTo: FileManager.default.currentDirectoryPath)
      else {
        try report(ConfigError(path: path, reason: Paths.unsupportedHomeReason))
        return defaults(environment: environment)
      }
      guard FileManager.default.fileExists(atPath: file) else {
        try report(ConfigError(path: file, reason: "no such file"))
        return defaults(environment: environment)
      }
      configPath = file
    }

    guard FileManager.default.fileExists(atPath: configPath) else {
      return defaults(environment: environment)
    }
    let text: String
    do {
      text = try String(contentsOfFile: configPath, encoding: .utf8)
    } catch {
      let reason = "cannot read: \(error.localizedDescription)"
      try report(ConfigError(path: configPath, reason: reason))
      return defaults(environment: environment)
    }
    return try parse(text, path: configPath, environment: environment, report: report)
  }

  private static func parse(
    _ text: String,
    path: String,
    environment: [String: String],
    report: (ConfigError) throws -> Void
  ) throws -> Config {
    let paths = Paths(environment: environment)
    let directory = (path as NSString).deletingLastPathComponent
    var config = defaults(environment: environment)
    func fail(_ reason: String, setting: String? = nil) -> ConfigError {
      ConfigError(path: path, reason: reason, setting: setting)
    }
    func resolve(_ value: String, key: String) throws -> String {
      guard let resolved = paths.resolve(value, relativeTo: directory) else {
        throw fail("\(key): \(Paths.unsupportedHomeReason)", setting: key)
      }
      return resolved
    }

    let table: TOMLTable
    do {
      table = try TOMLTable(source: text)
    } catch {
      try report(fail("\(error)"))
      return config
    }

    for unknown in table.keys.sorted() where !keys.contains(unknown) {
      try report(
        fail(
          "unknown key \"\(unknown)\"; expected \(keys.joined(separator: ", "))",
          setting: unknown))
    }

    /// Reads one setting, reporting a problem as `typeError` unless it's more specific.
    func setting<Value>(
      _ key: String,
      typeError: String,
      _ read: () throws -> Value
    ) throws -> Value? {
      guard table.contains(key: key) else { return nil }
      do {
        return try read()
      } catch let error as ConfigError {
        try report(error)
      } catch {
        try report(fail(typeError, setting: key))
      }
      return nil
    }

    if let locale = try setting(
      "locale", typeError: "locale must be a string",
      {
        try table.string(forKey: "locale")
      })
    {
      config.locale = locale
    }
    if let replacements = try setting(
      "replacements",
      typeError: "replacements must be an array of strings",
      {
        let array = try table.array(forKey: "replacements")
        return try (0..<array.count).map {
          try resolve(try array.string(atIndex: $0), key: "replacements")
        }
      }
    ) {
      config.replacements = replacements
    }
    if let history = try setting(
      "history", typeError: "history must be a string",
      {
        let history = try table.string(forKey: "history")
        guard !history.hasSuffix("/") else {
          throw fail("history must be a file, not a directory", setting: "history")
        }
        return try resolve(history, key: "history")
      })
    {
      config.history = history
    }
    return config
  }

  /// Resolves a path given on the command line the same way as paths in the config file,
  /// but relative to the current directory.
  package static func resolve(argument path: String, environment: [String: String]) throws
    -> String
  {
    let directory = FileManager.default.currentDirectoryPath
    guard let resolved = Paths(environment: environment).resolve(path, relativeTo: directory) else {
      throw ConfigError(path: path, reason: Paths.unsupportedHomeReason)
    }
    return resolved
  }

  /// The settings used when the config file doesn't set them.
  package static func defaults(environment: [String: String]) -> Config {
    let paths = Paths(environment: environment)
    return Config(
      locale: "en-CA",
      replacements: [paths.configDirectory + "/replacements.tsv"],
      history: paths.dataDirectory + "/history.jsonl"
    )
  }

  /// Reads the replacement rule files that exist, in order.
  package func loadRules() throws -> RuleSet {
    let files = try replacements.filter { FileManager.default.fileExists(atPath: $0) }.map {
      (source: $0, contents: try String(contentsOfFile: $0, encoding: .utf8))
    }
    return try RuleSet(files: files)
  }
}

/// zeg's directories, following the XDG base directory specification.
private struct Paths {
  static let unsupportedHomeReason = "~user paths are not supported; use ~/ or an absolute path"

  let home: String
  let configDirectory: String
  let dataDirectory: String

  init(environment: [String: String]) {
    let home = environment["HOME"] ?? NSHomeDirectory()
    func base(_ variable: String, default fallback: String) -> String {
      // The spec says to ignore relative values.
      guard let value = environment[variable], value.hasPrefix("/") else {
        return home + "/" + fallback
      }
      return (value as NSString).standardizingPath
    }
    self.home = home
    configDirectory = base("XDG_CONFIG_HOME", default: ".config") + "/zeg"
    dataDirectory = base("XDG_DATA_HOME", default: ".local/share") + "/zeg"
  }

  /// Returns the absolute, standardized form of `path`, or nil for `~user` paths,
  /// which zeg doesn't support.
  func resolve(_ path: String, relativeTo directory: String) -> String? {
    if path.hasPrefix("~"), path != "~", !path.hasPrefix("~/") {
      return nil
    }
    let absolute =
      if path == "~" {
        home
      } else if path.hasPrefix("~/") {
        home + path.dropFirst(1)
      } else if path.hasPrefix("/") {
        path
      } else {
        directory + "/" + path
      }
    return (absolute as NSString).standardizingPath
  }
}
