import ArgumentParser
import ZegCore

struct Check: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Check that the config and rule files load.",
    discussion: """
      Loads the config and every rule file the way `zeg finish` does. Prints nothing \
      and exits with status 0 if they load; otherwise prints the first mistake, naming \
      the file (and the line, for a rule file), and exits with status 1. Run it after editing a rule file, so \
      a mistake shows up before the next dictation.
      """
  )

  @OptionGroup var options: ConfigOptions

  func run() throws {
    _ = try options.load().loadRules()
  }
}
