import Foundation
import Testing
@testable import Glide

struct MotionTests {
    @Test func pressedControlShrinksAndReduceMotionOnlyDims() {
        #expect(Press.look(pressed: false, reduceMotion: false) == (1, 1))
        #expect(Press.look(pressed: true, reduceMotion: false) == (0.96, 0.9))
        #expect(Press.look(pressed: true, reduceMotion: true) == (1, 0.8))
        #expect(Press.animation(pressed: true, reduceMotion: false) == .easeOut(duration: 0.09))
        #expect(Press.animation(pressed: false, reduceMotion: false) == .spring(response: 0.30, dampingFraction: 0.65))
        #expect(Press.animation(pressed: false, reduceMotion: true) == .easeOut(duration: 0.09))
    }

    @Test func reduceMotionDropsMovementAndKeepsAShortFade() {
        #expect(Motion.scroll(reduceMotion: true) == nil)
        #expect(Motion.disclosure(reduceMotion: true) == nil)
        #expect(Motion.guideDots(reduceMotion: true) == nil)
        #expect(Motion.knob(reduceMotion: true) == .easeOut(duration: 0.10))
        #expect(Motion.guideStep(reduceMotion: true) == .easeOut(duration: 0.12))
        #expect(Motion.scroll(reduceMotion: false) != nil)
    }

    @Test func theCounterReadsInSecondsMinutesAndHours() {
        #expect(Elapsed.label(0) == "0 s")
        #expect(Elapsed.label(12.9) == "12 s")
        #expect(Elapsed.label(65) == "1 min 05 s")
        #expect(Elapsed.label(3725) == "1 h 02 min")
        #expect(Elapsed.label(-3) == "0 s")
        #expect(Elapsed.label(.nan) == "0 s")
    }

    @Test func theSheenMovesForEightyPercentOfTheCycleThenRests() throws {
        #expect(Sheen.position(at: 0) == 0)
        let middle = try #require(Sheen.position(at: 0.64))
        #expect(abs(middle - 0.5) < 0.001)
        #expect(Sheen.position(at: 1.3) == nil)
        #expect(Sheen.position(at: 1.6 + 0.3) != nil)
        #expect(Sheen.position(at: .infinity) == nil)
    }

    @Test func theChatFollowsOnlyNearTheBottomAndAtMostFiveTimesASecond() {
        #expect(ChatFollow.atBottom(distance: 0))
        #expect(ChatFollow.atBottom(distance: -30))
        #expect(!ChatFollow.atBottom(distance: 400))
        let now = Date()
        #expect(ChatFollow.mayFollow(now: now, last: nil))
        #expect(!ChatFollow.mayFollow(now: now, last: now.addingTimeInterval(-0.1)))
        #expect(ChatFollow.mayFollow(now: now, last: now.addingTimeInterval(-0.25)))
    }
}
