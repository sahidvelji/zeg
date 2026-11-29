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

  @Option(help: "The bundle id of the app the text is for, saved in history unless empty.")
  var app: String?

  // Unconditional parsing takes `--duration -2.5` as a value rather than an unknown flag,
  // so a bad duration is dropped with a warning instead of losing the dictation.
  @Option(
    parsing: .unconditional,
    help: ArgumentHelp(
      "How long the recording lasted, saved in history; a negative value is ignored.",
      valueName: "seconds"))
  var duration: Double?

  func run() async throws {
    // In `zeg listen | zeg finish`, Ctrl-C signals both processes. Ignore it when reading
    // from a pipe so finish still saves and prints what listen flushes; it ends at EOF.
    if isatty(STDIN_FILENO) == 0 {
      signal(SIGINT, SIG_IGN)
    }
    let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    let (config, configWarnings) = options.load()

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

    let result = ZegCore.finish(
      input: input,
      config: config,
      configWarnings: configWarnings,
      historyPath: historyPath,
      app: app,
      durationSeconds: duration
    )
    for warning in result.warnings {
      printError("warning: \(warning)")
    }
    guard var output = result.output else { return }
    if isatty(STDOUT_FILENO) != 0 {
      output += "\n"
    }
    FileHandle.standardOutput.write(Data(output.utf8))
  }
}
