import ArgumentParser
import ZegCore

struct ConfigCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "config",
    abstract: "Read the config.",
    subcommands: [Get.self]
  )

  struct Get: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Print a setting's value after defaults.",
      discussion: """
        Prints the value the config gives the setting, or its default, with paths \
        resolved and each element of a list on its own line. If the config has a \
        mistake, prints it and exits with status 1, as `zeg check` does.
        """
    )

    @OptionGroup var options: ConfigOptions

    @Argument(
      help: ArgumentHelp("The setting to print.", valueName: "key"),
      completion: .list(Config.keys)
    )
    var key: String

    func validate() throws {
      guard Config.keys.contains(key) else {
        throw ValidationError(
          "Unknown key \"\(key)\"; expected \(Config.keys.joined(separator: ", ")).")
      }
    }

    func run() throws {
      if let value = try options.load().value(of: key), !value.isEmpty {
        print(value)
      }
    }
  }
}
