import ArgumentParser
import Foundation
import ZegCore

/// The `--history` option, shared by every command that uses the history file.
struct HistoryOption: ParsableArguments {
  @Option(help: ArgumentHelp("The history file, overriding the config.", valueName: "path"))
  var history: String?

  /// The history file to read: `--history` if given, otherwise the config's.
  /// Throws if `--history` is invalid, rather than reading a file that wasn't asked for.
  func pathToRead(config: Config) throws -> String {
    guard let history else { return config.history }
    return try Config.resolve(argument: history, environment: ProcessInfo.processInfo.environment)
  }

  /// The history file to write: `--history` if given and valid, otherwise the config's.
  /// An invalid `--history` is a warning on stderr, so it never loses a dictation.
  func pathToWrite(config: Config) -> String {
    do {
      return try pathToRead(config: config)
    } catch {
      printError("warning: \(error); using \(config.history)")
      return config.history
    }
  }
}
