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
/// voice_processing = true
/// microphones = ["Made-up USB Microphone", "MacBook Air Microphone"]
/// cleanup_command = ["made-up-model", "--quiet"]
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
  /// Whether `zeg listen` cleans up the microphone signal with Apple's voice processing,
  /// which reduces echo and noise and keeps the microphone usable while a video call
  /// processes it too, but delays the start of recording by about half a second.
  package var voiceProcessing: Bool
  /// Input devices in order of preference, by the name System Settings shows:
  /// `zeg listen` makes the first one available the system default before recording.
  /// Empty to record from the default as it is.
  package var microphones: [String]
  /// The command `--cleanup` sends the text to, with its arguments.
  /// The first element is a name looked up on PATH, or an absolute path.
  package var cleanupCommand: [String]

  /// The settings a config file may contain.
  package static let keys = [
    "locale", "replacements", "history", "voice_processing", "microphones", "cleanup_command",
  ]

  /// The cleanup command used when the config file doesn't set one:
  /// Claude Code with no tools, no MCP servers from the user's settings, and no saved session.
  package static let defaultCleanupCommand = [
    "claude", "-p", "--model", "haiku", "--tools", "", "--strict-mcp-config",
    "--no-session-persistence",
  ]

  package init(
    locale: String, replacements: [String], history: String, voiceProcessing: Bool = true,
    microphones: [String] = [], cleanupCommand: [String] = defaultCleanupCommand
  ) {
    self.locale = locale
    self.replacements = replacements
    self.history = history
    self.voiceProcessing = voiceProcessing
    self.microphones = microphones
    self.cleanupCommand = cleanupCommand
  }

  /// Loads the config file at `path`, or the default file if `path` is nil,
  /// throwing the first problem found.
  ///
  /// A missing default file gives the defaults; a missing explicit file is an error.
  package static func load(path: String?, environment: [String: String]) throws -> Config {
    let paths = Paths(environment: environment)
    var configPath = paths.configDirectory + "/config.toml"
    if let path {
      guard let file = paths.resolve(path, relativeTo: FileManager.default.currentDirectoryPath)
      else {
        throw ConfigError(path: path, reason: Paths.unsupportedHomeReason)
      }
      guard FileManager.default.fileExists(atPath: file) else {
        throw ConfigError(path: file, reason: "no such file")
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
      throw ConfigError(path: configPath, reason: reason)
    }
    return try parse(text, path: configPath, environment: environment)
  }

  /// Parses config file contents, throwing the first problem found;
  /// `path` locates relative paths and names the file in errors.
  package static func parse(
    _ text: String,
    path: String,
    environment: [String: String]
  ) throws -> Config {
    let paths = Paths(environment: environment)
    let directory = (path as NSString).deletingLastPathComponent
    var config = defaults(environment: environment)
    func fail(_ reason: String) -> ConfigError { ConfigError(path: path, reason: reason) }
    func resolve(_ value: String, key: String) throws -> String {
      guard let resolved = paths.resolve(value, relativeTo: directory) else {
        throw fail("\(key): \(Paths.unsupportedHomeReason)")
      }
      return resolved
    }

    let table: TOMLTable
    do {
      table = try TOMLTable(source: text)
    } catch {
      throw fail("\(error)")
    }

    for unknown in table.keys.sorted() where !keys.contains(unknown) {
      throw fail("unknown key \"\(unknown)\"; expected \(keys.joined(separator: ", "))")
    }

    /// Reads one setting, throwing a problem as `typeError` unless it's more specific.
    func setting<Value>(
      _ key: String,
      typeError: String,
      _ read: () throws -> Value
    ) throws -> Value? {
      guard table.contains(key: key) else { return nil }
      do {
        return try read()
      } catch let error as ConfigError {
        throw error
      } catch {
        throw fail(typeError)
      }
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
          throw fail("history must be a file, not a directory")
        }
        return try resolve(history, key: "history")
      })
    {
      config.history = history
    }
    if let voiceProcessing = try setting(
      "voice_processing", typeError: "voice_processing must be true or false",
      {
        try table.bool(forKey: "voice_processing")
      })
    {
      config.voiceProcessing = voiceProcessing
    }
    if let microphones = try setting(
      "microphones", typeError: "microphones must be an array of strings",
      {
        let array = try table.array(forKey: "microphones")
        return try (0..<array.count).map {
          let name = try array.string(atIndex: $0)
          guard !name.isEmpty else { throw fail("microphones must not contain an empty name") }
          return name
        }
      })
    {
      config.microphones = microphones
    }
    if let cleanupCommand = try setting(
      "cleanup_command", typeError: "cleanup_command must be an array of strings",
      {
        let array = try table.array(forKey: "cleanup_command")
        let command = try (0..<array.count).map { try array.string(atIndex: $0) }
        guard let name = command.first, !name.isEmpty else {
          throw fail("cleanup_command must start with the command to run")
        }
        // zeg runs the command through /usr/bin/env, which would read these as its own.
        if name.contains("/"), !name.hasPrefix("/") {
          throw fail("cleanup_command must start with a command name or an absolute path")
        }
        if name.hasPrefix("-") || name.contains("=") {
          throw fail("cleanup_command's command must not start with - or contain =")
        }
        return command
      })
    {
      config.cleanupCommand = cleanupCommand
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
    guard !path.hasSuffix("/") else {
      throw ConfigError(path: path, reason: "must be a file, not a directory")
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
