import ArgumentParser
import Foundation
import ZegCore

/// `zeg history`; named so it doesn't hide ZegCore's ``History``.
struct HistoryCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "history",
    abstract: "Print past dictations from the history file.",
    discussion: """
      With --last, prints the newest dictation's final text, as pasted, with no \
      trailing newline (unless stdout is a terminal), so it can be pasted again. \
      Only the end of the history file is read. If the history file is missing or \
      holds no dictations, zeg says so on stderr and exits with status 1.
      """
  )

  @OptionGroup var options: ConfigOptions

  @Flag(help: "Print the newest dictation's final text.")
  var last = false

  func validate() throws {
    guard last else {
      throw ValidationError("Missing --last; it is the only way to read history so far.")
    }
  }

  func run() throws {
    let (config, _) = options.load()
    guard let text = try History(path: config.history).newestFinal() else {
      throw NoDictations(path: config.history)
    }
    var output = text
    if isatty(STDOUT_FILENO) != 0 {
      output += "\n"
    }
    FileHandle.standardOutput.write(Data(output.utf8))
  }
}

/// Thrown when there is nothing to print; ArgumentParser prints it and exits with status 1.
struct NoDictations: Error, CustomStringConvertible {
  let path: String

  var description: String { "no dictations in \(path)" }
}
