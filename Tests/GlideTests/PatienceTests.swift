import Foundation
import Testing
@testable import Glide

struct PatienceTests {
    private final class Clock {
        var time = Date(timeIntervalSince1970: 0)
        func advance(_ seconds: TimeInterval) { time += seconds }
    }

    private let clock = Clock()

    private func patience() -> Patience {
        let p = Patience(nudgeAfter: 90, giveUpAfter: 180, taskLimit: 3600) { [clock] in clock.time }
        p.start()
        return p
    }

    @Test func nudgesOnceAfterTheSoftLimit() {
        let p = patience()
        clock.advance(89)
        #expect(p.takeNudge() == nil)
        clock.advance(2)
        #expect(p.takeNudge()?.contains("carry on") == true)
        #expect(p.takeNudge() == nil)
    }

    @Test func limitsApplyToEachStepNotTheWholeTask() {
        let p = patience()
        for _ in 0..<10 {
            clock.advance(170)
            #expect(!p.shouldGiveUp)
            p.stepped()
        }
        clock.advance(100)
        #expect(p.takeNudge() != nil)
        p.stepped()
        clock.advance(100)
        #expect(p.takeNudge() != nil)
    }

    @Test func aWholeTaskStillHasACeilingWithAWarningFirst() {
        let p = patience()
        for _ in 0..<30 {
            clock.advance(100)
            p.stepped()
        }
        #expect(p.takeNudge()?.contains("stopped in 10") == true)
        #expect(!p.shouldGiveUp)
        for _ in 0..<6 {
            clock.advance(100)
            p.stepped()
        }
        #expect(p.shouldGiveUp)
    }

    @Test func theToolBudgetIsPerStepWithATaskCeiling() {
        var budget = StepBudget()
        var limits = 0
        for _ in 0..<1499 {
            if budget.sinceProgress == 100 { budget.progressed() }
            if budget.use() { limits += 1 }
        }
        #expect(limits == 0)
        let atCeiling = budget.use()
        #expect(atCeiling)

        var stalled = StepBudget()
        for _ in 1..<StepBudget.perStep where stalled.use() { limits += 1 }
        let atStepLimit = stalled.use()
        #expect(limits == 0)
        #expect(atStepLimit)
    }

    @Test func givesUpAfterTheHardLimit() {
        let p = patience()
        clock.advance(179)
        #expect(!p.shouldGiveUp)
        clock.advance(2)
        #expect(p.shouldGiveUp)
    }

    @Test func timeWaitingForTheUserDoesNotCount() {
        let p = patience()
        clock.advance(60)
        p.pause()
        clock.advance(600)
        #expect(!p.shouldGiveUp)
        p.resume()
        clock.advance(60)
        #expect(!p.shouldGiveUp)
        clock.advance(61)
        #expect(p.shouldGiveUp)
    }

    @Test func newDirectionFromTheUserStartsTheClockAgain() {
        let p = patience()
        clock.advance(170)
        p.start()
        clock.advance(100)
        #expect(!p.shouldGiveUp)
    }

    @Test func nothingHappensWithoutATask() {
        let p = patience()
        p.end()
        clock.advance(10_000)
        #expect(!p.shouldGiveUp)
        #expect(p.takeNudge() == nil)
    }
}
