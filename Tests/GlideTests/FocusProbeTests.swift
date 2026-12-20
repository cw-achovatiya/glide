import Foundation
import Testing
@testable import Glide

struct FocusProbeTests {
    @Test(arguments: ["return", "space", "cmd+return", "cmd+v", "ctrl+y", "ctrl+shift+v", "not-a-key"])
    func keysThatActOnTheFocusedControlStillProbe(combo: String) {
        #expect(FocusProbe.needsFocus(.key(combo, times: 1)))
    }

    @Test(arguments: ["tab", "escape", "up", "down", "left", "pagedown", "cmd+c", "cmd+a", "cmd+t", "cmd+tab", "ctrl+tab", "delete", "cmd+shift+d"])
    func keysThatReadTheAppAloneSkipTheProbe(combo: String) {
        #expect(!FocusProbe.needsFocus(.key(combo, times: 1)))
    }

    @Test func textAndKeypadEnterAlwaysProbe() {
        #expect(FocusProbe.needsFocus(.type("hello")))
        #expect(FocusProbe.needsFocus(.key("enter", times: 1)))
    }

    @Test func aTypeStepIntoASecureFieldIsStillDenied() async {
        let secure = ActionTarget(app: "com.apple.Safari", role: "AXTextField", subrole: "AXSecureTextField")
        let gate = SafetyGate(probe: { _ in secure }, askBeforeSending: { false }, ultraFree: { false })
        gate.begin(request: "log me in")
        await #expect(throws: GlideError.self) { try await gate.check(.type("hunter2"), ask: { _ in true }) }
    }
}

struct SpeechTimingTests {
    private let delivered = SpeechTiming.Delivered(waited: 1.1, transcribed: .milliseconds(420))

    @Test func handsFreeLineHasOnlyTimes() {
        let line = SpeechTiming.handsFree(delivered, decided: .milliseconds(1380), verdict: "ACT", early: false, started: .milliseconds(12))
        #expect(line == "timing: hands-free waited 1.1s (pause rule), re-transcribed 420 ms, decided 1380 ms (ACT), started task 12 ms after")
    }

    @Test func aVerdictThatStartsNothingHasNoStartedPart() {
        let line = SpeechTiming.handsFree(delivered, decided: .milliseconds(5), verdict: "IGNORE", early: true, started: nil)
        #expect(line == "timing: hands-free waited 1.1s (pause rule), re-transcribed 420 ms, decided 5 ms (IGNORE, from the early check)")
    }

    @Test func keyLine() {
        #expect(SpeechTiming.key(transcribed: .milliseconds(310), submitted: .milliseconds(8)) == "timing: key transcribed 310 ms, submitted 8 ms after")
    }
}
