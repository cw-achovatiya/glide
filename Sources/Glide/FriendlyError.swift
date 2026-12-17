import Foundation

/// Plain sentences for the CLI failures people actually hit, so they know what to do next.
enum FriendlyError {
    static let update = "Your Claude Code is too old for Glide. Open Terminal and run: claude update"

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
            return "Claude isn't signed in. Open Terminal, run claude, then sign in with /login"
        }
        if has(#"usage limit|\b429\b|rate.?limit|overloaded|\b529\b|limit reached|hit your limit"#) {
            let when = resetTime(cliText).map { "at \($0)" } ?? "later"
            return "You've hit your Claude usage limit for now. It resets \(when); try again then, or pick another model in Settings > Brain"
        }
        if has(#"model.{0,80}(not available|not found|does not exist|may not exist|not have access|not_found_error)|issue with the selected model"#) {
            return "This Claude plan doesn't include that model. Pick another in Settings > Brain"
        }
        if has(#"enotfound|econnrefused|econnreset|etimedout|getaddrinfo|network|unable to connect|connection error|fetch failed|offline"#) {
            return "No internet connection"
        }
        return nil
    }

    /// "resets 3pm (Europe/London)" and the like, as the CLI wrote it.
    private static func resetTime(_ text: String) -> String? {
        guard let range = text.range(of: #"resets?( at)? [^·|\n.]{1,40}"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let words = text[range].split(separator: " ").drop { $0.lowercased().hasPrefix("reset") || $0.lowercased() == "at" }
        let time = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return time.isEmpty ? nil : time
    }
}
