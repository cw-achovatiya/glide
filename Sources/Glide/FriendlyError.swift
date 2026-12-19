import Foundation

/// Plain sentences for the CLI failures people actually hit, so they know what to do next.
enum FriendlyError {
    static let update = "Your Claude Code is too old for Glide. Update it from Chat, or run claude update in Terminal"
    static let signedOut = "Claude isn't signed in. Sign in from Chat, or run claude in Terminal and type /login"
    static let offline = "No internet connection"

    /// The button that fixes a failure shown in Chat.
    enum Fix: Equatable {
        case signIn, update, changeModel, tryAgain
    }

    /// Read from the sentence `known` wrote, which is what Chat keeps.
    static func fix(for message: String) -> Fix {
        if message == signedOut { return .signIn }
        if message == update { return .update }
        if message.hasPrefix("You've hit your Claude usage limit") || message.hasPrefix("This Claude plan doesn't include") { return .changeModel }
        return .tryAgain
    }

    /// The plain sentence, or the CLI's own text trimmed when it is not a known failure.
    static func message(for cliText: String) -> String {
        known(cliText) ?? cliText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Nil when the text is not one of the known failures.
    static func known(_ cliText: String) -> String? {
        let text = cliText.lowercased()
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        if text.contains("unknown option") { return update }
        if has(#"not logged in|\b401\b|invalid api key|authentication_error|token (has )?expired|/login"#) {
            return signedOut
        }
        if has(#"usage limit|\b429\b|rate.?limit|overloaded|\b529\b|limit reached|hit your limit"#) {
            let when = resetTime(cliText).map { "at \($0)" } ?? "later"
            return "You've hit your Claude usage limit for now. It resets \(when); try again then, or pick another model in Chat"
        }
        if has(#"model.{0,80}(not available|not found|does not exist|may not exist|not have access|not_found_error)|issue with the selected model"#) {
            return "This Claude plan doesn't include that model. Pick another model in Chat"
        }
        if has(#"enotfound|econnrefused|econnreset|etimedout|getaddrinfo|network|unable to connect|connection error|fetch failed|offline"#) {
            return offline
        }
        return nil
    }

    /// A failure that usually goes away on its own: a server error, an overloaded API or a dropped connection.
    /// A usage limit is not one: it lasts for hours.
    static func transient(_ cliText: String) -> Bool {
        let text = cliText.lowercased()
        if text.range(of: #"usage limit|limit reached|hit your limit|\b429\b"#, options: .regularExpression) != nil { return false }
        return text.range(of: #"overloaded|\b5(00|02|03|04|29)\b|internal server error|api error|econnreset|etimedout|socket hang up|timed? ?out|connection error|fetch failed"#,
                          options: .regularExpression) != nil
    }

    /// "resets 3pm (Europe/London)" and the like, as the CLI wrote it.
    private static func resetTime(_ text: String) -> String? {
        guard let range = text.range(of: #"resets?( at)? [^·|\n.]{1,40}"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let words = text[range].split(separator: " ").drop { $0.lowercased().hasPrefix("reset") || $0.lowercased() == "at" }
        let time = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return time.isEmpty ? nil : time
    }
}
