import CoreGraphics
import Foundation
import Testing
@testable import Glide

private final class FakeEnv: AutoScrollEnvironment, @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_000_000)
    private var frontWindow: FrontWindow? = FrontWindow(pid: 10, number: 1)
    private var scrollDy: [Double] = []
    private var end: StopReason?
    var screenMoves = true
    /// Runs after every scroll, with how many there have been.
    var afterScroll: ((FakeEnv, Int) -> Void)?

    var scrolls: [Double] { lock.withLock { scrollDy } }
    var finishedWith: StopReason? { lock.withLock { end } }
    var elapsed: TimeInterval { lock.withLock { time.timeIntervalSince1970 - 1_000_000 } }
    func setFront(_ w: FrontWindow?) { lock.withLock { frontWindow = w } }

    func now() -> Date { lock.withLock { time } }
    func sleep(_ seconds: Double) async throws {
        try Task.checkCancellation()
        lock.withLock { time.addTimeInterval(seconds) }
        await Task.yield()
    }
    func front() async -> FrontWindow? { lock.withLock { frontWindow } }
    func scroll(dy: Double) async throws {
        let count = lock.withLock { () -> Int in
            scrollDy.append(dy)
            return scrollDy.count
        }
        afterScroll?(self, count)
    }
    func screenMoved() async throws -> Bool { screenMoves }
    func finished(_ reason: StopReason) async { lock.withLock { end = reason } }
}

private let window = FrontWindow(pid: 10, number: 1)

/// Never stops by itself and barely sleeps, so a touch from another thread lands while the loop is moving.
private final class SpinningEnv: AutoScrollEnvironment, @unchecked Sendable {
    func now() -> Date { Date(timeIntervalSince1970: 1_000_000) }
    func sleep(_ seconds: Double) async throws {
        try Task.checkCancellation()
        await Task.yield()
    }
    func front() async -> FrontWindow? { window }
    func scroll(dy: Double) async throws {}
    func screenMoved() async throws -> Bool { true }
    func finished(_ reason: StopReason) async {}
}

/// Sleeps until cancelled.
private final class BlockingEnv: AutoScrollEnvironment, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Void, Never>?
    private var cancelled = false
    private let entered = DispatchSemaphore(value: 0)
    func waitUntilSleeping() async -> Bool { await TestSetup.signalled(entered, within: 10) }

    func now() -> Date { Date(timeIntervalSince1970: 1_000_000) }
    func sleep(_ seconds: Double) async throws {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let resumeNow = lock.withLock { () -> Bool in
                    if cancelled { return true }
                    waiting = c
                    return false
                }
                if resumeNow { c.resume() } else { entered.signal() }
            }
        } onCancel: {
            let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                cancelled = true
                defer { waiting = nil }
                return waiting
            }
            c?.resume()
        }
        try Task.checkCancellation()
    }
    func front() async -> FrontWindow? { window }
    func scroll(dy: Double) async throws {}
    func screenMoved() async throws -> Bool { true }
    func finished(_ reason: StopReason) async {}
}

struct AutoScrollPlanTests {
    @Test func speedStaysBetweenTheSlowestAndFastest() {
        var plan = AutoScrollPlan(up: false, startedAt: Date(), front: window)
        let start = plan.step
        for _ in 0..<20 { plan.faster() }
        #expect(plan.step == AutoScrollPlan.speeds.last! * AutoScrollPlan.tick)
        for _ in 0..<20 { plan.slower() }
        #expect(plan.step == AutoScrollPlan.speeds.first! * AutoScrollPlan.tick)
        plan.faster()
        #expect(plan.step > AutoScrollPlan.speeds.first! * AutoScrollPlan.tick)
        #expect(start == AutoScrollPlan.speeds[AutoScrollPlan.startLevel] * AutoScrollPlan.tick)
    }

    @Test func upScrollsNegative() {
        #expect(AutoScrollPlan(up: true, startedAt: Date(), front: window).step < 0)
        #expect(AutoScrollPlan(up: false, startedAt: Date(), front: window).step > 0)
    }

    @Test func tenMinutesIsTheLimit() {
        let start = Date(timeIntervalSince1970: 5000)
        let plan = AutoScrollPlan(up: false, startedAt: start, front: window)
        #expect(plan.stopReason(now: start.addingTimeInterval(599.9), front: window) == nil)
        #expect(plan.stopReason(now: start.addingTimeInterval(600), front: window) == .timeLimit)
    }

    @Test func aClockThatMovedBackwardsStops() {
        let start = Date(timeIntervalSince1970: 5000)
        let plan = AutoScrollPlan(up: false, startedAt: start, front: window)
        #expect(plan.stopReason(now: start.addingTimeInterval(-1), front: window) == .timeLimit)
    }

    @Test func anotherWindowOrNoWindowStops() {
        let start = Date()
        let plan = AutoScrollPlan(up: false, startedAt: start, front: window)
        #expect(plan.stopReason(now: start, front: window) == nil)
        #expect(plan.stopReason(now: start, front: FrontWindow(pid: 11, number: 1)) == .windowChanged)
        #expect(plan.stopReason(now: start, front: FrontWindow(pid: 10, number: 2)) == .windowChanged)
        #expect(plan.stopReason(now: start, front: nil) == .windowChanged)
    }

    @Test func fourStillTicksInARowAreTheEndOfThePage() {
        var plan = AutoScrollPlan(up: false, startedAt: Date(), front: window)
        for _ in 0..<3 { plan.observe(moved: false) }
        #expect(plan.stopReason(now: Date(), front: window) == nil)
        plan.observe(moved: true)
        for _ in 0..<3 { plan.observe(moved: false) }
        #expect(plan.stopReason(now: Date(), front: window) == nil)
        plan.observe(moved: false)
        #expect(plan.stopReason(now: Date(), front: window) == .endOfPage)
    }
}

struct AutoScrollerTests {
    @Test func theEndOfThePageEndsIt() async {
        let env = FakeEnv()
        env.screenMoves = false
        let scroller = AutoScroller()
        let reason = await scroller.start(up: false, env: env)?.value
        #expect(reason == .endOfPage)
        #expect(env.scrolls.count == AutoScrollPlan.stillTicksToStop)
        #expect(env.finishedWith == .endOfPage)
        #expect(!scroller.running)
    }

    @Test func changingTheFrontWindowEndsIt() async {
        let env = FakeEnv()
        env.afterScroll = { env, count in if count == 3 { env.setFront(FrontWindow(pid: 99, number: 5)) } }
        let scroller = AutoScroller()
        #expect(await scroller.start(up: false, env: env)?.value == .windowChanged)
        #expect(env.scrolls.count == 3)
    }

    @Test func tenMinutesEndsIt() async {
        let env = FakeEnv()
        let scroller = AutoScroller()
        #expect(await scroller.start(up: false, env: env)?.value == .timeLimit)
        #expect(env.elapsed >= AutoScrollPlan.maxDuration)
        #expect(env.elapsed < AutoScrollPlan.maxDuration + 1)
    }

    @Test func aKeyClickOrScrollByThePersonEndsIt() async {
        let env = FakeEnv()
        let scroller = AutoScroller()
        env.afterScroll = { _, count in if count == 2 { scroller.userTouched() } }
        #expect(await scroller.start(up: false, env: env)?.value == .userTouched)
        #expect(env.scrolls.count == 2)
        #expect(env.finishedWith == .userTouched)
        #expect(!scroller.running)
    }

    @Test func stopEndsIt() async {
        let env = FakeEnv()
        let scroller = AutoScroller()
        env.afterScroll = { _, count in if count == 2 { scroller.stop() } }
        #expect(await scroller.start(up: false, env: env)?.value == .stopped)
        #expect(env.scrolls.count == 2)
        #expect(!scroller.running)
    }

    @Test func startingAgainCancelsTheFirstSoOnlyOneRuns() async {
        let first = FakeEnv(), second = FakeEnv()
        second.screenMoves = false
        let scroller = AutoScroller()
        let a = await scroller.start(up: false, env: first)
        let b = await scroller.start(up: true, env: second)
        #expect(await a?.value == .stopped)
        #expect(first.scrolls.isEmpty)
        #expect(await b?.value == .endOfPage)
        #expect(second.scrolls.allSatisfy { $0 < 0 })
        #expect(!scroller.running)
    }

    @Test func fasterChangesTheNextStepAndNeedsARunningScroll() async {
        let scroller = AutoScroller()
        #expect(!scroller.adjust { $0.faster() })
        let env = FakeEnv()
        env.afterScroll = { _, count in if count == 1 { _ = scroller.adjust { $0.faster() } } }
        env.screenMoves = false
        await scroller.start(up: false, env: env)?.value
        #expect(env.scrolls[1] > env.scrolls[0])
    }

    @Test func aTouchFromAnotherThreadIsAlwaysReportedAsATouch() async {
        var reasons: [StopReason: Int] = [:]
        // The gap this guards is a few instructions wide, so it takes many runs to hit.
        for _ in 0..<3000 {
            let scroller = AutoScroller()
            let task = await scroller.start(up: false, env: SpinningEnv())
            await Task.detached { scroller.userTouched() }.value
            reasons[await task?.value ?? .failed, default: 0] += 1
        }
        #expect(reasons == [.userTouched: 3000])
    }

    @Test func aNewRequestStopsTheSlowScrollUnlessItIsOneOfItsCommands() async {
        let env = BlockingEnv()
        let scroller = AutoScroller()
        let gate = SafetyGate(askBeforeSending: { false }, ultraFree: { false })
        let task = await scroller.start(up: false, env: env)
        #expect(await env.waitUntilSleeping())
        RequestStart.begin("faster", working: false, action: .autoScroll(.faster), gate: gate, scroller: scroller)
        RequestStart.begin("stop", working: false, action: .autoScroll(.stop), gate: gate, scroller: scroller)
        #expect(scroller.running)
        RequestStart.begin("open notes", working: false, action: .open(target: "Notes"), gate: gate, scroller: scroller)
        let stopped = !scroller.running
        scroller.stop()
        #expect(stopped)
        #expect(await task?.value == .stopped)
    }

    @Test func theFrontWindowCountsOnlyWithThePointerOverIt() {
        let front = PlacedWindow(pid: 10, number: 1, app: "Safari", frame: CGRect(x: 0, y: 0, width: 500, height: 400))
        let behind = PlacedWindow(pid: 11, number: 2, app: "Notes", frame: CGRect(x: 400, y: 0, width: 500, height: 400))
        let all = [front, behind]
        #expect(LiveAutoScroll.front(of: all, everything: all, pointer: CGPoint(x: 100, y: 100)) == FrontWindow(pid: 10, number: 1))
        #expect(LiveAutoScroll.front(of: all, everything: all, pointer: CGPoint(x: 700, y: 100)) == nil)
        #expect(LiveAutoScroll.front(of: all, everything: all, pointer: nil) == nil)
        #expect(LiveAutoScroll.front(of: [], everything: [], pointer: CGPoint(x: 100, y: 100)) == nil)
    }

    @Test func aWindowOverTheFrontOneAtThePointerStopsTheScroll() {
        let front = PlacedWindow(pid: 10, number: 1, app: "Safari", frame: CGRect(x: 0, y: 0, width: 500, height: 400))
        let card = PlacedWindow(pid: getpid(), number: 9, app: "Glide", frame: CGRect(x: 50, y: 50, width: 200, height: 100))
        #expect(LiveAutoScroll.front(of: [front], everything: [card, front], pointer: CGPoint(x: 100, y: 100)) == nil)
        #expect(LiveAutoScroll.front(of: [front], everything: [card, front], pointer: CGPoint(x: 400, y: 300)) == FrontWindow(pid: 10, number: 1))
    }

    @Test func clickThroughRingsAndTinyBadgesDoNotStopTheScroll() {
        let front = PlacedWindow(pid: 10, number: 1, app: "Safari", frame: CGRect(x: 0, y: 0, width: 500, height: 400))
        let ring = PlacedWindow(pid: getpid(), number: 7, app: "Glide", frame: CGRect(x: 50, y: 50, width: 200, height: 100))
        let badge = PlacedWindow(pid: 12, number: 8, app: "Badge", frame: CGRect(x: 90, y: 90, width: 30, height: 30))
        let card = PlacedWindow(pid: getpid(), number: 9, app: "Glide", frame: CGRect(x: 50, y: 50, width: 200, height: 100))
        let p = CGPoint(x: 100, y: 100)
        #expect(LiveAutoScroll.front(of: [front], everything: [badge, ring, front], pointer: p, clickThrough: [7]) == FrontWindow(pid: 10, number: 1))
        #expect(LiveAutoScroll.front(of: [front], everything: [ring, card, front], pointer: p, clickThrough: [7]) == nil)
    }

    @Test func nothingScrollsWithoutAWindowInFront() async {
        let env = FakeEnv()
        env.setFront(nil)
        let scroller = AutoScroller()
        #expect(await scroller.start(up: false, env: env) == nil)
        #expect(!scroller.running)
    }
}

struct SlowScrollParserTests {
    private func parse(_ text: String, running: Bool = false) -> NativeAction? {
        NativeParser.parse(text, apps: [], scroll: ScrollMemory(), autoScrolling: running)
    }

    @Test(arguments: [
        ("scroll slowly", false), ("scroll down slowly", false), ("Scroll slowly.", false), ("please scroll slowly", false),
        ("keep scrolling", false), ("start scrolling", false), ("start scrolling down", false), ("scroll up slowly", true),
        ("keep scrolling up", true), ("hey glide, can you scroll slowly", false),
    ] as [(String, Bool)])
    func startPhrases(text: String, up: Bool) {
        #expect(parse(text) == .autoScroll(.start(up: up)))
    }

    @Test(arguments: [
        "scroll slowly and click login", "scroll slowly then stop", "keep scrolling and read it", "scroll very slowly",
        "keep scrolling the page", "scroll slowly to the bottom", "start scrolling when I say go",
    ])
    func startDoesNotCaptureLongerRequests(text: String) {
        #expect(parse(text) == nil)
    }

    @Test func plainScrollingStaysTheOldCommand() {
        #expect(parse("scroll down") == .scroll(dy: 400))
    }

    @Test(arguments: [
        ("faster", AutoScrollCommand.faster), ("scroll faster", .faster), ("a bit slower", .slower), ("slow down", .slower),
        ("stop", .stop), ("stop scrolling", .stop), ("that's enough", .stop), ("enough", .stop),
    ] as [(String, AutoScrollCommand)])
    func whileScrolling(text: String, command: AutoScrollCommand) {
        #expect(parse(text, running: true) == .autoScroll(command))
        #expect(parse(text, running: false) == nil)
    }

    @Test func stopWithOtherWordsIsNotAStopCommand() {
        #expect(parse("stop and open notes", running: true) == nil)
    }
}
