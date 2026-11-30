// The engine setup is adapted from yap (https://github.com/finnvoor/yap, CC0),
// Sources/yap/Dictate.swift at 1c33b04.

@preconcurrency import AVFoundation
import ArgumentParser
import Foundation
import Speech
import ZegCore

struct Listen: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Transcribe the microphone until interrupted, then print the text.",
    discussion: """
      Prints finalized text on stdout as it is recognized, with no trailing newline \
      unless stdout is a terminal. SIGINT (Ctrl-C) stops recording and prints the \
      rest of the text; SIGTERM exits immediately. zeg also exits if the process \
      that started it exits.

      With --json, nothing is printed until SIGINT; then zeg prints one line of JSON \
      for `zeg finish --json`: the text, the locale and microphones used, whether \
      voice processing was on throughout, and each segment's words with their confidence and \
      timing, plus the engine's alternative transcriptions. It prints nothing if nothing was heard. Anything that ends zeg \
      other than one SIGINT, such as SIGTERM or a second Ctrl-C, loses the text.

      With --finish, nothing is printed until SIGINT either; then zeg applies the \
      replacement rules, saves the dictation to history and prints the result, as \
      `zeg listen --json | zeg finish --json` does, recording how long it listened. \
      If a rule file has a mistake, zeg prints the text unchanged, saves nothing, \
      and exits with an error. With --cleanup too, zeg cleans up the result with the \
      config's cleanup_command, as `zeg finish --cleanup` does.

      With the microphones setting, zeg first makes the first of those devices that \
      is available the system default input; if none is, zeg warns and records from \
      the default.

      With --ready-file, zeg creates that file once audio from the microphone \
      reaches the speech engine, so a caller can show when to start speaking. The \
      file holds the name of the microphone recording when none of the configured \
      ones is available, and is empty otherwise.

      If zeg hasn't heard everything 10 seconds after SIGINT, even while it is still \
      starting up or downloading the speech model, it exits with an error, losing the text.
      """
  )

  @OptionGroup var options: ConfigOptions

  @Option(
    name: .shortAndLong,
    help: """
      The locale to transcribe, as a BCP 47 tag, overriding the config. \
      An unsupported locale is an error.
      """
  )
  var locale: String?

  @Flag(help: "Print the text and how it was heard as JSON for `zeg finish --json`.")
  var json = false

  @Flag(help: "Apply the replacement rules, save to history and print the result.")
  var finish = false

  @Flag(help: "With --finish, clean up the text with the config's cleanup_command.")
  var cleanup = false

  @Option(help: "With --finish, the bundle id of the app the text is for, saved in history.")
  var app: String?

  @Option(
    help: ArgumentHelp(
      "Create this file once the microphone's audio is being transcribed.",
      valueName: "path"
    )
  )
  var readyFile: String?

  /// How long zeg may take to stop after SIGINT before it gives up.
  private static let stopTimeout = 10

  func validate() throws {
    if finish, json {
      throw ValidationError("--finish and --json can't be used together.")
    }
    if app != nil, !finish {
      throw ValidationError("--app needs --finish.")
    }
    if cleanup, !finish {
      throw ValidationError("--cleanup needs --finish.")
    }
  }

  @MainActor
  func run() async throws {
    // The parent-exit watch stops zeg with SIGTERM, which a launcher may have ignored.
    signal(SIGTERM, SIG_DFL)
    // If zeg hasn't heard everything soon after SIGINT, even while still starting up,
    // it gives up rather than leave its caller waiting; cancelled once results are in.
    let stopTimeout = DispatchWorkItem {
      printError(
        "zeg: listen didn't stop within \(Self.stopTimeout) seconds, so the text was lost")
      _exit(EXIT_FAILURE)
    }
    // Handle SIGINT before any slow setup, so a stop that arrives early
    // waits in the stream until capture is running instead of being missed.
    let stopRequests = Self.stopRequests {
      DispatchQueue.global().asyncAfter(
        deadline: .now() + .seconds(Self.stopTimeout), execute: stopTimeout)
    }
    // Hold the watch for the whole run; a released dispatch source stops firing.
    let parentWatch = Self.exitWhenParentExits()
    defer { parentWatch.cancel() }

    guard SpeechTranscriber.isAvailable else {
      throw ListenError.speechTranscriberUnavailable
    }
    let config = try options.load()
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

    // Keep how the text was heard for --json, and for the history record with --finish.
    let detailed = json || finish
    let transcriber = SpeechTranscriber(
      locale: locale,
      transcriptionOptions: [],
      reportingOptions: detailed ? [.alternativeTranscriptions] : [],
      attributeOptions: detailed ? [.transcriptionConfidence, .audioTimeRange] : []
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
    var onFirstAudio: (@Sendable () -> Void)?
    // Voice processing records from the system default input, so switch the default
    // rather than pick a device for the engine. The first one available wins;
    // with none available, record anyway.
    var otherMicrophone: String?
    if !config.microphones.isEmpty,
      !config.microphones.contains(where: { MicrophoneCapture.makeDefaultInput(named: $0) })
    {
      let current = MicrophoneCapture.defaultInputName ?? "no microphone"
      otherMicrophone = current
      let names = config.microphones.joined(separator: ", ")
      printError(
        "warning: none of the microphones \(names) is available; recording from \(current)")
    }
    if let readyFile {
      onFirstAudio = { [otherMicrophone] in
        Self.createReadyFile(at: readyFile, contents: otherMicrophone ?? "")
      }
    }
    let capture = try MicrophoneCapture(
      targetFormat: targetFormat,
      voiceProcessing: config.voiceProcessing,
      inputContinuation: inputContinuation,
      onFirstAudio: onFirstAudio
    )
    let output = Task { await Self.collectResults(of: transcriber, printing: !detailed) }
    try capture.start()
    try await analyzer.start(inputSequence: inputSequence)

    if isatty(STDERR_FILENO) != 0 {
      printError("Listening… Press Ctrl-C to stop.")
    }

    // On SIGINT, stop the microphone and let the analyzer finish what it has heard.
    for await _ in stopRequests { break }
    let stoppedAt = DispatchTime.now().uptimeNanoseconds
    // A second Ctrl-C kills zeg, in case finishing ever hangs.
    signal(SIGINT, SIG_DFL)
    capture.stop()
    // Print what was heard even if finishing fails, then report the failure.
    var finishError: (any Error)?
    do {
      try await analyzer.finalizeAndFinishThroughEndOfInput()
    } catch {
      finishError = error
    }

    // The results end once the analyzer finishes, except when it was stopped
    // before hearing anything; don't wait for them forever in that case.
    let deadline = Task {
      try await Task.sleep(for: .seconds(1))
      output.cancel()
    }
    defer { deadline.cancel() }
    let (builder, resultsError) = await output.value
    // Everything heard is in; never interrupt the history write or the printing.
    stopTimeout.cancel()

    let transcript = builder.transcript(
      engine: HistoryRecord.speechTranscriber, locale: tag, microphones: capture.deviceNames,
      voiceProcessing: capture.allAudioVoiceProcessed)
    if json, let transcript {
      // The builder keeps only finite numbers, so encoding can't fail.
      FileHandle.standardOutput.write(Data((try transcript.jsonLine() + "\n").utf8))
    }
    if finish, let transcript {
      // Listened from the first audio, the moment the caller showed to start speaking;
      // a stop that arrived before any audio listened for no time.
      let duration = capture.firstAudioTime.map { first in
        stoppedAt > first ? (Double(stoppedAt - first) / 1_000_000).rounded() / 1000 : 0
      }
      try finishDictation(transcript, config: config, durationSeconds: duration)
    }
    if let error = finishError ?? resultsError { throw error }
  }

  /// Applies the rules to `transcript`, saves it to history and prints the result,
  /// as `zeg finish --json` does.
  private func finishDictation(
    _ transcript: Transcript,
    config: Config,
    durationSeconds: Double?
  ) throws {
    let rules: RuleSet
    do {
      rules = try config.loadRules()
    } catch {
      // Print the dictation unchanged, so it can still be pasted, then fail.
      printText(transcript.text.trimmingCharacters(in: .whitespacesAndNewlines))
      throw error
    }
    let result = ZegCore.finish(
      text: transcript.text,
      transcript: transcript,
      rules: rules,
      cleanup: cleanup ? Cleanup(command: config.cleanupCommand) : nil,
      historyPath: config.history,
      app: app,
      durationSeconds: durationSeconds
    )
    for warning in result.warnings {
      printError("warning: \(warning)")
    }
    if let signal = result.interruption { throw ExitCode(128 + signal) }
    if let output = result.output { printText(output) }
  }

  /// Creates the ready file off the audio thread, so file I/O never delays audio.
  /// It's written whole, so the file never appears without its contents.
  private static func createReadyFile(at path: String, contents: String) {
    DispatchQueue.global().async {
      do {
        try Data(contents.utf8).write(to: URL(filePath: path), options: .atomic)
      } catch {
        printError("zeg: can't create the ready file \(path)")
      }
    }
  }

  /// Collects each finalized result as it arrives, printing its text if `printing`,
  /// until the results end or the task is cancelled. Returns what was collected,
  /// plus the error the results ended with, if any.
  private static func collectResults(
    of transcriber: SpeechTranscriber,
    printing: Bool
  ) async -> (TranscriptBuilder, (any Error)?) {
    var builder = TranscriptBuilder()
    let results = transcriber.results.map { result in
      Segment(
        start: result.range.start.seconds,
        end: result.range.end.seconds,
        words: result.text.runs.map { run in
          Word(
            text: String(result.text[run.range].characters),
            confidence: run.transcriptionConfidence,
            start: run.audioTimeRange?.start.seconds,
            end: run.audioTimeRange?.end.seconds
          )
        },
        alternatives: result.alternatives.map { String($0.characters) }
      )
    }
    let error = await builder.addAll(results) { text in
      if printing { FileHandle.standardOutput.write(Data(text.utf8)) }
    }
    if printing, !builder.text.isEmpty, isatty(STDOUT_FILENO) != 0 {
      FileHandle.standardOutput.write(Data("\n".utf8))
    }
    return (builder, error)
  }

  /// Returns a stream that yields once per SIGINT, replacing the default handler,
  /// and calls `onStop` as each SIGINT arrives, before anyone reads the stream.
  ///
  /// The signal source is running before this returns,
  /// so a signal that arrives before anyone reads the stream is kept, not lost.
  private static func stopRequests(onStop: @escaping @Sendable () -> Void) -> AsyncStream<Void> {
    signal(SIGINT, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    return AsyncStream { continuation in
      source.setEventHandler {
        onStop()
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
      // SIGTERM rather than exiting, so a cleanup in progress saves the dictation first.
      kill(getpid(), SIGTERM)
    }
    source.resume()
    // The parent may have exited before the watch began; zeg is then reparented.
    if getppid() != parent {
      _exit(EXIT_FAILURE)
    }
    return source
  }

  /// Returns `requested` if SpeechTranscriber supports it, and throws otherwise.
  private static func supportedLocale(for requested: Locale) async throws -> Locale {
    let tag = requested.identifier(.bcp47)
    guard await SpeechTranscriber.supportedLocales.contains(where: { $0.identifier(.bcp47) == tag })
    else {
      throw ListenError.unsupportedLocale(tag)
    }
    return requested
  }

  /// Downloads the speech model if it isn't installed, showing progress on a terminal.
  ///
  /// A request comes back even when the model is installed, and then finishes in
  /// milliseconds, so progress appears only once a download has run for a moment.
  private static func installAssets(for modules: [any SpeechModule]) async throws {
    guard let request = try await AssetInventory.assetInstallationRequest(supporting: modules)
    else { return }
    let progress = request.progress
    // Returns whether it printed a progress line.
    let reporter = Task.detached { () -> Bool in
      guard isatty(STDERR_FILENO) != 0 else { return false }
      try? await Task.sleep(for: .milliseconds(500))
      var printed = false
      while !Task.isCancelled, !progress.isFinished {
        let percent = Int(progress.fractionCompleted * 100)
        FileHandle.standardError.write(Data("\rDownloading speech model… \(percent)%".utf8))
        printed = true
        try? await Task.sleep(for: .milliseconds(200))
      }
      return printed
    }
    do {
      try await request.downloadAndInstall()
    } catch {
      reporter.cancel()
      // End the progress line so the error starts on a line of its own.
      if await reporter.value { printError("") }
      throw error
    }
    reporter.cancel()
    if await reporter.value {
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
      "\(tag) is not supported for transcription."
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

func printError(_ message: String) {
  FileHandle.standardError.write(Data((message + "\n").utf8))
}

/// Prints `text` with no trailing newline, unless stdout is a terminal.
func printText(_ text: String) {
  guard !text.isEmpty else { return }
  let output = isatty(STDOUT_FILENO) != 0 ? text + "\n" : text
  FileHandle.standardOutput.write(Data(output.utf8))
}
