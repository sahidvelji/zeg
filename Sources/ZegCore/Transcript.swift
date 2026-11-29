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
  /// The whole text, as `zeg listen` prints it without `--json`:
  /// the segments' words joined, without the first segment's leading whitespace.
  package var text: String
  /// The finalized segments, in order.
  package var segments: [Segment]

  package init(
    engine: String, locale: String, microphones: [String], text: String, segments: [Segment]
  ) {
    self.engine = engine
    self.locale = locale
    self.microphones = microphones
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
  /// One run of the engine's text, roughly a word, with what the engine said about it.
  package struct Run: Sendable {
    package var text: String
    package var confidence: Double?
    package var start: Double?
    package var end: Double?

    package init(text: String, confidence: Double?, start: Double?, end: Double?) {
      self.text = text
      self.confidence = confidence
      self.start = start
      self.end = end
    }
  }

  /// One finalized result from the engine.
  package struct EngineResult: Sendable {
    package var runs: [Run]
    package var start: Double?
    package var end: Double?
    package var alternatives: [String]

    package init(runs: [Run], start: Double?, end: Double?, alternatives: [String]) {
      self.runs = runs
      self.start = start
      self.end = end
      self.alternatives = alternatives
    }
  }

  package private(set) var text = ""
  package private(set) var segments: [Segment] = []

  package init() {}

  /// Adds a finalized result and returns the text to print for it, which is empty
  /// for a result with no words. Times and confidences keep three decimal places,
  /// and a time that isn't a finite number becomes nil.
  package mutating func add(
    runs: [Run], start: Double?, end: Double?, alternatives: [String]
  ) -> String {
    let chosen = runs.map(\.text).joined()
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
    let others = alternatives.filter {
      $0.trimmingCharacters(in: .whitespacesAndNewlines) != trimmedChosen
    }
    segments.append(
      Segment(
        start: rounded(start),
        end: rounded(end),
        words: runs.map {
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
  ) async -> (any Error)? where Results.Element == EngineResult {
    do {
      for try await result in results {
        let printed = add(
          runs: result.runs, start: result.start, end: result.end,
          alternatives: result.alternatives)
        if !printed.isEmpty { onText(printed) }
      }
      return nil
    } catch {
      return Task.isCancelled ? nil : error
    }
  }

  /// The transcript so far, or nil if nothing was heard.
  package func transcript(engine: String, locale: String, microphones: [String]) -> Transcript? {
    guard !text.isEmpty else { return nil }
    return Transcript(
      engine: engine, locale: locale, microphones: microphones, text: text, segments: segments)
  }
}

extension Transcript {
  /// The transcript as one line of JSON, without the trailing newline.
  package func jsonLine() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(self), as: UTF8.self)
  }

  /// Parses what `zeg listen --json` printed.
  package static func parse(_ json: String) throws -> Transcript {
    try JSONDecoder().decode(Transcript.self, from: Data(json.utf8))
  }

  /// The transcript with values outside their range dropped: a confidence outside 0 to 1
  /// and negative times, which the engine never reports but other input might.
  package func droppingInvalidValues() -> Transcript {
    func time(_ value: Double?) -> Double? { value.flatMap { $0 >= 0 ? $0 : nil } }
    var transcript = self
    transcript.segments = segments.map { segment in
      var segment = segment
      segment.start = time(segment.start)
      segment.end = time(segment.end)
      segment.words = segment.words.map { word in
        var word = word
        word.confidence = word.confidence.flatMap { (0...1).contains($0) ? $0 : nil }
        word.start = time(word.start)
        word.end = time(word.end)
        return word
      }
      return segment
    }
    return transcript
  }

  /// The `text` of a JSON object that isn't a whole transcript, such as one from
  /// another zeg version, or nil if `json` isn't an object with a string `text`.
  package static func text(ofPartial json: String) -> String? {
    let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
    return object?["text"] as? String
  }
}
