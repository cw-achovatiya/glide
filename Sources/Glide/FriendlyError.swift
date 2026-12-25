import CFNetwork
import Foundation

/// Plain sentences for the CLI failures people actually hit, so they know what to do next. Each names the AI in use.
/// Chat offers a button for the ones that say "Settings > AI", besides the ones in `Fix`.
enum FriendlyError {
    static let update = "Your Claude Code is too old for Glide. Update it from Chat, or run claude update in Terminal"
    static let signedOut = "Claude isn't signed in. Sign in from Chat, or run claude auth login in Terminal"
    static let keyRefused = "Claude refused your API key. Replace it in Settings > AI"
    static let bedrockRefused = "Amazon Bedrock refused your sign-in. Check it in Settings > AI"
    static let offline = "No internet connection"
    /// A short pause the server asks for, which its text calls "not your usage limit".
    private static let throttlePattern = #"not your usage limit|temporarily limiting requests"#
    /// What the CLI says about any connection that failed: a guess, not a proxy that answered.
    private static let proxyGuess = #"connection and proxy settings|sign in to network or proxy|firewall or proxy may be"#
    static let busy = "Claude is busy right now. Try again in a minute"
    static let noAnswer = "Claude did not answer in time. Try again in a minute, or pick another AI in Settings > AI"
    static let codexSignedOut = "Codex is not signed in with ChatGPT. Run `codex login` in Terminal."
    static let codexPaidKey = "Codex is signed in with an API key, which is charged per use. Run `codex login` and choose ChatGPT."
    static let codexOutdated = "This model needs a newer Codex. Update Codex, or pick another model in Settings > AI"
    /// How the sentence for a used-up plan starts; the time it resets follows.
    static let usageLimit = "You've hit your Claude usage limit"
    static let noAI = "Glide has no AI to work with. Install Claude Code and sign in, or pick another AI in Settings > AI"
    static let outOfCredit = "This account is out of credit. Add credit, or pick another AI in Settings > AI"
    static let certificate = "The secure connection could not be verified. Check this Mac's date and time, or ask your network administrator"
    static let proxy = "Your network's proxy did not let Glide through. Check the proxy in System Settings > Network, or ask your network administrator"
    static let unsupportedProxy = "Glide couldn't reach the internet. This Mac uses an automatic or SOCKS proxy, which the AI can't use. "
        + "Ask your network administrator for a secure web proxy (HTTPS) and add it in System Settings > Network"
    static let toolsBlocked = "Your organization's Claude settings block Glide's tools. Ask IT to allow them, or pick another AI in Settings > AI"
    static let toolsFailed = "Claude couldn't connect to Glide's tools, so it can't use your Mac. Quit Glide and open it again"
    static let keychainRefused = "macOS didn't let Glide read your saved key. Try again and choose Always Allow, or paste the key again in Settings > AI"
    static let newTerms = "Claude's terms have changed. Open claude.ai in your browser and accept them, then try again"

    /// The button that fixes a failure shown in Chat.
    enum Fix: Equatable {
        case signIn, signInCodex, update, changeModel, tryAgain
    }

    /// Read from the sentence `known` wrote, which is what Chat keeps.
    static func fix(for message: String) -> Fix {
        if message == signedOut { return .signIn }
        if message == codexSignedOut || message == codexPaidKey { return .signInCodex }
        if message == update { return .update }
        if message.hasPrefix(usageLimit) || message.hasPrefix("This Claude plan doesn't include") || message.hasPrefix("This API key can't use") {
            return .changeModel
        }
        return .tryAgain
    }

    private static let otherModel = " You can pick another model in Chat"

    /// A failure as Chat says it: the button under it does what the rest of the sentence would explain.
    static func inChat(_ message: String) -> String {
        if message == signedOut { return "Claude isn't signed in." }
        if message == update { return "Your Claude Code is too old for Glide." }
        let text = message.hasPrefix(usageLimit) ? message.replacingOccurrences(of: otherModel, with: "") : message
        return text.last.map { $0.isLetter || $0.isNumber } == true ? text + "." : text
    }

    /// The plain sentence, or the CLI's own text trimmed when it is not a known failure.
    static func message(for cliText: String) -> String {
        known(cliText) ?? cliText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let creditPattern =
        #"credit balance is too low|insufficient[ _]?(quota|credits?|funds|balance)|billing_error|(http|status|error|code)[^0-9a-z]{0,4}402\b"#
    private static let certificatePattern =
        #"self.signed|certificate|unable_to_get_issuer|cert_has_expired|unable_to_verify|\bssl\b|tls handshake"#
    private static let regionPattern =
        #"location is not supported|not (available|supported) in your (country|region|location)|unsupported_country"#
    private static let termsPattern =
        #"(consumer terms|terms of service).{0,200}(accept|updated)|(accept|updated).{0,200}(consumer terms|terms of service)"#

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// The AI as a sentence names it.
    private static func name(_ connection: Connection) -> String {
        switch connection {
        case .claudeCode, .terminalSetup, .apiKey: return "Claude"
        case .bedrock: return "Amazon Bedrock"
        case .custom: return "Your custom server"
        case .codex: return "ChatGPT"
        case .antigravity: return "Antigravity"
        }
    }

    /// Nil when the text is not one of the known failures. `keySource` is the variable the key of someone's own Terminal
    /// setup came from: signing in does not help while it is set. `resets` is when the plan's limit ends, when Claude
    /// said so apart from the text.
    static func known(_ cliText: String, for connection: Connection = .claudeCode, keySource: String? = Providers.claudeKeySource,
                      resets: String? = nil) -> String? {
        let text = cliText.lowercased()
        func has(_ pattern: String) -> Bool { matches(text, pattern) }
        let runsClaude = connection.provider == .claude || connection == .custom
        let name = name(connection)

        if runsClaude, text.contains("unknown option") { return update }
        if has(creditPattern) { return outOfCredit }
        if has(certificatePattern) { return certificate }
        if !has(proxyGuess), has(#"proxy authentication|proxy.{0,40}(refused|failed|error|denied)|(connect|tunnel).{0,40}\bproxy\b|(http|status|error|code)[^0-9a-z]{0,4}407\b"#) {
            return proxy
        }
        // Bedrock says this about one model, which is handled below.
        if connection != .bedrock, has(regionPattern) { return "\(name) isn't available in your country or region. Pick another AI in Settings > AI" }
        if connection.provider == .claude, has(termsPattern) { return newTerms }
        if runsClaude, text.contains("enterprise mcp config") {
            return toolsBlocked
        }

        if connection == .codex {
            if has(#"refresh token.{0,80}(already used|revoked|expired)"#) { return codexSignedOut }
            if has("requires a newer version of codex") { return codexOutdated }
        }
        if connection == .bedrock {
            if has(#"could not load credentials|sso session|unrecognizedclient|security token|token.{0,40}expired"#) { return bedrockRefused }
            // Said with a 403 too, by a sign-in that works.
            if has(#"on-demand throughput|model identifier|access.{0,40}\bmodel|not authorized to perform:? ?bedrock:invoke"#) {
                return "Amazon Bedrock doesn't offer that model to you. Check the model in Settings > AI"
            }
            if has(#"not authorized|access ?denied|\b403\b"#) { return bedrockRefused }
        }
        if has(#"not logged in|\b401\b|invalid api key|authentication_error|token (has )?expired|/login"#) {
            switch connection {
            case .claudeCode, .terminalSetup:
                return keySource.map { "Claude refused the API key in \($0). Correct or remove it where you set it, then reopen Glide" } ?? signedOut
            case .apiKey: return keyRefused
            case .bedrock: return bedrockRefused
            case .custom: return "Your custom server refused the key. Check it in Settings > AI"
            case .codex: return codexSignedOut
            case .antigravity: return "Antigravity isn't signed in. Sign in from Settings > AI, or run agy login in Terminal"
            }
        }
        // What ChatGPT and Antigravity say about their limits and models already names them, with the time it resets.
        if runsClaude {
            let ownServer = connection == .bedrock || connection == .custom
            if has(#"overloaded|\b529\b"#) || has(throttlePattern) { return ownServer ? "\(name) is busy right now. Try again in a minute" : busy }
            if has(#"usage limit|\b429\b|rate.?limit|limit reached|hit your limit"#) {
                if ownServer { return "\(name) has reached its limit for now. Try again later, or pick another AI in Settings > AI" }
                if connection == .apiKey || (connection == .terminalSetup && keySource != nil) {
                    return "Your API key has reached its limit for now. Try again in a minute, or pick another AI in Settings > AI"
                }
                let when = resets ?? resetTime(cliText).map { time in resetDate(time).map(PlanLimit.when) ?? "at \(time)" } ?? "later"
                return "\(usageLimit). It resets \(when).\(otherModel)"
            }
            if has(#"model.{0,80}(not available|not found|does not exist|may not exist|not have access|not_found_error)|issue with the selected model"#) {
                switch connection {
                case .claudeCode, .terminalSetup: return "This Claude plan doesn't include that model. Pick another model in Chat"
                case .apiKey: return "This API key can't use that model. Pick another model in Chat"
                default: return "\(name) doesn't offer that model to you. Check the model in Settings > AI"
                }
            }
        }
        if has(#"enotfound|econnrefused|econnreset|etimedout|getaddrinfo|network|unable to connect|can.t reach the api|failedtoopensocket|connection (error|refused)|fetch failed|offline"#) {
            return connection == .custom ? "Glide can't reach your custom server. Check that it is running, and its address in Settings > AI"
                : usesUnsupportedProxy() ? unsupportedProxy : offline
        }
        if has(#"request timed out|connection (closed|lost)|response stalled"#) {
            return "\(name) did not answer in time. Try again in a minute, or pick another AI in Settings > AI"
        }
        return nil
    }

    /// Whether this Mac reaches the internet through a kind of proxy that `SystemProxy` can't pass on to the AI.
    static func usesUnsupportedProxy(env: [String: String] = Providers.knownEnvironment, system: [String: Any] = SystemProxy.settings) -> Bool {
        func on(_ key: CFString) -> Bool { (system[key as String] as? NSNumber)?.boolValue == true }
        guard !Providers.hasExportedProxy(env), !on(kCFNetworkProxiesHTTPSEnable) else { return false }
        return on(kCFNetworkProxiesProxyAutoConfigEnable) || on(kCFNetworkProxiesProxyAutoDiscoveryEnable) || on(kCFNetworkProxiesSOCKSEnable)
    }

    /// For a failure that is not a known one: its own words when they are a sentence, never a server's raw reply.
    static func unknown(_ cliText: String, for connection: Connection) -> String {
        let text = cliText.lowercased(), name = name(connection)
        if matches(text, #"api error:? 5\d\d|internal server error|"api_error""#) { return "\(name) has a problem on its side. Try again in a few minutes" }
        if text.isEmpty || matches(text, #"^api error|\{\s*""#) { return "\(name) could not finish this. Try again, or start a new chat" }
        return Redact.clean(cliText)
    }

    /// A failure that usually goes away on its own: a server error, an overloaded API or a dropped connection.
    /// A usage limit is not one: it lasts for hours. Nor is anything the user has to put right first.
    static func transient(_ cliText: String) -> Bool {
        let text = cliText.lowercased()
        if matches(text, throttlePattern) { return true }
        if matches(text, #"usage limit|limit reached|hit your limit|\b429\b"#) { return false }
        if [creditPattern, certificatePattern, regionPattern, termsPattern].contains(where: { matches(text, $0) }) { return false }
        return matches(text, #"overloaded|\b5(00|02|03|04|29)\b|internal server error|api error|econnreset|etimedout|socket hang up|timed? ?out|connection (error|closed|lost)|response stalled|failedtoopensocket|fetch failed"#)
    }

    /// A failure caused by something in the conversation itself, so the same session would fail again on every request.
    static func staysInSession(_ cliText: String) -> Bool {
        matches(cliText.lowercased(),
                #"thinking.{0,40}blocks?.{0,60}cannot be modified|image.{0,60}(too large|exceeds|dimensions?)|unable to resize image|prompt is too long"#)
    }

    /// "resets 3pm (Europe/London)" and the like, as the CLI wrote it.
    private static func resetTime(_ text: String) -> String? {
        guard let range = text.range(of: #"resets?( at)? [^·|\n.]{1,40}"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let words = text[range].split(separator: " ").drop { $0.lowercased().hasPrefix("reset") || $0.lowercased() == "at" }
        let time = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return time.isEmpty ? nil : time
    }

    /// The next "3pm (Europe/London)" after `now`. Nil for any other form, such as one with a date.
    static func resetDate(_ time: String, now: Date = Date()) -> Date? {
        guard let parts = time.wholeMatch(of: #/(\d{1,2})(?::(\d{2}))?\s*([ap])m\s*\(([^)]+)\)/#.ignoresCase()),
              let hour = Int(parts.1), (1...12).contains(hour), let zone = TimeZone(identifier: String(parts.4)) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let minute = parts.2.flatMap { Int($0) } ?? 0
        return calendar.nextDate(after: now, matching: DateComponents(hour: hour % 12 + (parts.3.lowercased() == "p" ? 12 : 0), minute: minute),
                                 matchingPolicy: .nextTime)
    }
}

/// What Claude says about the limits of the plan while it works, from a `rate_limit_event`.
struct PlanLimit: Equatable {
    enum Status: String { case allowed, warning = "allowed_warning", rejected }

    let status: Status
    let type: String
    let resets: Date
    /// How much of the limit is used, in percent.
    let used: Int?

    /// Nil when a part is missing, is from a newer version, or is about a limit that has reset by now.
    init?(event: [String: Any], now: Date = Date()) {
        guard let info = event["rate_limit_info"] as? [String: Any] ?? event["rateLimitInfo"] as? [String: Any],
              let status = (info["status"] as? String).flatMap(Status.init),
              let type = (info["rateLimitType"] ?? info["rate_limit_type"]) as? String,
              let seconds = ((info["resetsAt"] ?? info["resets_at"]) as? NSNumber)?.doubleValue, seconds > now.timeIntervalSince1970
        else { return nil }
        self.status = status
        self.type = type
        resets = Date(timeIntervalSince1970: seconds)
        // A fraction, which can pass 1.
        used = (info["utilization"] as? NSNumber).map { Int((min(max($0.doubleValue, 0), 1) * 100).rounded()) }
    }

    /// Paid extra use is not the plan's limit.
    var isPlan: Bool { type != "overage" }

    var notice: String {
        let limit = switch type {
        case "five_hour": "5-hour Claude limit"
        case "seven_day": "weekly Claude limit"
        case "seven_day_opus": "weekly Opus limit"
        case "seven_day_sonnet": "weekly Sonnet limit"
        default: "Claude limit"
        }
        return "\(used.map { "You have used \($0)% of" } ?? "You are close to") your \(limit). It resets \(Self.when(resets))."
    }

    /// "at 3:00 PM", with the day when it is not today.
    static func when(_ date: Date) -> String {
        let time = "at \(date.formatted(date: .omitted, time: .shortened))"
        return Calendar.current.isDateInToday(date) ? time : "on \(date.formatted(.dateTime.weekday(.wide).day().month())) \(time)"
    }
}
