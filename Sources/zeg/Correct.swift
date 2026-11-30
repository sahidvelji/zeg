import ArgumentParser
import Foundation
import ZegCore

struct Correct: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Record what a dictation in history should have said.",
    discussion: """
      Reads changes from stdin, one `heard<TAB>meant` per line, and appends a record \
      to the corrections file with the history record's final text corrected: every \
      occurrence of each heard text replaced with its meant text, in order. Each heard \
      text must appear in the final text exactly, with the same case. Blank lines are \
      skipped, and empty input records that the dictation was right. Prints nothing \
      on success. History is never changed; the latest correction of a record wins.
      """
  )

  @OptionGroup var options: ConfigOptions

  @Argument(help: "The id of the history record to correct.")
  var id: String

  @Option(help: "What made the correction, saved in the record.")
  var source = "manual"

  func validate() throws {
    if source.isEmpty {
      throw ValidationError("--source must not be empty.")
    }
  }

  func run() throws {
    let config = try options.load()
    let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    try correct(
      id: id, input: input, source: source, historyPath: config.history,
      correctionsPath: config.corrections)
  }
}
