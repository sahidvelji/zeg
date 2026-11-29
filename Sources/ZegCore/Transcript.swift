import Foundation

/// What `zeg listen --json` prints and `zeg finish --json` reads:
/// the text, plus the detail about how it was heard that plain text loses.
package struct Transcript: Codable, Equatable, Sendable {
  /// The engine that transcribed, such as `speechtranscriber`.
  package var engine: String
  /// The locale actually transcribed, as a BCP 47 tag,
  /// which differs from the configured one when that isn't supported.
  package var locale: String
  /// The input devices that recorded, in the order used;
  /// more than one when the default input changed while recording.
  package var microphones: [String]
  /// Whether all the audio the engine heard was voice processed;
  /// false if any of it wasn't, including when turning voice processing on failed.
  package var voiceProcessing: Bool
  /// The whole text, as `zeg listen` prints it without `--json`:
  /// the segments' words joined, without the first segment's leading whitespace.
  package var text: String
  /// The finalized segments, in order.
  package var segments: [Segment]

  package enum CodingKeys: String, CodingKey {
    case engine, locale, microphones, text, segments
    case voiceProcessing = "voice_processing"
  }

  package init(
    engine: String, locale: String, microphones: [String], voiceProcessing: Bool, text: String,
    segments: [Segment]
  ) {
    self.engine = engine
    self.locale = locale
    self.microphones = microphones
    self.voiceProcessing = voiceProcessing
    self.text = text
    self.segments = segments
  }
}

/// A stretch of audio that the engine finalized as one result.
package struct Segment: Codable, Equatable, Sendable {
  /// Where the segment starts in the recording, in seconds, when known.
  package var start: Double?
  /// Where the segment ends in the recording, in seconds, when known.
  package var end: Double?
  /// The segment's words. Their texts, joined, give the segment's text exactly.
  package var words: [Word]
  /// The engine's other transcriptions of the segment, in the engine's order;
  /// nil when it offered nothing besides the text it chose.
  package var alternatives: [String]?

  package init(start: Double?, end: Double?, words: [Word], alternatives: [String]? = nil) {
    self.start = start
    self.end = end
    self.words = words
    self.alternatives = alternatives
  }
}

/// A word as the engine reported it.
package struct Word: Codable, Equatable, Sendable {
  /// The word with the spaces and punctuation the engine attached, such as `" staging,"`.
  package var text: String
  /// How sure the engine was, from 0 to 1, when it said.
  package var confidence: Double?
  /// Where the word starts in the recording, in seconds, when known.
  package var start: Double?
  /// Where the word ends in the recording, in seconds, when known.
  package var end: Double?

  package init(text: String, confidence: Double? = nil, start: Double? = nil, end: Double? = nil) {
    self.text = text
    self.confidence = confidence
    self.start = start
    self.end = end
  }
}

/// Builds a ``Transcript`` from the engine's finalized results, one at a time.
package struct TranscriptBuilder: Sendable {
  package private(set) var text = ""
  package private(set) var segments: [Segment] = []

  package init() {}

  /// Adds a finalized result, as the engine reported it with every alternative it offered,
  /// and returns the text to print for it, which is empty for a result with no words.
  /// Times and confidences keep three decimal places,
  /// and a time that isn't a finite number becomes nil.
  package mutating func add(_ result: Segment) -> String {
    let chosen = result.words.map(\.text).joined()
    var printed = chosen
    if text.isEmpty {
      printed = String(printed.drop(while: \.isWhitespace))
    }
    guard !printed.isEmpty else { return "" }
    text += printed

    func rounded(_ value: Double?) -> Double? {
      guard let value, value.isFinite else { return nil }
      return (value * 1000).rounded() / 1000
    }
    // The engine lists the text it chose among its alternatives; keep only the others.
    // Spacing is ignored, so a chosen " Fargate" also drops an alternative "Fargate".
    let trimmedChosen = chosen.trimmingCharacters(in: .whitespacesAndNewlines)
    let others = (result.alternatives ?? []).filter {
      $0.trimmingCharacters(in: .whitespacesAndNewlines) != trimmedChosen
    }
    segments.append(
      Segment(
        start: rounded(result.start),
        end: rounded(result.end),
        words: result.words.map {
          Word(
            text: $0.text, confidence: rounded($0.confidence), start: rounded($0.start),
            end: rounded($0.end))
        },
        alternatives: others.isEmpty ? nil : others
      )
    )
    return printed
  }

  /// Adds each result until `results` ends, passing the text to print for each to `onText`.
  ///
  /// Returns the error the results ended with, or nil if they ended normally or the task
  /// was cancelled. What was collected is kept either way, so a dictation is never lost.
  package mutating func addAll<Results: AsyncSequence>(
    _ results: Results,
    onText: (String) -> Void
  ) async -> (any Error)? where Results.Element == Segment {
    do {
      for try await result in results {
        let printed = add(result)
        if !printed.isEmpty { onText(printed) }
      }
      return nil
    } catch {
      return Task.isCancelled ? nil : error
    }
  }

  /// The transcript so far, or nil if nothing was heard.
  package func transcript(
    engine: String, locale: String, microphones: [String], voiceProcessing: Bool
  ) -> Transcript? {
    guard !text.isEmpty else { return nil }
    return Transcript(
      engine: engine, locale: locale, microphones: microphones,
      voiceProcessing: voiceProcessing, text: text, segments: segments)
  }
}

extension Transcript {
  /// Parses what `zeg listen --json` printed.
  package static func parse(_ json: String) throws -> Transcript {
    try JSONDecoder().decode(Transcript.self, from: Data(json.utf8))
  }
}

extension Encodable {
  /// The value as one line of JSON with sorted keys, without the trailing newline.
  package func jsonLine() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(self), as: UTF8.self)
  }
}
