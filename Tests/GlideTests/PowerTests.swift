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

    @Test func theMacIsKeptAwakeOnceAndReleasedOnce() {
        var taken = 0, given: [UInt32] = []
        let awake = KeepAwake(take: { taken += 1; return 7 }, give: { given.append($0) })
        awake.set(false)
        awake.set(true)
        awake.set(true)
        #expect(taken == 1 && awake.isHeld)
        awake.set(false)
        awake.set(false)
        #expect(given == [7] && !awake.isHeld)
    }

    @Test func aTaskWaitingOnTheUserLetsTheScreenLock() {
        #expect(KeepAwake.wanted(working: true, asking: false, paused: false))
        #expect(!KeepAwake.wanted(working: true, asking: true, paused: false))
        #expect(!KeepAwake.wanted(working: true, asking: false, paused: true))
        #expect(!KeepAwake.wanted(working: false, asking: false, paused: false))
    }

    @Test func aFailedHoldIsNotReleased() {
        var given = 0
        let awake = KeepAwake(take: { nil }, give: { _ in given += 1 })
        awake.set(true)
        awake.set(false)
        #expect(given == 0)
    }

    @Test func oneKeyEndsAPauseKeepingTheSwitchesAsTheyWere() {
        let p = Power(assistant: true, dictation: false, pausedUntil: now.addingTimeInterval(60))
        #expect(p.toggledAll(at: now) == Power(assistant: true, dictation: false))
    }
}
