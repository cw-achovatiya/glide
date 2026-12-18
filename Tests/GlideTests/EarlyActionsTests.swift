import Foundation
import Testing
@testable import Glide

struct EarlyActionsTests {
    private static let apps = ["Google Chrome", "Orbit", "Orbit Settings"]
    private let t0 = Date(timeIntervalSince1970: 0)

    private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

    /// Runs every queued step as if it worked, returning their texts.
    private func ran(_ early: inout EarlyActions, _ indices: [Int]) -> [String] {
        indices.forEach { early.mark($0, ok: true) }
        return indices.map { early.steps[$0].text }
    }

    @Test func runsWhileSpeakingAndLeavesTheSearchForTheEnd() {
        var early = EarlyActions()
        #expect(ran(&early, early.hear("minimise this", at: at(0), apps: Self.apps)).isEmpty)
        #expect(ran(&early, early.hear("minimise this and open chrome", at: at(0.3), apps: Self.apps)) == ["minimise this"])
        #expect(ran(&early, early.hear("minimise this and open chrome", at: at(0.8), apps: Self.apps)) == ["open chrome"])
        let final = "minimise this and open Chrome and search YouTube for lo-fi"
        #expect(early.hear(final, at: at(1.5), apps: Self.apps).isEmpty)
        #expect(early.finish(final, apps: Self.apps).isEmpty)
        #expect(early.request(final: final, local: { Instant.match($0) != nil }, apps: Self.apps) == "search YouTube for lo-fi")
    }

    @Test func anUnfinishedClauseWaitsUntilItSettles() {
        var early = EarlyActions()
        #expect(early.hear("open orbit", at: at(0), apps: Self.apps).isEmpty)
        #expect(early.hear("open orbit", at: at(0.39), apps: Self.apps).isEmpty)
        #expect(early.hear("open orbit settings", at: at(0.5), apps: Self.apps).isEmpty)
        #expect(ran(&early, early.hear("open orbit settings", at: at(0.95), apps: Self.apps)) == ["open orbit settings"])
        #expect(early.steps.first?.command == .open("Orbit Settings"))
    }

    @Test func aRevisionOfAClauseThatRanDoesNotRunItAgain() {
        var early = EarlyActions()
        _ = ran(&early, early.hear("scroll down, open chrome", at: at(0), apps: Self.apps))
        #expect(early.hear("scroll down, open chrome", at: at(1), apps: Self.apps) == [1])
        early.mark(1, ok: true)
        #expect(early.hear("scroll down, open google chrome", at: at(2), apps: Self.apps).isEmpty)
        #expect(early.hear("scroll down, open google chrome", at: at(3), apps: Self.apps).isEmpty)
        #expect(early.request(final: "scroll down, open google chrome", local: { _ in false }, apps: Self.apps) == nil)
    }

    @Test(arguments: [
        "open chrome, no wait", "open chrome and don't scroll", "open chrome, not that", "chrome mat kholo, open chrome",
        "open chrome nahi",
    ])
    func aLaterNegationStopsEverything(text: String) {
        var early = EarlyActions()
        #expect(early.hear(text, at: at(0), apps: Self.apps).isEmpty)
        #expect(early.finish(text, apps: Self.apps).isEmpty)
        #expect(early.stopped)
    }

    @Test func stopsAtTheFirstClauseThatNeedsTheModel() {
        var early = EarlyActions()
        let text = "open chrome and write an email to Sam and scroll down"
        #expect(ran(&early, early.finish(text, apps: Self.apps)) == ["open chrome"])
        #expect(early.request(final: text, local: { _ in false }, apps: Self.apps)
            == "write an email to Sam and scroll down\n(Already done while I was speaking, do not redo: \"open chrome\".)")
    }

    @Test func aFailedStepIsLeftForTheModelAndNothingAfterItRuns() {
        var early = EarlyActions()
        #expect(early.hear("minimise this and scroll down and", at: at(0), apps: Self.apps) == [0, 1])
        early.mark(0, ok: false)
        early.mark(1, ok: false)
        #expect(early.hear("minimise this and scroll down and page down and", at: at(1), apps: Self.apps).isEmpty)
        #expect(!early.ranAny)
    }

    @Test func aStepQueuedBehindOneThatFailedDoesNotRun() {
        var early = EarlyActions()
        #expect(early.hear("open orbit and scroll down and", at: at(0), apps: Self.apps) == [0, 1])
        early.mark(0, ok: false)
        #expect(!early.mayRun(1))
    }

    @Test func aRanStepWhoseWordsChangedSendsTheRestToTheModel() {
        var early = EarlyActions()
        _ = ran(&early, early.hear("scroll down and page down and", at: at(0), apps: Self.apps))
        let rest = early.request(final: "scroll up and page down", local: { _ in true }, apps: Self.apps)
        #expect(rest?.contains("do not redo") == true)
    }

    @Test func escapeStopsEverythingStillToCome() {
        var early = EarlyActions()
        #expect(early.hear("scroll down and", at: at(0), apps: Self.apps) == [0])
        early.cancel()
        #expect(early.hear("scroll down and page down and", at: at(1), apps: Self.apps).isEmpty)
        #expect(early.finish("scroll down and page down", apps: Self.apps).isEmpty)
        #expect(early.cancelled)
    }

    @Test(arguments: [
        InstantCommand.web("https://www.google.com/search?q=x"), .key("cmd+r"), .key("cmd+["), .key("return"),
        .window(.fullscreen), .open("https://example.com"),
    ])
    func neverEarly(command: InstantCommand) {
        #expect(!EarlyActions.safe(command))
    }

    @Test func aDomainIsOneWord() {
        #expect(EarlyActions.clauses(in: "open youtube.com. then scroll down").map(\.text) == ["open youtube.com", "scroll down"])
    }
}
