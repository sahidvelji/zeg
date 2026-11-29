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
      Empty input prints nothing and saves nothing. If the config, a rule file or \
      --history has a mistake, zeg prints the text unchanged, saves nothing, and exits \
      with an error, so the dictation can still be pasted. If only the history file \
      can't be written, zeg warns on stderr and prints the text.

      With --json, stdin is the output of `zeg listen --json`, and the history record \
      also keeps the locale, microphones, every word's confidence and timing, and \
      the engine's alternative transcriptions. If the input isn't `zeg listen --json` \
      output, zeg warns and keeps its text: the `text` field of a JSON object, or \
      else the whole input.
      """
  )

  @OptionGroup var options: ConfigOptions

  @Option(help: ArgumentHelp("The history file, overriding the config.", valueName: "path"))
  var history: String?

  @Flag(help: "Read the output of `zeg listen --json` instead of plain text.")
  var json = false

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
    let rules: RuleSet
    let historyPath: String
    do {
      let config = try options.load()
      rules = try config.loadRules()
      historyPath =
        try history.map {
          try Config.resolve(argument: $0, environment: ProcessInfo.processInfo.environment)
        } ?? config.history
    } catch {
      // Print the dictation unchanged, so it can still be pasted, then fail.
      write(unchangedText(of: input, json: json))
      throw error
    }

    let result = ZegCore.finish(
      input: input,
      json: json,
      rules: rules,
      historyPath: historyPath,
      app: app,
      durationSeconds: duration
    )
    for warning in result.warnings {
      printError("warning: \(warning)")
    }
    if let output = result.output { write(output) }
  }

  /// Prints `text` with no trailing newline, unless stdout is a terminal.
  private func write(_ text: String) {
    guard !text.isEmpty else { return }
    let output = isatty(STDOUT_FILENO) != 0 ? text + "\n" : text
    FileHandle.standardOutput.write(Data(output.utf8))
  }
}
