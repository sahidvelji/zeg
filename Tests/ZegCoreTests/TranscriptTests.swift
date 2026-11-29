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
