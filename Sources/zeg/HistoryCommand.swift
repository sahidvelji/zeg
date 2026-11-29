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
      holds no dictations, zeg says so on stderr and exits with status 1, as it does \
      when the file can't be read or its newest record is malformed. So that it never \
      reads a history file that wasn't meant, an invalid --history, a config file that \
      can't be read, or an invalid `history` setting is an error too; other mistakes \
      in the config are warnings, and the config isn't read when --history is given.
      """
  )

  @OptionGroup var options: ConfigOptions

  @OptionGroup var history: HistoryOption

  @Flag(help: "Print the newest dictation's final text.")
  var last = false

  func validate() throws {
    guard last else {
      throw ValidationError("zeg history needs --last.")
    }
  }

  func run() throws {
    let path = try history.pathToRead(configPath: options.config)
    guard let text = try History(path: path).newestFinal() else {
      throw NoDictations(path: path)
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
