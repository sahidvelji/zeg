import ArgumentParser
import Foundation
import ZegCore

struct Finish: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Apply replacement rules to text on stdin, save it to history, and print it.",
    discussion: """
      Reads raw text from stdin, such as the output of `zeg listen`, applies the \
      replacement rules from the config, appends a history record, and only then \
      prints the result with no trailing newline (unless stdout is a terminal). \
      Empty input prints nothing and saves nothing. If the config, rules or history \
      can't be used, zeg warns on stderr and still prints the text, so a dictation is \
      never lost.
      """
  )

  @OptionGroup var options: ConfigOptions

  @Option(help: ArgumentHelp("The history file, overriding the config.", valueName: "path"))
  var history: String?

  @Option(help: "The bundle id of the app the text is for, saved in history.")
  var app: String?

  @Option(
    help: ArgumentHelp("How long the recording lasted, saved in history.", valueName: "seconds"))
  var duration: Double?

  func run() async throws {
    // In `zeg listen | zeg finish`, Ctrl-C signals both processes. Ignore it when reading
    // from a pipe so finish still saves and prints what listen flushes; it ends at EOF.
    if isatty(STDIN_FILENO) == 0 {
      signal(SIGINT, SIG_IGN)
    }
    let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else { return }

    let config: Config
    do {
      config = try options.load()
    } catch {
      printError("warning: \(error); using the default config")
      config = Config.defaults(environment: ProcessInfo.processInfo.environment)
    }

    let rules: RuleSet
    do {
      rules = try config.loadRules()
    } catch {
      printError("warning: \(error); applying no replacement rules")
      rules = try RuleSet(files: [])
    }

    var duration = duration
    if let value = duration, !value.isFinite {
      printError("warning: ignoring --duration \(value); it must be a finite number")
      duration = nil
    }
    let record = HistoryRecord(raw: raw, rules: rules, app: app, durationSeconds: duration)

    var historyPath = config.history
    if let history {
      do {
        historyPath = try Config.resolve(
          argument: history,
          environment: ProcessInfo.processInfo.environment
        )
      } catch {
        printError("warning: \(error); using \(historyPath)")
      }
    }
    do {
      try History(path: historyPath).append(record)
    } catch {
      printError("warning: \(error); the text was not saved to history")
    }

    var output = record.final
    if isatty(STDOUT_FILENO) != 0 {
      output += "\n"
    }
    FileHandle.standardOutput.write(Data(output.utf8))
  }
}
