import Testing
@testable import Glide

struct ModelTierTests {
    private func model(_ request: String, provider: Provider = .claude, enabled: Bool = true, running: Bool = false,
                       earlierTask: Bool = false, unfinished: Bool = false) -> String {
        ModelTier.decide(request: request, selected: "sonnet", provider: provider, fastEnabled: enabled, running: running,
                         earlierTask: earlierTask, unfinished: unfinished).model
    }

    @Test(arguments: ["go ahead", "(spoken) continue", "yes do it", "keep going", "do the rest"])
    func aFollowUpToAnEarlierTaskStaysOnTheSelectedModel(request: String) {
        #expect(model(request, earlierTask: true) == "sonnet")
    }

    @Test func anythingAfterAnUnfinishedTaskStaysOnTheSelectedModel() {
        #expect(model("open gmail", earlierTask: true, unfinished: true) == "sonnet")
        #expect(model("open gmail", earlierTask: true) == ModelTier.fast)
        #expect(model("go ahead") == ModelTier.fast)
    }

    @Test(arguments: [
        "open gmail", "(spoken) scroll down", "Hey Glide, can you play the next song please", "switch to the second tab",
        "close this window", "youtube kholo", "click the Archive button", "type hello in the search box", "switch to tab 2",
    ])
    func simpleOneStepRequestsGoFast(request: String) {
        #expect(model(request) == ModelTier.fast)
    }

    @Test(arguments: [
        "open gmail and reply to Rahul", "open chrome then go to youtube", "youtube kholo aur song chalao",
        "open slack, after that check mentions", "find 25 designers on linkedin", "why is this page so slow",
        "summarise this article", "write an email to Neha", "what is on my screen", "open the settings?",
        "the meeting notes from yesterday", "open the quarterly planning document that Priya shared with the whole design team",
    ])
    func compoundLongOrThoughtfulRequestsKeepTheSelectedModel(request: String) {
        #expect(model(request) == "sonnet")
    }

    @Test func fastTierOnlyWhenAllowed() {
        #expect(model("open gmail", enabled: false) == "sonnet")
        #expect(model("open gmail", provider: .antigravity) == "sonnet")
        #expect(model("open gmail", provider: .custom) == "sonnet")
        #expect(model("open gmail", running: true) == "sonnet")
    }

    @Test func reasonNeverContainsTheRequest() {
        let reason = ModelTier.decide(request: "open secretproject", selected: "sonnet", provider: .claude,
                                      fastEnabled: true, running: false).reason
        #expect(!reason.contains("secretproject"))
    }

    @Test(arguments: [
        ("I couldn't find a Save button on this page.", true), ("I can’t see that window.", true),
        ("I was unable to open it.", true), ("Unable to open it.", true), ("Sorry, I couldn't do that. The page is blank.", true),
        ("Sam is unable to attend Friday.", false), ("Replied to 3 mails. I couldn't find any others.", false), ("Done.", false), ("Opened Gmail.", false), ("Which one, the tab or the agent?", false),
    ])
    func aReplyThatGaveUpIsNoticed(reply: String, gaveUp: Bool) {
        #expect(ModelTier.gaveUp(reply) == gaveUp)
    }
}
