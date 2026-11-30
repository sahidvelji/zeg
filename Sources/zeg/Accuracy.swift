import ArgumentParser
import ZegCore

struct Accuracy: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Report how accurate each engine was on the corrected dictations.",
    discussion: """
      Pairs each history record that has a correction with its latest correction, \
      takes the corrected text as the answer key, and prints a table with a row per \
      locale, microphone and engine, so engines are compared on the same dictations. \
      Each engine in the records' outputs gets a row for its raw text, and the primary \
      engine gets another, named with +rules, for the final text after replacement rules.

      Words are split on whitespace, lowercased and trimmed of punctuation.

      dictations: reviewed dictations with text from the engine.
      words: words in their corrected text.
      WER: the word error rate, the fewest words substituted, deleted or inserted to \
      turn the engine's text into the corrected text, over words; it can exceed 100%. \
      The +rules row's WER is the share of words the corrections changed.
      phrases: the changes in the corrections that change words, not only \
      punctuation or case.
      right: the phrases the engine got right, meaning its text has the meant words \
      in a row, or, for a change that deletes text, lacks the heard words.
      """
  )

  @OptionGroup var options: ConfigOptions

  func run() throws {
    let config = try options.load()
    print(
      accuracyTable(try accuracy(historyPath: config.history, correctionsPath: config.corrections))
    )
  }
}
