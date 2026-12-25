import Foundation
import Testing
@testable import Glide

/// Checks write from other threads while the guide reads.
private final class SharedDefaults: UserDefaults {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }
}

struct GuideTests {
    @Test func theGuideNeverOpensPastWhatIsStillMissing() {
        #expect(Guide.start(saved: .voiceTyping, permissionsReady: false, connected: true) == .access)
        #expect(Guide.start(saved: .access, permissionsReady: false, connected: false) == .claude, "saved when permissions came before the AI")
        #expect(Guide.start(saved: .finish, permissionsReady: true, connected: false) == .claude)
        #expect(Guide.start(saved: .welcome, permissionsReady: false, connected: false) == .welcome)
    }

    @Test func someoneWithEverythingAllowedStartsAtTheAI() {
        #expect(Guide.start(saved: .welcome, permissionsReady: true, connected: false) == .claude)
        #expect(Guide.start(saved: .voiceTyping, permissionsReady: true, connected: true) == .voiceTyping)
    }

    @Test func somethingThatWorksComesBeforeTheAIAndThePermissions() {
        var step = GuideStep.welcome, seen = [step]
        while let next = Guide.after(step) { seen.append(next); step = next }
        #expect(seen == [.welcome, .claude, .access, .firstTask, .finish])
        #expect(seen.map(\.number) == [1, 2, 3, 4, 5])
        #expect(Guide.after(.voiceTyping) == .finish)
        #expect(GuideStep.allCases.map(\.rawValue) == [0, 1, 2, 3, 4, 5], "saved by copies in use")
    }

    @Test func theOnlyReadyProgramIsUsedWithoutAsking() async {
        let memory = ConnectionMemory(SharedDefaults())
        let guide = await model(memory) { Detection(provider: $0.provider, problem: $0 == .codex ? nil : .missing) }
        await guide.lookForAI()
        #expect(memory.provider == "codex")
        #expect(Guide.onlyReady([.claudeCode: Detection(provider: .claude), .codex: Detection(provider: .codex)]) == nil, "the user picks")
    }

    @Test func lookingForAnAIKeepsTheOneTheUserPicked() async {
        let memory = ConnectionMemory(SharedDefaults())
        memory.use(.antigravity)
        let guide = await model(memory) { Detection(provider: $0.provider, problem: $0 == .codex ? nil : .missing) }
        await guide.lookForAI()
        #expect(memory.provider == "antigravity")
    }

    @Test func onlyACopyThatWillBeGoneIsAskedToMove() {
        #expect(Guide.mustMove("/private/var/folders/x/AppTranslocation/y/d/Glide.app", canWrite: false))
        #expect(Guide.mustMove("/Volumes/Glide/Glide.app", canWrite: false))
        #expect(!Guide.mustMove("/Volumes/Work/Applications/Glide.app", canWrite: true))
        #expect(!Guide.mustMove("/Applications/Glide.app", canWrite: false))
    }

    @Test(arguments: [
        (GuideStep.access, false, true, false),
        (.access, true, false, true),
        (.claude, true, false, false),
        (.claude, true, true, true),
    ])
    func requiredStepsWaitUntilTheyAreReallyDone(step: GuideStep, permissions: Bool, connected: Bool, expected: Bool) {
        #expect(Guide.canContinue(step, permissionsReady: permissions, connected: connected, triedTask: false, practiced: false) == expected)
    }

    /// Connections on preferences in memory. Nothing outside is asked: every check finds what `found` says.
    @MainActor private func model(_ memory: ConnectionMemory, found: @escaping (Connection) -> Detection) -> GuideModel {
        let outside = Connections.Outside(check: { c, _, _ in
            memory.save(found(c), for: c)
            return found(c)
        }, test: { _, _ in .stopped }, testProfile: { _, _ in .stopped }, readKey: { _ in "" }, writeKey: { _, _ in false }, savedKey: { _ in nil })
        return GuideModel(step: .welcome, connections: Connections(memory: memory, outside: outside))
    }

    @Test func anyConnectionThatWorksPassesTheStepButOnlyTheOneInUse() async {
        await MainActor.run {
            let memory = ConnectionMemory(SharedDefaults())
            memory.save(Detection(provider: .codex, path: "/bin/codex"), for: .codex)
            let guide = model(memory) { Detection(provider: $0.provider) }
            #expect(!guide.connected, "Codex works, but it was not picked")
            guide.pick(.codex)
            #expect(guide.connected)
            guide.pick(.antigravity)
            #expect(!guide.connected, "never checked")
        }
    }

    @Test func aConnectionWithoutItsKeyOpensSettingsAndIsNotPicked() async {
        await MainActor.run {
            let memory = ConnectionMemory(SharedDefaults())
            let guide = model(memory) { Detection(provider: $0.provider) }
            var opened = 0
            guide.openAISettings = { opened += 1 }
            for c in [Connection.apiKey, .bedrock, .custom] {
                guide.pick(c)
                guide.act(on: c)
            }
            #expect(opened == 6)
            #expect(memory.provider == "auto")
        }
    }

    @Test func checkingAnotherConnectionKeepsTheOneThatWorks() async {
        await MainActor.run {
            let memory = ConnectionMemory(SharedDefaults())
            let guide = model(memory) { Detection(provider: $0.provider, problem: .signedOut) }
            guide.act(on: .codex)
            #expect(memory.provider == "codex", "nothing worked yet, so it is the one wanted")
            memory.save(Detection(provider: .codex, path: "/bin/codex"), for: .codex)
            guide.pick(.codex)
            guide.act(on: .antigravity)
            #expect(memory.provider == "codex")
        }
    }

    @Test func eachRowOffersTheStepThatIsMissing() {
        #expect(Guide.rowAction(.notSetUp, isSetUp: false, fixTitle: nil) == .setUp)
        #expect(Guide.rowAction(.keyRejected, isSetUp: true, fixTitle: nil) == .setUp)
        #expect(Guide.rowAction(.signInNeeded, isSetUp: true, fixTitle: "Sign in") == .fix("Sign in"))
        #expect(Guide.rowAction(.cantReach, isSetUp: true, fixTitle: nil) == .check, "a server that was not running may run now")
    }

    @Test func theFirstTaskCountsOnlyARequestMadeSinceTheGuideOpened() async {
        await MainActor.run {
            let log = ChatLog()
            log.asked("Open Calculator")
            log.ended(.replied("Done"))
            let before = Set(log.turns.map(\.id))
            #expect(!Guide.triedTask(log.turns, since: before))
            log.notice("Now using Opus.")
            #expect(!Guide.triedTask(log.turns, since: before))
            log.asked("Open Calculator")
            #expect(!Guide.triedTask(log.turns, since: before))
            log.ended(.failed("No internet connection"))
            #expect(!Guide.triedTask(log.turns, since: before))
            log.asked("Open Calculator")
            log.ended(.replied("Done"))
            #expect(Guide.triedTask(log.turns, since: before))
        }
    }

    @Test func stepsLeftCountsFromWhereItWouldOpen() {
        #expect(Guide.stepsLeft(done: true, saved: .access, permissionsReady: false, connected: false) == nil)
        #expect(Guide.stepsLeft(done: false, saved: .welcome, permissionsReady: false, connected: false) == 5)
        #expect(Guide.stepsLeft(done: false, saved: .finish, permissionsReady: false, connected: true) == 3)
        #expect(Guide.stepsLeft(done: false, saved: .finish, permissionsReady: true, connected: true) == 1)
    }

    @Test func skippingStopsItOpeningByItself() {
        #expect(Guide.opensAtLaunch(done: false, skipped: false))
        #expect(!Guide.opensAtLaunch(done: false, skipped: true))
        #expect(!Guide.opensAtLaunch(done: true, skipped: false))
    }

    @Test func setupDoesNotWaitForAMicrophone() {
        #expect(Guide.needed.map(\.title) == ["Accessibility", "Screen Recording"])
    }

    @Test func aRequestTriedOnOneStepDoesNotCountForTheNext() async {
        await MainActor.run {
            let log = ChatLog()
            let guide = model(ConnectionMemory(SharedDefaults())) { Detection(provider: $0.provider) }
            log.asked("Open Calculator")
            log.ended(.replied("Done"))
            #expect(Guide.triedTask(log.turns, since: guide.before))
            guide.save = { _ in }
            guide.next(after: log.turns)
            #expect(guide.step == .claude)
            #expect(!Guide.triedTask(log.turns, since: guide.before))
        }
    }

    @Test func aStuckPermissionOffersAWayOutThatDoesNotLoop() throws {
        let now = Date(), asked = now.addingTimeInterval(-60)
        let screen = try #require(Permission.all.first { $0.title == "Screen Recording" })
        let accessibility = try #require(Permission.all.first { $0.title == "Accessibility" })
        #expect(Guide.stuck(screen, asked: asked, granted: false, launched: now.addingTimeInterval(-120), now: now))
        #expect(!Guide.stuck(screen, asked: asked, granted: false, launched: now.addingTimeInterval(-30), now: now))
        #expect(Guide.stuck(accessibility, asked: asked, granted: false, launched: now.addingTimeInterval(-30), now: now))
        #expect(!Guide.stuck(accessibility, asked: nil, granted: false, launched: .distantPast, now: now))
    }

    @Test func theGuideComesBackWhenWhatItWaitsForIsDone() {
        func back(_ step: GuideStep, allowed: Int = 1, from before: Bool = false, to now: Bool = false) -> Bool {
            Guide.comesForward(step, allowedBefore: 1, allowedNow: allowed, connectedBefore: before, connectedNow: now)
        }
        #expect(back(.access, allowed: 2))
        #expect(!back(.access))
        #expect(!back(.finish, allowed: 2))
        #expect(back(.claude, from: false, to: true))
        #expect(!back(.claude, from: true, to: true))
        #expect(Guide.comesForward(.welcome, allowedBefore: 0, allowedNow: 0, connectedBefore: false, connectedNow: false, triedBefore: false, triedNow: true))
        #expect(!Guide.comesForward(.finish, allowedBefore: 0, allowedNow: 0, connectedBefore: false, connectedNow: false, triedBefore: false, triedNow: true))
    }

    @Test func eachTipShowsOnce() {
        #expect(Tips.next(spoken: true, finished: 1, shown: []) == Tips.esc)
        #expect(Tips.next(spoken: true, finished: 1, shown: [Tips.esc]) == nil)
        #expect(Tips.next(spoken: false, finished: 3, shown: [Tips.esc]) == Tips.chat)
        #expect(Tips.next(spoken: false, finished: 4, shown: [Tips.esc, Tips.chat]) == nil)
    }
}

struct PermissionStateTests {
    @Test func resetShowsOnlyAfterAllowWasClickedAWhileAgo() {
        let now = Date()
        #expect(!Permission.mayBeStuck(askedAt: nil, granted: false, now: now))
        #expect(!Permission.mayBeStuck(askedAt: now.addingTimeInterval(-5), granted: false, now: now))
        #expect(Permission.mayBeStuck(askedAt: now.addingTimeInterval(-11), granted: false, now: now))
        #expect(!Permission.mayBeStuck(askedAt: now.addingTimeInterval(-60), granted: true, now: now))
    }

    @Test func onlyTheThreeGlideNeedsAreRequired() {
        #expect(Set(Permission.all.filter(\.required).map(\.title)) == ["Accessibility", "Screen Recording", "Microphone"])
        #expect(Permission.shown(builtInVoice: false).count == 3)
        #expect(Permission.shown(builtInVoice: true).count == Permission.all.count)
    }
}

struct ChatFixTests {
    @Test func eachFixableErrorGetsItsButton() {
        #expect(FriendlyError.fix(for: FriendlyError.message(for: "Invalid API key · Please run /login")) == .signIn)
        #expect(FriendlyError.fix(for: FriendlyError.message(for: "error: unknown option '--x'")) == .update)
        #expect(FriendlyError.fix(for: FriendlyError.message(for: "You've hit your limit · resets 3pm")) == .changeModel)
        #expect(FriendlyError.fix(for: FriendlyError.message(for: "issue with the selected model (opus)")) == .changeModel)
        #expect(FriendlyError.fix(for: FriendlyError.codexSignedOut) == .signInCodex)
        #expect(FriendlyError.fix(for: FriendlyError.message(for: "getaddrinfo ENOTFOUND api.anthropic.com")) == .tryAgain)
    }

    @Test func aFollowUpIsKeptForTheResend() {
        let first = Agent.asked("", adding: "Find 10 leads", startsTask: true)
        let both = Agent.asked(first, adding: "Only in Oregon", startsTask: false)
        #expect(both.contains("Find 10 leads") && both.contains("Only in Oregon"))
        #expect(Agent.asked(both, adding: "Open Notes", startsTask: true) == "Open Notes")
    }
}
