import Foundation
import Testing
@testable import Glide

@MainActor
struct VoiceExplainTests {
    let speech = [Float](repeating: 0.2, count: 32_000)

    @Test func namesTheActualProblem() {
        let silent = [Float](repeating: 0, count: 32_000)
        #expect(Voice.explain(samples: silent, failure: nil, dictationOn: true, micAllowed: true).hasPrefix("Your microphone is silent"))
        #expect(Voice.explain(samples: silent, failure: nil, dictationOn: true, micAllowed: false).hasPrefix("Glide can't use the microphone"))
        #expect(Voice.explain(samples: speech, failure: nil, dictationOn: false, micAllowed: true).hasPrefix("Dictation is off"))
        #expect(Voice.explain(samples: speech, failure: "Siri and Dictation are disabled", dictationOn: true, micAllowed: true).hasPrefix("Dictation is off"))
        let raw = Voice.explain(samples: speech, failure: "kAFAssistantErrorDomain error 1101", dictationOn: true, micAllowed: true)
        #expect(raw.hasPrefix("Your Mac couldn't turn that into text") && !raw.contains("1101"))
        #expect(Voice.explain(samples: speech, failure: "No speech detected", dictationOn: true, micAllowed: true) == "I didn't catch that")
    }

    @Test func aMicrophoneThatWillNotStartIsExplainedWithoutACode() {
        #expect(AudioRoute.startFailure(NSError(domain: "com.apple.coreaudio.avfaudio", code: -10868)).message.hasPrefix("The microphone could not start."))
        #expect(AudioRoute.startFailure(GlideError(AudioRoute.noMicrophone)).message == AudioRoute.noMicrophone)
    }

    @Test func onlyANewHindiSpeakerStartsWithHindiScript() {
        #expect(!VoicePrefs.hindiInRomanByDefault(newInstall: true, language: "hi-IN"))
        #expect(VoicePrefs.hindiInRomanByDefault(newInstall: true, language: "en-IN"))
        #expect(VoicePrefs.hindiInRomanByDefault(newInstall: false, language: "hi-IN"))
    }
}
