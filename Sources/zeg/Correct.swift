import ArgumentParser
import Foundation
import ZegCore

extension CorrectionSource: ExpressibleByArgument {}

struct Correct: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Record what a dictation in history should have said.",
    discussion: """
      Reads changes from stdin, one `heard<TAB>meant` per line, and appends a record \
      to the corrections file with the history record's final text corrected: every \
      occurrence of each heard text replaced with its meant text. Heard texts match \
      whole words only, with the same case; each must appear in the final text, and \
      no two may be the same or overlap. Blank lines are skipped, and empty input \
      records that the dictation was right. Prints nothing on success.

      History is never changed. The latest correction of a record replaces any \
      earlier ones, so a follow-up correction must repeat every change it still wants.
      """
  )

  @OptionGroup var options: ConfigOptions

  @Argument(help: "The id of the history record to correct.")
  var id: String

  @Option(help: "What made the correction, saved in the record.")
  var source = CorrectionSource.manual

  func run() throws {
    let config = try options.load()
    let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    try correct(
      id: id, input: input, source: source, historyPath: config.history,
      correctionsPath: config.corrections)
  }
}
