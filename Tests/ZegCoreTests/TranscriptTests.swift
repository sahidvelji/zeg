import Foundation
import Testing
import ZegCore

/// A made-up transcript with one unsure segment, shaped like `zeg listen --json` output.
let testTranscript = Transcript(
  engine: "speechtranscriber",
  locale: "en-CA",
  microphones: ["Made-up Microphone"],
  voiceProcessing: true,
  text: "Deploy the Fargate service.",
  segments: [
    Segment(
      start: 0,
      end: 0.66,
      words: [
        Word(text: "Deploy", confidence: 0.986, start: 0, end: 0.48),
        Word(text: " the", confidence: 0.995, start: 0.48, end: 0.66),
      ]
    ),
    Segment(
      start: 0.66,
      end: 1.14,
      words: [Word(text: " Fargate", confidence: 0.532, start: 0.66, end: 1.14)],
      alternatives: [" far gate", " Far Gate"]
    ),
    Segment(
      start: 1.14,
      end: 1.68,
      words: [Word(text: " service.", confidence: 0.769, start: 1.14, end: 1.68)]
    ),
  ]
)

@Suite struct TranscriptTests {
  @Test func readsBackWhatItWrites() throws {
    let line = try testTranscript.jsonLine()
    #expect(!line.contains("\n"))
    #expect(try Transcript.parse(line) == testTranscript)
  }

  @Test func omitsWhatTheEngineDidNotReport() throws {
    let transcript = Transcript(
      engine: "speechtranscriber",
      locale: "en-US",
      microphones: [],
      voiceProcessing: false,
      text: "Hi.",
      segments: [Segment(start: 0, end: 1, words: [Word(text: "Hi.")])]
    )
    #expect(
      try transcript.jsonLine()
        == """
        {"engine":"speechtranscriber","locale":"en-US","microphones":[],\
        "segments":[{"end":1,"start":0,"words":[{"text":"Hi."}]}],"text":"Hi.",\
        "voice_processing":false}
        """
    )
  }

  @Test func rejectsTextThatIsNotATranscript() {
    #expect(throws: (any Error).self) { try Transcript.parse("Deploy the service.") }
    #expect(throws: (any Error).self) { try Transcript.parse(#"{"text":"no engine"}"#) }
  }
}

@Suite struct TranscriptBuilderTests {
  @Test func joinsSegmentsAndTrimsOnlyTheFirstLeadingSpace() throws {
    var builder = TranscriptBuilder()
    #expect(
      builder.add(
        Segment(
          start: 0, end: 0.4804,
          words: [Word(text: " Deploy", confidence: 0.9861, start: 0, end: 0.4804)],
          alternatives: [" Deploy"])) == "Deploy")
    #expect(
      builder.add(
        Segment(
          start: 0.66, end: 1.14,
          words: [Word(text: " Fargate.", confidence: 0.532, start: 0.66, end: 1.14)],
          alternatives: [" Fargate.", " far gate."])) == " Fargate.")
    #expect(builder.text == "Deploy Fargate.")
    let transcript = try #require(
      builder.transcript(
        engine: "speechtranscriber", locale: "en-CA", microphones: ["Mic"], voiceProcessing: true))
    #expect(
      transcript.segments == [
        // Words keep the engine's text exactly, so they join to the segment's text.
        Segment(
          start: 0, end: 0.48,
          words: [Word(text: " Deploy", confidence: 0.986, start: 0, end: 0.48)]),
        // Only the alternatives other than the chosen text are kept.
        Segment(
          start: 0.66, end: 1.14,
          words: [Word(text: " Fargate.", confidence: 0.532, start: 0.66, end: 1.14)],
          alternatives: [" far gate."]),
      ])
  }

  @Test func skipsResultsWithNoText() {
    var builder = TranscriptBuilder()
    #expect(
      builder.add(
        Segment(
          start: 0, end: 1, words: [],
          alternatives: [])) == "")
    #expect(
      builder.add(
        Segment(
          start: 1, end: 2, words: [Word(text: "  ", confidence: nil, start: nil, end: nil)],
          alternatives: [])) == "")
    #expect(builder.segments.isEmpty)
    #expect(
      builder.transcript(engine: "e", locale: "en-CA", microphones: [], voiceProcessing: true)
        == nil)
  }

  @Test func keepsWhitespaceBetweenSegmentsAfterTheFirst() {
    var builder = TranscriptBuilder()
    _ = builder.add(
      Segment(
        start: 0, end: 1, words: [Word(text: "Done.", confidence: nil, start: nil, end: nil)],
        alternatives: []))
    // As plain output does, so the text keeps the engine's spacing.
    #expect(
      builder.add(
        Segment(
          start: 1, end: 2, words: [Word(text: " ", confidence: nil, start: nil, end: nil)],
          alternatives: [])) == " ")
    #expect(builder.text == "Done. ")
    #expect(builder.segments.count == 2)
  }

  @Test func dropsTheChosenTextFromAlternativesIgnoringSpacing() {
    var builder = TranscriptBuilder()
    _ = builder.add(
      Segment(
        start: 0, end: 1, words: [Word(text: " Fargate", confidence: 0.6, start: 0, end: 1)],
        alternatives: ["Fargate", " far gate"]))
    #expect(builder.segments.first?.alternatives == [" far gate"])
    // Alternatives that leave out the chosen text are kept whole.
    _ = builder.add(
      Segment(
        start: 1, end: 2, words: [Word(text: " service", confidence: 0.4, start: 1, end: 2)],
        alternatives: [" Service"]))
    #expect(builder.segments.last?.alternatives == [" Service"])
  }

  @Test func keepsWhatWasCollectedWhenTheResultsFail() async {
    struct EngineFailure: Error {}
    let (results, continuation) = AsyncThrowingStream.makeStream(
      of: Segment.self)
    continuation.yield(
      Segment(
        start: 0, end: 1,
        words: [Word(text: "Deploy the service.", confidence: 0.9, start: 0, end: 1)]))
    continuation.finish(throwing: EngineFailure())

    var builder = TranscriptBuilder()
    var printed: [String] = []
    let error = await builder.addAll(results) { printed.append($0) }
    #expect(error is EngineFailure)
    #expect(printed == ["Deploy the service."])
    #expect(builder.text == "Deploy the service.")
  }

  @Test func reportsNoErrorWhenTheResultsEnd() async {
    let (results, continuation) = AsyncThrowingStream.makeStream(
      of: Segment.self)
    continuation.finish()
    var builder = TranscriptBuilder()
    #expect(await builder.addAll(results) { _ in } == nil)
  }

  @Test func dropsTimesThatAreNotFinite() throws {
    var builder = TranscriptBuilder()
    _ = builder.add(
      Segment(
        start: .nan, end: 1,
        words: [Word(text: "Hi.", confidence: .nan, start: .infinity, end: .nan)],
        alternatives: []))
    #expect(
      builder.segments == [Segment(start: nil, end: 1, words: [Word(text: "Hi.")])])
    // So the transcript always encodes.
    let transcript = try #require(
      builder.transcript(engine: "e", locale: "l", microphones: [], voiceProcessing: true))
    _ = try transcript.jsonLine()
  }
}
