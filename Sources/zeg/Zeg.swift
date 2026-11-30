import ArgumentParser
import ZegCore

@main
struct Zeg: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "On-device dictation for macOS.",
    version: zegVersion,
    subcommands: [Listen.self, Finish.self, Correct.self, Accuracy.self, Check.self]
  )
}
