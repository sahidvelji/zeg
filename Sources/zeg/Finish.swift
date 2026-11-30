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
      also keeps the locale, microphones, whether voice processing was on \
      throughout, every word's confidence and timing, and the engine's alternative transcriptions. Input that isn't `zeg listen --json` \
      output is an error.

      With --cleanup, zeg also writes the text, after the rules, to the config's \
      cleanup_command, such as a language model's CLI, and prints what it prints \
      instead, saving both to history. If the command can't start, fails, prints \
      nothing, prints less than half or more than twice as much as it was given, \
      or takes longer than 15 seconds, zeg warns on stderr and prints the text as \
      the rules left it. SIGINT or SIGTERM during the cleanup kills the command; \
      zeg then saves the text without the cleanup, prints nothing and exits with \
      an error.
      """
  )

  @OptionGroup var options: ConfigOptions

  @Option(help: ArgumentHelp("The history file, overriding the config.", valueName: "path"))
  var history: String?

  @Flag(help: "Read the output of `zeg listen --json` instead of plain text.")
  var json = false

  @Flag(help: "Clean up the text with the config's cleanup_command.")
  var cleanup = false

  @Option(help: "The bundle id of the app the text is for, saved in history unless empty.")
  var app: String?

  @Option(
    help: ArgumentHelp("How long the recording lasted, saved in history.", valueName: "seconds"))
  var duration: Double?

  func validate() throws {
    if let duration, !duration.isFinite || duration < 0 {
      throw ValidationError("--duration must be a finite number of seconds, zero or more.")
    }
  }

  func run() async throws {
    // In `zeg listen | zeg finish`, Ctrl-C signals both processes. Ignore it when reading
    // from a pipe so finish still saves and prints what listen flushes; it ends at EOF.
    if isatty(STDIN_FILENO) == 0 {
      signal(SIGINT, SIG_IGN)
    }
    let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    let rules: RuleSet
    let historyPath: String
    let config: Config
    do {
      config = try options.load()
      rules = try config.loadRules()
      historyPath =
        try history.map {
          try Config.resolve(argument: $0, environment: ProcessInfo.processInfo.environment)
        } ?? config.history
    } catch {
      // Print the dictation unchanged, so it can still be pasted, then fail.
      printText(unchangedText(of: input, json: json))
      throw error
    }

    let result = try ZegCore.finish(
      input: input,
      json: json,
      rules: rules,
      cleanup: cleanup ? Cleanup(command: config.cleanupCommand) : nil,
      historyPath: historyPath,
      app: app,
      durationSeconds: duration
    )
    for warning in result.warnings {
      printError("warning: \(warning)")
    }
    if let signal = result.interruption { throw ExitCode(128 + signal) }
    if let output = result.output { printText(output) }
  }

}
