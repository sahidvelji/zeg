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
      engine gets another, named with +rules, for the final text after replacement rules. \
      A record with no locale or microphone is grouped under unknown. The answer key \
      is the primary engine's final text plus the reviewer's fixes, so it favours the \
      primary engine wherever nobody corrected it.

      Words are split on whitespace, lowercased, trimmed of punctuation, and have \
      curly apostrophes made straight.

      dictations: reviewed dictations with text from the engine.
      words: words in their corrected text.
      WER: the word error rate, the fewest words substituted, deleted or inserted to \
      turn the engine's text into the corrected text, over words; it can exceed 100%. \
      The +rules row's WER is the share of words the corrections changed.
      right: the corrected phrases the engine got right, out of all of them. A \
      corrected phrase is a change [heard, meant] in a correction that changes words, \
      not only punctuation or case. The engine got it right when its text has the \
      meant words in a row at least as often as the corrected text does, and the \
      heard words no more often. The +rules row shows -, since corrections fix the \
      final text. On the primary engine's raw row, the right phrases are ones the \
      rules broke; another engine's are ones the primary engine missed.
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
