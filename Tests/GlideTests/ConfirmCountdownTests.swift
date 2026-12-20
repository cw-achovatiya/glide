import Foundation
import Testing
@testable import Glide

struct ConfirmCountdownTests {
    let start = Date(timeIntervalSinceReferenceDate: 1000)
    let away = CGPoint(x: 900, y: 900)

    /// Ticks once a second for `seconds`, with the pointer where `inside` says. True if time ran out.
    private func run(_ c: inout ConfirmCountdown, from t0: Date, seconds: Int, inside: Bool = false, pointer: (Int) -> CGPoint) -> Bool {
        for s in 1...seconds where c.tick(now: t0.addingTimeInterval(Double(s)), pointerInside: inside, pointer: pointer(s)) { return true }
        return false
    }

    @Test func timesOutAfterSixtySecondsWithNobodyThere() {
        var c = ConfirmCountdown(now: start)
        let early = run(&c, from: start, seconds: 59) { _ in away }
        let left = c.secondsLeft
        let late = c.tick(now: start.addingTimeInterval(60), pointerInside: false, pointer: away)
        #expect(!early)
        #expect(left == 1)
        #expect(late)
    }

    @Test func aPointerMovingOverTheCardGivesTheFullTimeBack() {
        var c = ConfirmCountdown(now: start)
        _ = run(&c, from: start, seconds: 40) { _ in away }
        let before = c.secondsLeft
        let expired = c.tick(now: start.addingTimeInterval(41), pointerInside: true, pointer: CGPoint(x: 5, y: 5))
        #expect(before == 20)
        #expect(!expired)
        #expect(c.fraction == 1)
    }

    @Test func aPointerParkedOnTheCardDoesNotHoldItOpenForever() {
        var c = ConfirmCountdown(now: start)
        let parked = CGPoint(x: 5, y: 5)
        let expired = run(&c, from: start, seconds: 70, inside: true) { _ in parked }
        #expect(expired)
    }

    @Test func aSleepingMacDoesNotWakeToAnExpiredCard() {
        var c = ConfirmCountdown(now: start)
        let expired = c.tick(now: start.addingTimeInterval(3600), pointerInside: false, pointer: away)
        #expect(!expired)
        #expect(c.secondsLeft >= 59)
    }
}

struct TimedOutQuestionTests {
    private func gate() -> SafetyGate {
        let g = SafetyGate(probe: { _ in ActionTarget(app: "com.apple.Terminal", role: "AXTextArea") }, askBeforeSending: { false })
        g.begin(request: "run a command")
        return g
    }

    @Test func aTimeoutIsADeclineAndIsNeverRemembered() async throws {
        let g = gate()
        var asked = 0
        await #expect(throws: GlideError.self) { try await g.check(.type("ls"), ask: { _ in asked += 1; return false }) }
        await #expect(throws: GlideError.self) { try await g.check(.type("ls"), ask: { _ in asked += 1; return false }) }
        #expect(asked == 2)
    }

    @Test func questionsStartWithTheVerb() {
        #expect(Risk.send.asked == "Send this")
        #expect(Risk.pay.asked == "Pay or place this order")
        if case let .confirm(question) = TypedRules.verdict("ls", on: ActionTarget(app: "com.apple.Terminal", role: "AXTextArea")) {
            #expect(question.hasPrefix("Type this"))
            #expect(!question.contains("OK?") && !question.contains("Glide is about"))
        } else {
            Issue.record("expected a question")
        }
    }
}

struct StateAnnouncerTests {
    @Test func saysEachStateOnceNotEveryStep() {
        var a = StateAnnouncer()
        let said = [a.next("Glide is working"), a.next("Glide is working"), a.next("Glide needs your answer"), a.next("Glide is working")]
        a.reset()
        let again = a.next("Glide is working")
        #expect(said == ["Glide is working", nil, "Glide needs your answer", "Glide is working"])
        #expect(again == "Glide is working")
    }

    @Test func onlyListeningWorkingAndPausedSpeakOnEntry() {
        #expect(PillMode.working.spoken != nil && PillMode.listening.spoken != nil && PillMode.paused.spoken != nil)
        #expect(PillMode.flash.spoken == nil && PillMode.dictating.spoken == nil && PillMode.resting.spoken == nil)
    }
}

struct PillAndMenuTextTests {
    @Test func theBarKeepsTheLastStepAfterAQuestion() {
        #expect(PillModel.workingText(after: "Typing the search") == "Typing the search")
        #expect(PillModel.workingText(after: "") == "Working")
    }

    @Test func ultraFreeShowsUnderGlideOnlyWhenOn() {
        #expect(MenuPanel.onNote(ultraFree: true) == MenuPanel.ultraNote)
        #expect(MenuPanel.onNote(ultraFree: false) == nil)
    }

    @Test func theUpdateRowShowsOnlyWhenAVersionWaitsOrAccessIsNeeded() {
        #expect(MenuPanel.updateRow(.ready("1.2.3"))?.title.contains("1.2.3") == true)
        #expect(MenuPanel.updateRow(.needsAccess) != nil && MenuPanel.updateRow(.denied) != nil)
        for quiet in [Updater.State.waiting, .checking, .upToDate, .failed] { #expect(MenuPanel.updateRow(quiet) == nil) }
    }

    @Test func safetySwitchesKeepTheirSavedKeys() {
        #expect(Prefs.ultraFreeKey == "ultraFree")
        #expect(Prefs.askBeforeSendingKey == "askBeforeSending")
    }
}
