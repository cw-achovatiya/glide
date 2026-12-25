import Foundation
import Testing
@testable import Glide

struct PlanLimitTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func limit(_ info: [String: Any]) -> PlanLimit? { PlanLimit(event: ["type": "rate_limit_event", "rate_limit_info": info], now: now) }

    @Test func aWarningSaysWhichLimitAndHowMuchIsUsed() throws {
        let found = try #require(limit(["status": "allowed_warning", "resetsAt": 1_800_003_600, "rateLimitType": "five_hour",
                                        "utilization": 0.85, "somethingNew": ["a": 1]]))
        #expect(found.status == .warning)
        #expect(found.notice.hasPrefix("You have used 85% of your 5-hour Claude limit. It resets "))
        let bare = try #require(limit(["status": "allowed_warning", "resets_at": 1_800_003_600, "rate_limit_type": "seven_day"]))
        #expect(bare.notice.hasPrefix("You are close to your weekly Claude limit."))
    }

    @Test func anEventWithPartsMissingOrOldIsIgnored() {
        #expect(limit(["status": "allowed_warning", "rateLimitType": "five_hour"]) == nil)
        #expect(limit(["status": "allowed_warning", "resetsAt": 1_800_003_600]) == nil)
        #expect(limit(["status": "new_status", "resetsAt": 1_800_003_600, "rateLimitType": "five_hour"]) == nil)
        #expect(limit(["status": "rejected", "resetsAt": 1_799_999_999, "rateLimitType": "five_hour"]) == nil, "it has reset by now")
        #expect(PlanLimit(event: ["type": "rate_limit_event"], now: now) == nil)
        #expect(limit(["status": "rejected", "resetsAt": 1_800_003_600, "rateLimitType": "overage"])?.isPlan == false)
    }

    @Test func theTimeClaudeSaidBeatsTheOneReadFromTheText() {
        let message = FriendlyError.known("You've hit your limit", resets: "at 4:00 PM")
        #expect(message?.contains("It resets at 4:00 PM.") == true)
    }
}

struct FriendlyErrorTests {
    @Test func aThrottledServerIsNotTheUsersLimit() {
        let text = "API Error: Server is temporarily limiting requests (not your usage limit)"
        #expect(FriendlyError.known(text) == FriendlyError.busy)
        #expect(FriendlyError.known(text, for: .bedrock)?.hasPrefix("Amazon Bedrock is busy") == true)
        #expect(FriendlyError.transient(text))
    }

    @Test(arguments: [
        ("Request timed out. Check your internet connection and proxy settings", FriendlyError.noAnswer),
        ("Unable to connect to API: sign in to network or proxy. The request was redirected (RedirectRefused)", FriendlyError.offline),
        ("Connection refused — a firewall or proxy may be blocking it (ECONNREFUSED)", FriendlyError.offline),
    ])
    func aGuessAboutAProxyIsNotOne(text: String, expected: String) {
        let message = FriendlyError.known(text)
        #expect(message == expected || (expected == FriendlyError.offline && message == FriendlyError.unsupportedProxy))
    }

    @Test func signInProblemsSayHowToSignIn() {
        for text in ["Invalid API key · Please run /login", "API Error: 401 {\"type\":\"authentication_error\"}", "OAuth token has expired"] {
            #expect(FriendlyError.message(for: text).hasPrefix("Claude isn't signed in"))
        }
    }

    @Test func limitsKeepTheResetTimeOnlyWhenGiven() {
        #expect(FriendlyError.message(for: "You've hit your limit · resets Oct 9, 3pm (Europe/London)").contains("It resets at Oct 9, 3pm (Europe/London)."))
        #expect(!FriendlyError.message(for: "You've hit your limit · resets 3pm (Europe/London)").contains("Europe/London"), "it is this Mac's own time")
        #expect(FriendlyError.message(for: "API Error: 429 rate_limit_error").contains("It resets later."))
    }

    @Test func aResetTimeIsReadInItsOwnZone() throws {
        let noon = try #require(ISO8601DateFormatter().date(from: "2026-07-01T12:00:00Z"))
        func date(_ time: String) -> String? { FriendlyError.resetDate(time, now: noon).map { ISO8601DateFormatter().string(from: $0) } }
        #expect(date("3pm (America/Chicago)") == "2026-07-01T20:00:00Z")
        #expect(date("12:30am (Europe/London)") == "2026-07-01T23:30:00Z")
        #expect(date("9am (Europe/London)") == "2026-07-02T08:00:00Z", "already past today")
        for other in ["3pm", "Oct 9, 3pm (Europe/London)", "13pm (Europe/London)", "3pm (Nowhere)"] { #expect(date(other) == nil, "\(other)") }
    }

    @Test func chatLeavesOutWhatItsButtonDoes() {
        #expect(FriendlyError.inChat(FriendlyError.signedOut) == "Claude isn't signed in.")
        #expect(FriendlyError.inChat(FriendlyError.message(for: "You've hit your limit")) == "You've hit your Claude usage limit. It resets later.")
        #expect(FriendlyError.inChat(FriendlyError.offline) == "No internet connection.")
        #expect(FriendlyError.inChat("Glide closed before this finished.") == "Glide closed before this finished.")
    }

    @Test func aBusyServerIsNotAUsageLimit() {
        #expect(FriendlyError.message(for: "API Error: 529 Overloaded") == FriendlyError.busy)
        #expect(FriendlyError.fix(for: FriendlyError.busy) == .tryAgain)
    }

    @Test func aRefusedApiKeyIsNamedInsteadOfOfferingSignIn() throws {
        let message = try #require(FriendlyError.known("Invalid API key", keySource: "ANTHROPIC_API_KEY"))
        #expect(message.contains("ANTHROPIC_API_KEY"))
        #expect(FriendlyError.fix(for: message) == .tryAgain)
        #expect(FriendlyError.known("Invalid API key", keySource: nil) == FriendlyError.signedOut)
    }

    @Test(arguments: [Connection.apiKey, .bedrock, .custom])
    func aConnectionOfTheUsersOwnIsPutRightInSettings(connection: Connection) throws {
        for text in ["API Error: 401 authentication_error", "API Error: 429 rate_limit_error"] {
            let message = try #require(FriendlyError.known(text, for: connection, keySource: "Settings > AI"))
            #expect(message.contains("Settings > AI"))
            #expect(message != FriendlyError.signedOut && !message.hasPrefix(FriendlyError.usageLimit), "no Claude plan is involved")
        }
        let missing = try #require(FriendlyError.known("model not found", for: connection))
        #expect(!missing.contains("Claude plan"))
    }

    @Test(arguments: ["API Error: 403 You don't have access to the model with the specified model ID.",
                      "API Error: 403 User: arn:aws:iam::1:user/x is not authorized to perform: bedrock:InvokeModel on resource: y"])
    func aModelTheAWSAccountLacksIsNotABadSignIn(text: String) {
        #expect(FriendlyError.known(text, for: .bedrock)?.contains("Check the model") == true)
        #expect(FriendlyError.known("API Error: 403 Forbidden", for: .bedrock) == FriendlyError.bedrockRefused)
    }

    @Test func anExpiredAWSSignInIsNotAMissingModel() {
        let text = "API Error: The security token included in the request is expired. The model is not available."
        #expect(FriendlyError.known(text, for: .bedrock)?.contains("sign-in") == true)
        #expect(FriendlyError.known("Invocation of model ID x with on-demand throughput isn't supported", for: .bedrock)?.contains("Check the model") == true)
    }

    @Test func aServerThatIsNotRunningIsNotTheInternetBeingDown() {
        #expect(FriendlyError.known("connect ECONNREFUSED 127.0.0.1:11434", for: .custom)?.contains("your custom server") == true)
        #expect(FriendlyError.known("connect ECONNREFUSED 1.2.3.4:443", for: .apiKey) == FriendlyError.offline)
    }

    @Test(arguments: ["Credit balance is too low", "API Error: 429 insufficient_quota", "{\"type\":\"billing_error\"}", "HTTP 402", "status code: 402"])
    func anEmptyAccountIsNotALimitThatResets(text: String) {
        for connection in Connection.allCases { #expect(FriendlyError.known(text, for: connection) == FriendlyError.outOfCredit) }
        #expect(!FriendlyError.transient(text))
    }

    @Test func wordsAboutMoneyAloneAreNotAnEmptyAccount() {
        #expect(FriendlyError.known("The billing page has 402 rows.") == nil)
    }

    @Test(arguments: [
        ("Unable to connect to API: self-signed certificate in certificate chain", FriendlyError.certificate),
        ("Connection error: UNABLE_TO_GET_ISSUER_CERT_LOCALLY", FriendlyError.certificate),
        ("HTTP 407 Proxy Authentication Required", FriendlyError.proxy),
        ("Unable to connect through the proxy", FriendlyError.proxy),
        ("We have updated our Consumer Terms. Accept them to continue", FriendlyError.newTerms),
    ])
    func aNetworkOrAccountThatBlocksGlideIsNotTheInternetBeingDown(text: String, expected: String) {
        #expect(FriendlyError.known(text) == expected)
        #expect(!FriendlyError.transient(text) || expected == FriendlyError.proxy)
    }

    @Test func aBlockedRegionNamesTheAIInUse() {
        let text = "Your location is not supported"
        #expect(FriendlyError.known(text, for: .codex)?.hasPrefix("ChatGPT isn't available") == true)
        #expect(FriendlyError.known(text, for: .claudeCode)?.hasPrefix("Claude isn't available") == true)
        #expect(!FriendlyError.transient(text))
    }

    @Test func codexFailuresGetTheButtonThatFixesThem() {
        let reused = "Your refresh token was already used to generate a new access token."
        #expect(FriendlyError.fix(for: FriendlyError.known(reused, for: .codex) ?? "") == .signInCodex)
        #expect(FriendlyError.fix(for: FriendlyError.codexPaidKey) == .signInCodex)
        #expect(FriendlyError.known("The 'x' model requires a newer version of Codex.", for: .codex) == FriendlyError.codexOutdated)
        #expect(FriendlyError.known("You've hit your usage limit. Try again at 3pm", for: .codex) == nil, "its own words name ChatGPT and the time")
    }

    @Test func aCompanyRuleOnToolsIsNotASignInProblem() {
        let text = "You cannot use --strict-mcp-config when an enterprise MCP config is present"
        #expect(FriendlyError.known(text)?.contains("Ask IT") == true)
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

    @Test func aServersRawReplyIsNeverShown() {
        #expect(FriendlyError.unknown("API Error: 500 {\"type\":\"error\"}", for: .claudeCode).hasPrefix("Claude has a problem on its side"))
        #expect(FriendlyError.unknown("API Error: 400 {\"message\":\"x\"}", for: .custom).hasPrefix("Your custom server could not finish this"))
        #expect(FriendlyError.unknown("", for: .antigravity).hasPrefix("Antigravity could not finish this"))
        #expect(FriendlyError.unknown("The page would not load.", for: .claudeCode) == "The page would not load.")
    }

    @Test func onlyAProxyGlideCannotPassOnIsNamed() {
        let automatic: [String: Any] = ["ProxyAutoConfigEnable": 1, "ProxyAutoConfigURLString": "http://pac.example/p.pac"]
        #expect(FriendlyError.usesUnsupportedProxy(env: [:], system: automatic))
        #expect(FriendlyError.usesUnsupportedProxy(env: [:], system: ["SOCKSEnable": 1]))
        #expect(!FriendlyError.usesUnsupportedProxy(env: ["HTTPS_PROXY": "http://p:1"], system: automatic))
        #expect(!FriendlyError.usesUnsupportedProxy(env: [:], system: automatic.merging(["HTTPSEnable": 1]) { $1 }))
        #expect(!FriendlyError.usesUnsupportedProxy(env: [:], system: [:]))
    }

    @Test func unknownTextIsKeptButTrimmed() {
        #expect(FriendlyError.message(for: "  The page would not load.\n") == "The page would not load.")
        #expect(FriendlyError.known("The page would not load.") == nil)
    }
}
