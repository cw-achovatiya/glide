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
        let p = Patience(nudgeAfter: 90, giveUpAfter: 180) { [clock] in clock.time }
        p.start()
        return p
    }

    @Test func nudgesOnceAfterTheSoftLimit() {
        let p = patience()
        clock.advance(89)
        #expect(p.takeNudge() == nil)
        clock.advance(2)
        #expect(p.takeNudge() != nil)
        #expect(p.takeNudge() == nil)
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
