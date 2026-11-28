import ArgumentParser
import Foundation
import ZegCore

/// The `--config` option, shared by every command that reads the config file.
struct ConfigOptions: ParsableArguments {
  @Option(
    help: ArgumentHelp(
      "The config file to read.",
      discussion: "Defaults to $XDG_CONFIG_HOME/zeg/config.toml, or ~/.config/zeg/config.toml.",
      valueName: "path"
    )
  )
  var config: String?

  /// Loads the config, warning about each problem on stderr and using the default
  /// for that setting, so a mistake in the config never stops a dictation.
  func load() -> Config {
    let (loaded, problems) = Config.loadLeniently(
      path: config,
      environment: ProcessInfo.processInfo.environment
    )
    for problem in problems {
      printError("warning: \(problem); using the default instead")
    }
    return loaded
  }
}
