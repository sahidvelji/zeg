import Foundation
import Testing
import ZegCore

/// A made-up transcript with one unsure segment, shaped like `zeg listen --json` output.
let testTranscript = Transcript(
  engine: "speechtranscriber",
  locale: "en-CA",
  microphones: ["Made-up Microphone"],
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
      text: "Hi.",
      segments: [Segment(start: 0, end: 1, words: [Word(text: "Hi.")])]
    )
    #expect(
      try transcript.jsonLine()
        == """
        {"engine":"speechtranscriber","locale":"en-US","microphones":[],\
        "segments":[{"end":1,"start":0,"words":[{"text":"Hi."}]}],"text":"Hi."}
        """
    )
  }

  @Test func rejectsTextThatIsNotATranscript() {
    #expect(throws: (any Error).self) { try Transcript.parse("Deploy the service.") }
    #expect(throws: (any Error).self) { try Transcript.parse(#"{"text":"no engine"}"#) }
  }
}

@Suite struct TranscriptBuilderTests {
  private typealias Run = TranscriptBuilder.Run

  @Test func joinsSegmentsAndTrimsOnlyTheFirstLeadingSpace() throws {
    var builder = TranscriptBuilder()
    #expect(
      builder.add(
        runs: [Run(text: " Deploy", confidence: 0.9861, start: 0, end: 0.4804)],
        start: 0, end: 0.4804, alternatives: [" Deploy"]) == "Deploy")
    #expect(
      builder.add(
        runs: [Run(text: " Fargate.", confidence: 0.532, start: 0.66, end: 1.14)],
        start: 0.66, end: 1.14, alternatives: [" Fargate.", " far gate."]) == " Fargate.")
    #expect(builder.text == "Deploy Fargate.")
    let transcript = try #require(
      builder.transcript(engine: "speechtranscriber", locale: "en-CA", microphones: ["Mic"]))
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
    #expect(builder.add(runs: [], start: 0, end: 1, alternatives: []) == "")
    #expect(
      builder.add(
        runs: [Run(text: "  ", confidence: nil, start: nil, end: nil)], start: 1, end: 2,
        alternatives: []) == "")
    #expect(builder.segments.isEmpty)
    #expect(builder.transcript(engine: "e", locale: "en-CA", microphones: []) == nil)
  }

  @Test func dropsTimesThatAreNotFinite() throws {
    var builder = TranscriptBuilder()
    _ = builder.add(
      runs: [Run(text: "Hi.", confidence: .nan, start: .infinity, end: .nan)],
      start: .nan, end: 1, alternatives: [])
    #expect(
      builder.segments == [Segment(start: nil, end: 1, words: [Word(text: "Hi.")])])
    // So the transcript always encodes.
    let transcript = try #require(builder.transcript(engine: "e", locale: "l", microphones: []))
    _ = try transcript.jsonLine()
  }
}
