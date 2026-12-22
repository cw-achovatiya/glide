import Foundation
import Testing
@testable import Glide

@MainActor
struct ChatLogTests {
    @Test func aTurnSurvivesBeingSavedAndLoaded() throws {
        let log = ChatLog()
        log.asked("(spoken) open the calendar")
        log.step("Opening Calendar")
        log.step("Done for today.", said: true)
        log.ended(.failed("No luck"))
        let data = try JSONEncoder().encode(log.turns)
        let back = try JSONDecoder().decode([ChatLog.Turn].self, from: data)
        #expect(back.count == 1)
        #expect(back[0].request == log.turns[0].request)
        #expect(back[0].spoken)
        #expect(back[0].steps == log.turns[0].steps)
        #expect(back[0].outcome == .failed("No luck"))
    }

    /// Retry sends what the history holds, so a long prompt must be held whole.
    @Test func aLongPromptIsKeptWhole() {
        let log = ChatLog()
        let prompt = String(repeating: "a line of a long prompt\n", count: 1000) + "the end"
        log.asked("(spoken) " + prompt)
        #expect(log.turns[0].request == prompt)
    }

    @Test func aChatSavedBeforeNoticesStillLoads() throws {
        let old = #"[{"request":"open mail","spoken":false,"steps":[],"outcome":{"replied":{"_0":"Done"}}}]"#
        let back = try JSONDecoder().decode([ChatLog.Turn].self, from: Data(old.utf8))
        #expect(back.count == 1)
        #expect(back[0].notice == nil)
    }

    @Test func aNoticeIsNotATaskSoTheNextStepGoesToTheRequest() {
        let log = ChatLog()
        log.notice("Now using Opus.")
        #expect(!log.isWorking)
        log.asked("open mail")
        log.step("Opening Mail")
        log.ended(.replied("Done"))
        #expect(log.turns[0].steps.isEmpty)
        #expect(log.turns[1].steps.count == 1)
    }
}

struct ChatModelTests {
    @Test func antigravityAndCustomShowOnlyOnceSetUp() {
        #expect(ChatModel.options(current: "sonnet", antigravityInstalled: false, customReady: false).map(\.id) == ["sonnet", "haiku", "opus", "opusplan"])
        #expect(ChatModel.options(current: "sonnet", antigravityInstalled: true, customReady: true).map(\.id)
            == ["sonnet", "haiku", "opus", "opusplan", "antigravity", "custom"])
        #expect(ChatModel.options(current: "custom", antigravityInstalled: false, customReady: false).map(\.id).last == "custom")
    }

    @Test func theCurrentChoiceFollowsTheProvider() {
        #expect(ChatModel.current(provider: "auto", model: "opus", lastChoice: .claude) == "opus")
        #expect(ChatModel.current(provider: "auto", model: "opus", lastChoice: .antigravity) == "antigravity")
        #expect(ChatModel.current(provider: "custom", model: "opus", lastChoice: nil) == "custom")
    }

    @Test func pickingAClaudeModelLeavesAnotherProvider() {
        #expect(ChatModel.choose("opus", provider: "auto", lastChoice: .claude) == ("auto", "opus"))
        #expect(ChatModel.choose("opus", provider: "antigravity", lastChoice: nil) == ("claude", "opus"))
        #expect(ChatModel.choose("haiku", provider: "auto", lastChoice: .antigravity) == ("claude", "haiku"))
        #expect(ChatModel.choose("custom", provider: "auto", lastChoice: .claude) == ("custom", nil))
    }
}

struct RecapTests {
    @Test func anUnfinishedTaskKeepsItsStepsUntilATaskFinishes() throws {
        var recap = Recap()
        recap.add(asked: "find 25 leads", answered: "12 of 25 found. Shall I go on?", unfinishedSteps: ["Opening LinkedIn", "12 of 25 found"])
        let preface = try #require(recap.preface)
        #expect(recap.hasUnfinishedTask)
        #expect(preface.contains("did not finish: find 25 leads"))
        #expect(preface.contains("- 12 of 25 found"))
        recap.add(asked: "go ahead", answered: "Done, 25 of 25.")
        #expect(!recap.hasUnfinishedTask)
        #expect(recap.preface?.contains("did not finish") == false)
        recap.clear()
        #expect(recap.preface == nil)
    }
}
