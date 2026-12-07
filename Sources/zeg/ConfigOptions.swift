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

  /// Loads the config, throwing on any problem, such as an unknown key.
  func load() throws -> Config {
    try Config.load(path: config, environment: ProcessInfo.processInfo.environment)
  }
}

extension Engine: ExpressibleByArgument {}
