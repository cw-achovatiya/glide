import Testing
@testable import Glide

@MainActor
struct VoiceExplainTests {
    let speech = [Float](repeating: 0.2, count: 32_000)

    @Test func namesTheActualProblem() {
        let silent = [Float](repeating: 0, count: 32_000)
        #expect(Voice.explain(samples: silent, failure: nil, dictationOn: true).hasPrefix("Your microphone is silent"))
        #expect(Voice.explain(samples: speech, failure: nil, dictationOn: false).hasPrefix("Dictation is off"))
        #expect(Voice.explain(samples: speech, failure: "Siri is disabled", dictationOn: true).contains("Siri is disabled"))
        #expect(Voice.explain(samples: speech, failure: "No speech detected", dictationOn: true) == "I didn't catch that")
    }
}
