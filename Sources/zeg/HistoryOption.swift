import ArgumentParser
import Foundation
import ZegCore

/// The `--history` option, shared by every command that uses the history file.
struct HistoryOption: ParsableArguments {
  @Option(help: ArgumentHelp("The history file, overriding the config.", valueName: "path"))
  var history: String?

  /// The history file to write: `--history` if given and valid, otherwise the config's.
  /// An invalid `--history` is a warning on stderr, so it never loses a dictation.
  func pathToWrite(config: Config) -> String {
    guard let history else { return config.history }
    do {
      return try Config.resolve(
        argument: history,
        environment: ProcessInfo.processInfo.environment
      )
    } catch {
      printError("warning: \(error); using \(config.history)")
      return config.history
    }
  }

  /// The history file to read: `--history` if given, otherwise the config's.
  ///
  /// Unlike ``pathToWrite(config:)``, any problem with either is an error,
  /// so it never reads a file that wasn't meant; the config isn't read when `--history` is given.
  func pathToRead(configPath: String?) throws -> String {
    let environment = ProcessInfo.processInfo.environment
    if let history {
      return try Config.resolve(argument: history, environment: environment)
    }
    return try Config.load(path: configPath, environment: environment).history
  }
}
