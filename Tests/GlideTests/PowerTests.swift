import Foundation
import Testing
@testable import Glide

struct PowerTests {
    let now = Date()

    @Test func aPauseTurnsBothOffAndRunsOut() {
        let p = Power(assistant: true, dictation: true, pausedUntil: now.addingTimeInterval(60))
        #expect(!p.assistantActive(at: now) && !p.dictationActive(at: now))
        #expect(p.assistantActive(at: now.addingTimeInterval(61)))
    }

    @Test func offThenOnBringsBackOnlyWhatWasOn() {
        let off = Power(assistant: false, dictation: true).toggledAll(at: now)
        #expect(!off.assistantActive(at: now) && !off.dictationActive(at: now))
        #expect(off.toggledAll(at: now) == Power(assistant: false, dictation: true))
    }

    @Test func withEveryModeOffTheKeyTurnsBothOn() {
        #expect(Power(assistant: false, dictation: false).toggledAll(at: now) == Power(assistant: true, dictation: true))
    }

    @Test func oneKeyEndsAPauseKeepingTheSwitchesAsTheyWere() {
        let p = Power(assistant: true, dictation: false, pausedUntil: now.addingTimeInterval(60))
        #expect(p.toggledAll(at: now) == Power(assistant: true, dictation: false))
    }
}
