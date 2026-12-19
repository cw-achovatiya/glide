import Foundation
import Testing
@testable import Glide

struct GuideTests {
    @Test func theGuideNeverOpensPastAPermissionThatIsOff() {
        #expect(Guide.start(saved: .voiceTyping, permissionsReady: false) == .access)
        #expect(Guide.start(saved: .welcome, permissionsReady: false) == .welcome)
    }

    @Test func someoneWithEverythingAllowedStartsAtClaude() {
        #expect(Guide.start(saved: .welcome, permissionsReady: true) == .claude)
        #expect(Guide.start(saved: .voiceTyping, permissionsReady: true) == .voiceTyping)
    }

    @Test(arguments: [
        (GuideStep.access, false, ClaudeStatus.ready, false),
        (.access, true, .signedOut, true),
        (.claude, true, .checking, false),
        (.claude, true, .signedOut, false),
        (.claude, true, .ready, true),
    ])
    func requiredStepsWaitUntilTheyAreReallyDone(step: GuideStep, permissions: Bool, claude: ClaudeStatus, expected: Bool) {
        #expect(Guide.canContinue(step, permissionsReady: permissions, claude: claude, otherAI: false, triedTask: false, practiced: false) == expected)
    }

    @Test func anotherAIPassesTheClaudeStep() {
        #expect(Guide.canContinue(.claude, permissionsReady: true, claude: .missing, otherAI: true, triedTask: false, practiced: false))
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
        #expect(Guide.stepsLeft(done: true, saved: .access, permissionsReady: false) == nil)
        #expect(Guide.stepsLeft(done: false, saved: .welcome, permissionsReady: false) == 5)
        #expect(Guide.stepsLeft(done: false, saved: .finish, permissionsReady: false) == 5)
        #expect(Guide.stepsLeft(done: false, saved: .finish, permissionsReady: true) == 1)
    }

    @Test func skippingStopsItOpeningByItself() {
        #expect(Guide.opensAtLaunch(done: false, skipped: false))
        #expect(!Guide.opensAtLaunch(done: false, skipped: true))
        #expect(!Guide.opensAtLaunch(done: true, skipped: false))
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
        #expect(FriendlyError.fix(for: FriendlyError.message(for: "getaddrinfo ENOTFOUND api.anthropic.com")) == .tryAgain)
    }

    @Test func aFollowUpIsKeptForTheResend() {
        let first = Agent.asked("", adding: "Find 10 leads", startsTask: true)
        let both = Agent.asked(first, adding: "Only in Gujarat", startsTask: false)
        #expect(both.contains("Find 10 leads") && both.contains("Only in Gujarat"))
        #expect(Agent.asked(both, adding: "Open Notes", startsTask: true) == "Open Notes")
    }
}
