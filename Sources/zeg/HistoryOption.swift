import ArgumentParser
import Foundation
import ZegCore

/// The `--history` option, shared by every command that uses the history file.
struct HistoryOption: ParsableArguments {
  @Option(help: ArgumentHelp("The history file, overriding the config.", valueName: "path"))
  var history: String?

  /// The history file: `--history` if given and valid, otherwise the config's.
  ///
  /// An invalid `--history` is a warning on stderr, so `zeg finish` never loses a dictation,
  /// and `zeg history` reads the same file `zeg finish` writes with the same options.
  func path(config: Config) -> String {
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
}
