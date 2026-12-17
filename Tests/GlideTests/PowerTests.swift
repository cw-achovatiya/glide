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

    @Test func oneKeyTurnsEverythingOffThenOn() {
        let off = Power(assistant: true, dictation: false).toggledAll(at: now)
        #expect(off == Power(assistant: false, dictation: false))
        #expect(off.toggledAll(at: now) == Power(assistant: true, dictation: true))
    }

    @Test func oneKeyEndsAPauseKeepingTheSwitchesAsTheyWere() {
        let p = Power(assistant: true, dictation: false, pausedUntil: now.addingTimeInterval(60))
        #expect(p.toggledAll(at: now) == Power(assistant: true, dictation: false))
    }
}
