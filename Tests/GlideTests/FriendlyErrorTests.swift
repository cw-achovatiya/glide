import Testing
@testable import Glide

struct FriendlyErrorTests {
    @Test func signInProblemsSayHowToSignIn() {
        for text in ["Invalid API key · Please run /login", "API Error: 401 {\"type\":\"authentication_error\"}", "OAuth token has expired"] {
            #expect(FriendlyError.message(for: text).hasPrefix("Claude isn't signed in"))
        }
    }

    @Test func limitsKeepTheResetTimeOnlyWhenGiven() {
        #expect(FriendlyError.message(for: "You've hit your limit · resets 3pm (Europe/London)").contains("It resets at 3pm (Europe/London);"))
        #expect(FriendlyError.message(for: "API Error: 429 rate_limit_error").contains("It resets later;"))
        #expect(FriendlyError.message(for: "API Error: 529 Overloaded").hasPrefix("You've hit your Claude usage limit"))
    }

    @Test func otherKnownFailures() {
        #expect(FriendlyError.message(for: "There's an issue with the selected model (opus). It may not exist or you may not have access to it.")
            .hasPrefix("This Claude plan doesn't include that model"))
        #expect(FriendlyError.message(for: "getaddrinfo ENOTFOUND api.anthropic.com") == "No internet connection")
        #expect(FriendlyError.message(for: "error: unknown option '--permission-prompts=none'") == FriendlyError.update)
    }

    @Test(arguments: [
        ("API Error: 529 Overloaded", true), ("API Error: 500 Internal server error", true), ("read ECONNRESET", true),
        ("Request timed out.", true), ("API Error: 429 rate_limit_error", false), ("You've hit your limit · resets 3pm", false),
        ("Claude isn't signed in", false), ("The page would not load.", false),
    ])
    func onlyPassingFailuresAreRetried(text: String, transient: Bool) {
        #expect(FriendlyError.transient(text) == transient)
    }

    @Test func unknownTextIsKeptButTrimmed() {
        #expect(FriendlyError.message(for: "  The page would not load.\n") == "The page would not load.")
        #expect(FriendlyError.known("The page would not load.") == nil)
    }
}
