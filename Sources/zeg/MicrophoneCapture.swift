// Adapted from yap (https://github.com/finnvoor/yap, CC0),
// Sources/yap/MicrophoneCapture.swift at 1c33b04.

@preconcurrency import AVFoundation
import CoreAudio
import CoreMedia
import Speech

// MARK: - MicrophoneCapture

/// Captures the default input device and streams converted buffers to a `SpeechAnalyzer`.
///
/// Microphone capture has to keep working while other apps (video calls in particular) use the
/// same device. Two things go wrong with a plain `AVAudioEngine` in that situation:
///
/// - When another app enables voice processing (echo cancellation) on the mic, or the default
///   input device / its format changes, the engine posts `AVAudioEngineConfigurationChange` and
///   stops. It never restarts on its own, so capture silently goes dead.
/// - While another app has voice processing enabled, a non-voice-processing client only receives
///   the raw, unprocessed mic array channels, which are ~30-40 dB quieter than normal and too
///   quiet to transcribe.
///
/// To handle both, this enables voice processing on our own input node (which yields properly
/// processed, gain-controlled audio and coexists with other voice-processing clients), restarts
/// or rebuilds the engine when the configuration or default input device changes, and runs a
/// watchdog that rebuilds the engine whenever buffers stop arriving for any reason.
/// Voice processing can be turned off, since enabling it delays the start by about half a
/// second.
final class MicrophoneCapture: @unchecked Sendable {
  // MARK: Lifecycle

  init(
    targetFormat: AVAudioFormat,
    voiceProcessing: Bool,
    inputContinuation: AsyncStream<AnalyzerInput>.Continuation,
    onFirstAudio: (@Sendable () -> Void)? = nil
  ) throws {
    self.targetFormat = targetFormat
    self.voiceProcessing = voiceProcessing
    self.inputContinuation = inputContinuation
    self.onFirstAudio = onFirstAudio
    try queue.sync {
      active = try makeEngine(voiceProcessing: voiceProcessing)
    }
  }

  deinit {
    removeDefaultInputListener()
  }

  // MARK: Internal

  let targetFormat: AVAudioFormat
  /// Whether engines enable voice processing.
  let voiceProcessing: Bool
  let inputContinuation: AsyncStream<AnalyzerInput>.Continuation
  /// Called once, on the audio thread, when the first audio reaches the analyzer.
  let onFirstAudio: (@Sendable () -> Void)?

  /// When the first audio reached the analyzer, in `DispatchTime` uptime nanoseconds,
  /// or nil if none has yet.
  var firstAudioTime: UInt64? {
    lock.withLock { firstAudioUptime }
  }

  /// Whether all the audio that reached the analyzer was voice processed;
  /// false if any of it wasn't, because voice processing was off,
  /// failed to turn on, or was dropped by a rebuild. True until audio arrives.
  var allAudioVoiceProcessed: Bool {
    lock.withLock { heardOnlyVoiceProcessed }
  }

  /// The names of the input devices captured from, in the order used.
  var deviceNames: [String] {
    queue.sync { usedDeviceNames }
  }

  func start() throws {
    try queue.sync {
      guard let active else { throw ListenError.microphoneUnavailable }
      do {
        try active.engine.start()
      } catch {
        throw ListenError.microphoneUnavailable
      }
      activate(active)
      isStarted = true
      addDefaultInputListener()
      startWatchdog()
    }
  }

  func stop() {
    queue.sync {
      isStopped = true
      watchdog?.cancel()
      watchdog = nil
      removeDefaultInputListener()
      lock.withLock { activeGeneration = -1 }
      teardown(active)
      active = nil
    }
    inputContinuation.finish()
  }

  // MARK: Private

  private struct Engine {
    let engine: AVAudioEngine
    let generation: Int
    let inputDevice: AudioDeviceID
    /// Whether voice processing is actually on, which it isn't if enabling it failed.
    let voiceProcessing: Bool
    let configurationObserver: any NSObjectProtocol
  }

  private let queue = DispatchQueue(label: "zeg.microphone-capture")
  private let lock = NSLock()

  // Owned by `queue`.
  private var active: Engine?
  private var nextGeneration = 0
  private var isStarted = false
  private var isStopped = false
  private var rebuildPending = false
  private var consecutiveFailures = 0
  private var watchdog: (any DispatchSourceTimer)?
  private var defaultInputListener: AudioObjectPropertyListenerBlock?
  private var usedDeviceNames: [String] = []
  private var lastUsedDevice = AudioDeviceID(kAudioObjectUnknown)

  // Shared with the audio thread, guarded by `lock`.
  private var activeGeneration = -1
  private var lastBufferUptime: UInt64 = 0
  private var converter: AVAudioConverter?
  private var timelineStartHostTime: UInt64?
  private var framesEmitted: Int64 = 0
  private var firstAudioUptime: UInt64?
  private var activeVoiceProcessing = false
  private var heardOnlyVoiceProcessed = true

  private static let defaultInputAddress = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDefaultInputDevice,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
  )

  /// Rebuild the engine if no buffers arrive for this long (buffers normally arrive every ~100ms).
  private static let stallTimeout: UInt64 = 1_000_000_000
  /// Re-anchor the analyzer timeline when capture falls behind wall-clock time by more than this.
  private static let timelineGapThreshold: Double = 0.25

  private static func currentDefaultInputDevice() -> AudioDeviceID {
    var deviceID = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var address = defaultInputAddress
    AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
    return deviceID
  }

  /// The device's name as System Settings shows it, or nil if it has none.
  private static func name(of device: AudioDeviceID) -> String? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioObjectPropertyName,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var name: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr,
      let name
    else { return nil }
    return name.takeRetainedValue() as String
  }

  /// Makes the input device named `name` the system default input,
  /// so capture and voice processing record from it.
  /// Returns false if no input device has that name or it can't be made the default.
  static func makeDefaultInput(named name: String) -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    let system = AudioObjectID(kAudioObjectSystemObject)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
      return false
    }
    var devices = [AudioDeviceID](
      repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else {
      return false
    }
    guard var device = devices.first(where: { hasInput($0) && Self.name(of: $0) == name }) else {
      return false
    }
    if device == currentDefaultInputDevice() { return true }
    var defaultInput = defaultInputAddress
    return AudioObjectSetPropertyData(
      system, &defaultInput, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &device) == noErr
  }

  /// The name of the system default input, or nil if there is none.
  static var defaultInputName: String? {
    let device = currentDefaultInputDevice()
    return device == kAudioObjectUnknown ? nil : name(of: device)
  }

  /// Whether the device has input streams, so it can record.
  private static func hasInput(_ device: AudioDeviceID) -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreams,
      mScope: kAudioObjectPropertyScopeInput,
      mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
  }

  // MARK: Engine lifecycle (on `queue`)

  /// Builds a new, not yet started engine with a tap installed. Its buffers are ignored until
  /// it is activated, so it can be prepared while the previous engine keeps capturing.
  private func makeEngine(voiceProcessing: Bool) throws -> Engine {
    let inputDevice = Self.currentDefaultInputDevice()
    let engine = AVAudioEngine()
    let inputNode = engine.inputNode

    if voiceProcessing {
      do {
        try inputNode.setVoiceProcessingEnabled(true)
        inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(
          enableAdvancedDucking: false,
          duckingLevel: .min
        )
      } catch {
        // Fall back to unprocessed input.
      }
    }

    let inputFormat = inputNode.outputFormat(forBus: 0)
    guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
      throw ListenError.microphoneUnavailable
    }

    nextGeneration += 1
    let generation = nextGeneration
    inputNode.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buffer, time in
      self?.handleBuffer(buffer, time: time, generation: generation)
    }

    let observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: engine,
      queue: nil
    ) { [weak self] _ in
      guard let self else { return }
      queue.async { self.handleConfigurationChange(generation: generation) }
    }

    return Engine(
      engine: engine,
      generation: generation,
      inputDevice: inputDevice,
      voiceProcessing: inputNode.isVoiceProcessingEnabled,
      configurationObserver: observer
    )
  }

  private func activate(_ engine: Engine) {
    // Devices are told apart by id, since two can share a name.
    if engine.inputDevice != kAudioObjectUnknown, engine.inputDevice != lastUsedDevice {
      lastUsedDevice = engine.inputDevice
      usedDeviceNames.append(Self.name(of: engine.inputDevice) ?? "unnamed device")
    }
    lock.withLock {
      activeGeneration = engine.generation
      activeVoiceProcessing = engine.voiceProcessing
      converter = nil
      lastBufferUptime = DispatchTime.now().uptimeNanoseconds
    }
  }

  private func teardown(_ engine: Engine?) {
    guard let engine else { return }
    NotificationCenter.default.removeObserver(engine.configurationObserver)
    engine.engine.inputNode.removeTap(onBus: 0)
    engine.engine.stop()
  }

  /// `AVAudioEngineConfigurationChange` fires both for real changes (another app enabling voice
  /// processing, format changes) and as a side effect of setting up voice processing ourselves,
  /// so rebuilding on every notification can loop forever. Instead, leave a running engine
  /// alone and restart a stopped one, rebuilding only if that fails. The watchdog covers the
  /// case where the engine claims to be running but no longer delivers audio.
  private func handleConfigurationChange(generation: Int) {
    guard isStarted, !isStopped, let active, active.generation == generation else { return }
    guard !active.engine.isRunning else { return }
    do {
      try active.engine.start()
      lock.withLock { lastBufferUptime = DispatchTime.now().uptimeNanoseconds }
    } catch {
      scheduleRebuild()
    }
  }

  private func scheduleRebuild(after delay: DispatchTimeInterval = .milliseconds(100)) {
    guard isStarted, !isStopped, !rebuildPending else { return }
    rebuildPending = true
    // Changes tend to arrive in bursts; coalesce them.
    queue.asyncAfter(deadline: .now() + delay) { [self] in
      rebuildPending = false
      rebuild()
    }
  }

  /// Replaces the active engine. The old engine keeps capturing until the new one is running
  /// (setting up voice processing can take several seconds), so a working microphone is never
  /// interrupted by a rebuild.
  private func rebuild() {
    guard isStarted, !isStopped else { return }

    // If voice processing keeps failing on this device, alternate with plain capture so we
    // always end up with some working input.
    let useVoiceProcessing =
      voiceProcessing && (consecutiveFailures < 2 || consecutiveFailures.isMultiple(of: 2))

    var candidate: Engine?
    do {
      let engine = try makeEngine(voiceProcessing: useVoiceProcessing)
      candidate = engine
      try engine.engine.start()
    } catch {
      teardown(candidate)
      consecutiveFailures += 1
      // The device may be mid-switch; keep retrying with backoff until it comes back.
      let delay = min(250 * (1 << min(consecutiveFailures, 4)), 4000)
      scheduleRebuild(after: .milliseconds(delay))
      return
    }

    guard isStarted, !isStopped, let candidate else {
      teardown(candidate)
      return
    }
    let previous = active
    active = candidate
    activate(candidate)
    teardown(previous)
  }

  private func startWatchdog() {
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
    timer.setEventHandler { [weak self] in
      guard let self, isStarted, !isStopped, !rebuildPending else { return }
      let last = lock.withLock { lastBufferUptime }
      let silentFor = DispatchTime.now().uptimeNanoseconds &- last
      if silentFor > Self.stallTimeout {
        consecutiveFailures += 1
        rebuild()
      } else if silentFor < Self.stallTimeout / 2 {
        consecutiveFailures = 0
      }
    }
    timer.resume()
    watchdog = timer
  }

  private func addDefaultInputListener() {
    guard defaultInputListener == nil else { return }
    let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      // Runs on `queue`. Only rebuild if the default input really moved to another device.
      guard let self, isStarted, !isStopped,
        Self.currentDefaultInputDevice() != active?.inputDevice
      else { return }
      consecutiveFailures = 0
      // Give the new device a moment to settle; engines started mid-switch can come up silent.
      scheduleRebuild(after: .milliseconds(500))
    }
    var address = Self.defaultInputAddress
    let status = AudioObjectAddPropertyListenerBlock(
      AudioObjectID(kAudioObjectSystemObject), &address, queue, listener
    )
    if status == noErr {
      defaultInputListener = listener
    }
  }

  private func removeDefaultInputListener() {
    guard let listener = defaultInputListener else { return }
    var address = Self.defaultInputAddress
    AudioObjectRemovePropertyListenerBlock(
      AudioObjectID(kAudioObjectSystemObject), &address, queue, listener
    )
    defaultInputListener = nil
  }

  // MARK: Audio thread

  private func handleBuffer(_ buffer: AVAudioPCMBuffer, time: AVAudioTime, generation: Int) {
    guard buffer.frameLength > 0 else { return }

    lock.lock()
    defer { lock.unlock() }
    guard generation == activeGeneration else { return }
    lastBufferUptime = DispatchTime.now().uptimeNanoseconds

    if converter == nil || converter?.inputFormat != buffer.format {
      converter = AVAudioConverter(from: buffer.format, to: targetFormat)
      // Voice processing delivers the processed signal duplicated across every channel, and
      // raw multi-channel input has a usable mic on channel 0, so take the first channel only.
      converter?.channelMap = Array(repeating: 0, count: Int(targetFormat.channelCount))
    }
    guard let converter else { return }

    let frameCapacity =
      AVAudioFrameCount(
        ceil(Double(buffer.frameLength) * targetFormat.sampleRate / buffer.format.sampleRate)
      ) + 32
    guard
      let convertedBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: frameCapacity)
    else { return }

    var error: NSError?
    nonisolated(unsafe) var consumed = false
    nonisolated(unsafe) let sourceBuffer = buffer
    let status = converter.convert(to: convertedBuffer, error: &error) { _, outStatus in
      if consumed {
        outStatus.pointee = .noDataNow
        return nil
      }
      consumed = true
      outStatus.pointee = .haveData
      return sourceBuffer
    }

    guard status != .error, error == nil else {
      // Drop the converter so the next buffer gets a fresh one.
      self.converter = nil
      return
    }
    guard convertedBuffer.frameLength > 0 else { return }

    let startTime = timelineStartTime(for: time)
    framesEmitted += Int64(convertedBuffer.frameLength)
    inputContinuation.yield(AnalyzerInput(buffer: convertedBuffer, bufferStartTime: startTime))
    if !activeVoiceProcessing { heardOnlyVoiceProcessed = false }
    if firstAudioUptime == nil {
      firstAudioUptime = DispatchTime.now().uptimeNanoseconds
      onFirstAudio?()
    }
  }

  /// Keeps the analyzer timeline aligned with wall-clock time across interruptions, so
  /// timestamps stay correct (and in sync with system audio) after a gap. Returns `nil` while
  /// buffers are contiguous. Must be called with `lock` held.
  private func timelineStartTime(for time: AVAudioTime) -> CMTime? {
    guard time.isHostTimeValid else { return nil }
    guard let start = timelineStartHostTime else {
      timelineStartHostTime = time.hostTime
      return nil
    }
    guard time.hostTime > start else { return nil }

    let elapsed = AVAudioTime.seconds(forHostTime: time.hostTime - start)
    let emitted = Double(framesEmitted) / targetFormat.sampleRate
    guard elapsed - emitted > Self.timelineGapThreshold else { return nil }

    framesEmitted = Int64(elapsed * targetFormat.sampleRate)
    return CMTime(value: framesEmitted, timescale: CMTimeScale(targetFormat.sampleRate))
  }
}
