import Foundation
import TOMLDecoder

/// A config file that could not be read.
package struct ConfigError: Error, Equatable, CustomStringConvertible {
  /// The config file's path.
  package let path: String
  /// What is wrong with it.
  package let reason: String

  package init(path: String, reason: String) {
    self.path = path
    self.reason = reason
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

  private static let keys = ["locale", "replacements", "history"]

  package init(locale: String, replacements: [String], history: String) {
    self.locale = locale
    self.replacements = replacements
    self.history = history
  }

  /// Loads the config file at `path`, or the default file if `path` is nil.
  ///
  /// A missing default file gives the defaults; a missing explicit file is an error.
  package static func load(path: String?, environment: [String: String]) throws -> Config {
    let paths = Paths(environment: environment)
    let file = try path.map { path in
      guard let file = paths.resolve(path, relativeTo: FileManager.default.currentDirectoryPath)
      else { throw ConfigError(path: path, reason: Paths.unsupportedHomeReason) }
      return file
    }
    let configPath = file ?? paths.configDirectory + "/config.toml"

    guard FileManager.default.fileExists(atPath: configPath) else {
      if file != nil {
        throw ConfigError(path: configPath, reason: "no such file")
      }
      return try parse("", path: configPath, environment: environment)
    }
    let text: String
    do {
      text = try String(contentsOfFile: configPath, encoding: .utf8)
    } catch {
      throw ConfigError(path: configPath, reason: "cannot read: \(error.localizedDescription)")
    }
    return try parse(text, path: configPath, environment: environment)
  }

  /// Parses config file contents; `path` locates relative paths and names the file in errors.
  package static func parse(
    _ text: String,
    path: String,
    environment: [String: String]
  ) throws -> Config {
    let paths = Paths(environment: environment)
    let directory = (path as NSString).deletingLastPathComponent
    var config = defaults(environment: environment)
    func resolve(_ value: String, key: String) throws -> String {
      guard let resolved = paths.resolve(value, relativeTo: directory) else {
        throw ConfigError(path: path, reason: "\(key): \(Paths.unsupportedHomeReason)")
      }
      return resolved
    }

    do {
      let table = try TOMLTable(source: text)
      if let unknown = table.keys.sorted().first(where: { !keys.contains($0) }) {
        let expected = keys.joined(separator: ", ")
        throw ConfigError(path: path, reason: "unknown key \"\(unknown)\"; expected \(expected)")
      }
      if table.contains(key: "locale") {
        config.locale = try table.string(forKey: "locale")
      }
      if table.contains(key: "replacements") {
        let array = try table.array(forKey: "replacements")
        config.replacements = try (0..<array.count).map {
          try resolve(try array.string(atIndex: $0), key: "replacements")
        }
      }
      if table.contains(key: "history") {
        let history = try table.string(forKey: "history")
        guard !history.hasSuffix("/") else {
          throw ConfigError(path: path, reason: "history must be a file, not a directory")
        }
        config.history = try resolve(history, key: "history")
      }
    } catch let error as ConfigError {
      throw error
    } catch {
      throw ConfigError(path: path, reason: "\(error)")
    }
    return config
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
