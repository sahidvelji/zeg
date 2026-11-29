// The engine setup is adapted from yap (https://github.com/finnvoor/yap, CC0),
// Sources/yap/Dictate.swift at 1c33b04.

@preconcurrency import AVFoundation
import ArgumentParser
import Foundation
import Speech
import ZegCore

/// The pipe the SIGINT handler writes to; a C signal handler can't capture context.
nonisolated(unsafe) private var stopRequestWriteFD: Int32 = -1

/// The terminal settings to put back on exit, read by the SIGTERM handler.
nonisolated(unsafe) private var originalTerminal: termios?

struct Listen: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Transcribe the microphone until interrupted, then print the text.",
    discussion: """
      Prints finalized text on stdout as it is recognized, with no trailing newline \
      unless stdout is a terminal. SIGINT (Ctrl-C) stops recording and prints the \
      rest of the text; SIGTERM exits immediately. zeg also exits if the process \
      that started it exits.

      With --json, nothing is printed until SIGINT; then zeg prints one line of JSON \
      for `zeg finish --json`: the text, the locale and microphones used, and each \
      segment's words with their confidence and timing, plus the engine's alternative \
      transcriptions. It prints nothing if nothing was heard.
      """
  )

  static let fallbackLocale = Locale(identifier: "en-US")

  @OptionGroup var options: ConfigOptions

  @Option(
    name: .shortAndLong,
    help: """
      The locale to transcribe, as a BCP 47 tag, overriding the config. \
      Falls back to en-US if unsupported.
      """
  )
  var locale: String?

  @Flag(help: "Print the text and how it was heard as JSON for `zeg finish --json`.")
  var json = false

  @MainActor
  func run() async throws {
    // Handle SIGINT before any slow setup, so a stop that arrives early
    // waits in the stream until capture is running instead of being missed.
    let stopRequests = Self.stopRequests()
    // Hold the watch for the whole run; a released dispatch source stops firing.
    let parentWatch = Self.exitWhenParentExits()
    defer { parentWatch.cancel() }

    guard SpeechTranscriber.isAvailable else {
      throw ListenError.speechTranscriberUnavailable
    }
    let config = options.load().config
    let locale = try await Self.supportedLocale(for: Locale(identifier: locale ?? config.locale))

    // Only a few locales can be reserved at once; free the others for this one.
    let tag = locale.identifier(.bcp47)
    let reserved = await AssetInventory.reservedLocales
    for other in reserved where other.identifier(.bcp47) != tag {
      await AssetInventory.release(reservedLocale: other)
    }
    if !reserved.contains(where: { $0.identifier(.bcp47) == tag }) {
      try await AssetInventory.reserve(locale: locale)
    }

    let transcriber = SpeechTranscriber(
      locale: locale,
      transcriptionOptions: [],
      reportingOptions: json ? [.alternativeTranscriptions] : [],
      attributeOptions: json ? [.transcriptionConfidence, .audioTimeRange] : []
    )
    let modules: [any SpeechModule] = [transcriber]
    try await Self.installAssets(for: modules)

    guard
      let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules)
    else {
      throw ListenError.noCompatibleAudioFormat
    }

    let analyzer = SpeechAnalyzer(modules: modules)
    let (inputSequence, inputContinuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
    let capture = try MicrophoneCapture(
      targetFormat: targetFormat,
      inputContinuation: inputContinuation
    )
    let output = Task { [json] in try await Self.collectResults(of: transcriber, printing: !json) }
    try capture.start()
    try await analyzer.start(inputSequence: inputSequence)

    Terminal.hideControlCharacterEcho()
    defer { Terminal.restore() }
    if isatty(STDERR_FILENO) != 0 {
      printError("Listening… Press Ctrl-C to stop.")
    }

    // On SIGINT, stop the microphone and let the analyzer finish what it has heard.
    for await _ in stopRequests { break }
    // A second Ctrl-C kills zeg, in case finishing ever hangs.
    signal(SIGINT, SIG_DFL)
    Terminal.restore()
    capture.stop()
    try await analyzer.finalizeAndFinishThroughEndOfInput()

    // The results end once the analyzer finishes, except when it was stopped
    // before hearing anything; don't wait for them forever in that case.
    let deadline = Task {
      try await Task.sleep(for: .seconds(1))
      output.cancel()
    }
    defer { deadline.cancel() }
    let (text, segments) = try await output.value

    guard json, !text.isEmpty else { return }
    let transcript = Transcript(
      engine: HistoryRecord.speechTranscriber,
      locale: tag,
      microphones: capture.deviceNames,
      text: text,
      segments: segments
    )
    FileHandle.standardOutput.write(Data((try transcript.jsonLine() + "\n").utf8))
  }

  /// Collects each finalized result as it arrives, printing its text if `printing`,
  /// until the results end or the task is cancelled.
  private static func collectResults(
    of transcriber: SpeechTranscriber,
    printing: Bool
  ) async throws -> (text: String, segments: [Segment]) {
    var text = ""
    var segments: [Segment] = []
    defer {
      if printing, !text.isEmpty, isatty(STDOUT_FILENO) != 0 {
        FileHandle.standardOutput.write(Data("\n".utf8))
      }
    }
    do {
      for try await result in transcriber.results {
        segments.append(segment(from: result))
        var segmentText = String(result.text.characters)
        if text.isEmpty {
          segmentText = String(segmentText.drop(while: \.isWhitespace))
        }
        guard !segmentText.isEmpty else { continue }
        if printing {
          FileHandle.standardOutput.write(Data(segmentText.utf8))
        }
        text += segmentText
      }
    } catch  where Task.isCancelled {
      // Stopped by the deadline; keep what was collected.
    }
    return (text, segments)
  }

  /// Converts a finalized result, keeping times and confidences to three decimal places.
  private static func segment(from result: SpeechTranscriber.Result) -> Segment {
    func rounded(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
    let words = result.text.runs.map { run in
      Word(
        text: String(result.text[run.range].characters),
        confidence: run.transcriptionConfidence.map(rounded),
        start: run.audioTimeRange.map { rounded($0.start.seconds) },
        end: run.audioTimeRange.map { rounded($0.end.seconds) }
      )
    }
    // The engine lists the text it chose among its alternatives; keep only the others.
    let chosen = String(result.text.characters)
    let alternatives = result.alternatives.map { String($0.characters) }.filter { $0 != chosen }
    return Segment(
      start: rounded(result.range.start.seconds),
      end: rounded(result.range.end.seconds),
      words: words,
      alternatives: alternatives.isEmpty ? nil : alternatives
    )
  }

  /// Returns a stream that yields once per SIGINT, replacing the default handler.
  ///
  /// The handler is installed before this returns and writes to a pipe,
  /// so a signal that arrives before anyone reads the stream is kept, not lost.
  private static func stopRequests() -> AsyncStream<Void> {
    var fds: [Int32] = [-1, -1]
    pipe(&fds)
    let readFD = fds[0]
    stopRequestWriteFD = fds[1]
    signal(SIGINT) { _ in
      var byte: UInt8 = 1
      _ = write(stopRequestWriteFD, &byte, 1)
    }
    return AsyncStream { continuation in
      let source = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: .global())
      source.setEventHandler {
        var byte: UInt8 = 0
        _ = read(readFD, &byte, 1)
        continuation.yield()
      }
      source.resume()
      continuation.onTermination = { _ in source.cancel() }
    }
  }

  /// Exits as soon as the process that started zeg exits,
  /// so a crashed launcher never leaves the microphone recording with nobody to read the text.
  private static func exitWhenParentExits() -> any DispatchSourceProcess {
    let parent = getppid()
    let source = DispatchSource.makeProcessSource(
      identifier: parent,
      eventMask: .exit,
      queue: .global()
    )
    source.setEventHandler {
      printError("zeg: the process that started zeg exited; stopping")
      Terminal.restore()
      _exit(EXIT_FAILURE)
    }
    source.resume()
    // The parent may have exited before the watch began; zeg is then reparented.
    if getppid() != parent {
      _exit(EXIT_FAILURE)
    }
    return source
  }

  /// Returns `requested` if SpeechTranscriber supports it, otherwise warns and returns en-US.
  private static func supportedLocale(for requested: Locale) async throws -> Locale {
    let supported = await SpeechTranscriber.supportedLocales
    func isSupported(_ locale: Locale) -> Bool {
      supported.contains { $0.identifier(.bcp47) == locale.identifier(.bcp47) }
    }
    if isSupported(requested) {
      return requested
    }
    let requestedTag = requested.identifier(.bcp47)
    let fallbackTag = fallbackLocale.identifier(.bcp47)
    guard isSupported(fallbackLocale) else {
      throw ListenError.unsupportedLocale(requestedTag)
    }
    printError("warning: locale \(requestedTag) is not supported; using \(fallbackTag)")
    return fallbackLocale
  }

  /// Downloads the speech model if it isn't installed, showing progress on a terminal.
  private static func installAssets(for modules: [any SpeechModule]) async throws {
    guard let request = try await AssetInventory.assetInstallationRequest(supporting: modules)
    else { return }
    let showProgress = isatty(STDERR_FILENO) != 0
    let progress = request.progress
    let reporter = Task.detached {
      while showProgress, !Task.isCancelled, !progress.isFinished {
        let percent = Int(progress.fractionCompleted * 100)
        FileHandle.standardError.write(Data("\rDownloading speech model… \(percent)%".utf8))
        try? await Task.sleep(for: .milliseconds(200))
      }
    }
    do {
      try await request.downloadAndInstall()
    } catch {
      // End the progress line so the error starts on a line of its own.
      reporter.cancel()
      await reporter.value
      if showProgress { printError("") }
      throw error
    }
    reporter.cancel()
    await reporter.value
    if showProgress {
      printError("\rDownloading speech model… done")
    }
  }
}

enum ListenError: Error, LocalizedError {
  case speechTranscriberUnavailable
  case unsupportedLocale(String)
  case noCompatibleAudioFormat
  case microphoneUnavailable

  var errorDescription: String? {
    switch self {
    case .speechTranscriberUnavailable:
      "SpeechTranscriber is not available on this Mac."
    case .unsupportedLocale(let tag):
      "Neither \(tag) nor en-US is supported for transcription."
    case .noCompatibleAudioFormat:
      "No audio format is compatible with speech recognition."
    case .microphoneUnavailable:
      """
      The microphone could not be started. Grant microphone access to the app that runs \
      zeg (your terminal or Hammerspoon) in System Settings > Privacy & Security > \
      Microphone, then restart that app.
      """
    }
  }
}

/// Stops the terminal from echoing `^C` when Ctrl-C is pressed,
/// and puts the setting back however zeg exits, short of SIGKILL.
enum Terminal {
  static func hideControlCharacterEcho() {
    guard isatty(STDIN_FILENO) != 0 else { return }
    var original = termios()
    guard tcgetattr(STDIN_FILENO, &original) == 0 else { return }
    originalTerminal = original
    // SIGTERM still exits at once, but restores the terminal first.
    signal(SIGTERM) { _ in
      Terminal.restore()
      signal(SIGTERM, SIG_DFL)
      raise(SIGTERM)
    }
    var quiet = original
    quiet.c_lflag &= ~tcflag_t(ECHOCTL)
    tcsetattr(STDIN_FILENO, TCSANOW, &quiet)
  }

  /// Restores the saved settings; safe to call from a signal handler, and more than once.
  static func restore() {
    guard var original = originalTerminal else { return }
    tcsetattr(STDIN_FILENO, TCSANOW, &original)
  }
}

func printError(_ message: String) {
  FileHandle.standardError.write(Data((message + "\n").utf8))
}
