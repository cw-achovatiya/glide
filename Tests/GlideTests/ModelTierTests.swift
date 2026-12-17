import Testing
@testable import Glide

struct ModelTierTests {
    private func model(_ request: String, complex: Bool = false, provider: Provider = .claude, enabled: Bool = true,
                       running: Bool = false) -> String {
        ModelTier.decide(request: request, complex: complex, selected: "sonnet", provider: provider,
                         fastEnabled: enabled, running: running).model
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
        #expect(model("open gmail", complex: true) == ComplexMode.model)
    }

    @Test func reasonNeverContainsTheRequest() {
        let reason = ModelTier.decide(request: "open secretproject", complex: false, selected: "sonnet", provider: .claude,
                                      fastEnabled: true, running: false).reason
        #expect(!reason.contains("secretproject"))
    }

    @Test(arguments: [
        ("I couldn't find a Save button on this page.", true), ("I can’t see that window.", true),
        ("I was unable to open it.", true), ("Done.", false), ("Opened Gmail.", false), ("Which one, the tab or the agent?", false),
    ])
    func aReplyThatGaveUpIsNoticed(reply: String, gaveUp: Bool) {
        #expect(ModelTier.gaveUp(reply) == gaveUp)
    }
}
