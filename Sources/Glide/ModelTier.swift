import Foundation

/// Picks the model for one request. Clearly simple one-step requests can go to the fast, cheap model;
/// anything longer, compound or needing thought stays on the model the user picked.
enum ModelTier {
    static let fast = "haiku"
    /// A choice in the picker, not a CLI model: Opus until a plan is set, then Sonnet carries it out.
    static let opusPlan = "opusplan"

    static func cliModel(_ selected: String, planOpen: Bool) -> String {
        guard selected == opusPlan else { return selected }
        return planOpen ? "sonnet" : "opus"
    }

    private static let simpleVerbs: Set<String> = [
        "open", "go", "switch", "scroll", "click", "tap", "play", "pause", "resume", "search", "show", "close",
        "type", "press", "minimise", "minimize", "maximise", "maximize", "mute", "unmute", "launch",
        // Hinglish: kholo (open), band karo (close), chalao (play), dikhao (show).
        "kholo", "band", "chalao", "dikhao",
    ]
    private static let joiners: Set<String> = ["and", "also", "then", "aur", "phir", "plus"]
    private static let thinking: Set<String> = [
        "why", "how", "what", "which", "who", "explain", "compare", "summarise", "summarize", "summary", "write",
        "draft", "reply", "email", "analyse", "analyze", "translate", "research", "find", "kya", "kyun", "kaise",
    ]
    /// Words that carry on from the last task rather than start a new one.
    private static let continuing: Set<String> = [
        "ahead", "continue", "carry", "keep", "proceed", "again", "retry", "yes", "yeah", "yep", "ok", "okay",
        "rest", "finish", "haan", "chalo",
    ]

    /// Whether a request picks up the task before it ("go ahead", "continue", "do the rest").
    static func continues(_ request: String) -> Bool {
        Routines.words(of: request).contains(where: continuing.contains)
    }

    /// The model, and why, without the request's words so the reason can be logged. `earlierTask` is whether
    /// this conversation already had a task; `unfinished` whether the last one ended part way.
    static func decide(request: String, selected: String, provider: Provider, fastEnabled: Bool, running: Bool,
                       earlierTask: Bool = false, unfinished: Bool = false) -> (model: String, reason: String) {
        guard provider == .claude else { return (selected, "provider is \(provider.rawValue)") }
        guard fastEnabled else { return (selected, "fast tier off") }
        guard !running else { return (selected, "follow-up to a running task") }
        // The fast session does not know the task, so it must not be the one to carry it on.
        guard !unfinished else { return (selected, "follows an unfinished task") }
        if earlierTask, continues(request) { return (selected, "carries on the last task") }
        let words = Routines.words(of: request)
        guard !words.isEmpty, words.count <= 12 else { return (selected, "\(words.count) words") }
        let text = spokenText(request, limit: 1000).lowercased()
        if text.contains("?") || words.contains(where: thinking.contains) { return (selected, "needs thought") }
        if words.contains(where: joiners.contains) || text.contains("after that") || text.contains(";") {
            return (selected, "more than one instruction")
        }
        if countsItems(words) { return (selected, "counts items") }
        guard words.contains(where: simpleVerbs.contains) else { return (selected, "no simple verb") }
        return (fast, "simple request")
    }

    /// `decide`, logged.
    static func choose(request: String, selected: String, provider: Provider, fastEnabled: Bool, running: Bool,
                       earlierTask: Bool, unfinished: Bool) -> String {
        let (model, reason) = decide(request: request, selected: selected, provider: provider, fastEnabled: fastEnabled,
                                     running: running, earlierTask: earlierTask, unfinished: unfinished)
        VoiceLog.add("Model: \(model) (\(reason))")
        return model
    }

    /// A number followed by more words ("find 25 people", "scroll 3 times"); "tab 2" or a port at the end is fine.
    private static func countsItems(_ words: [String]) -> Bool {
        zip(words, words.dropFirst()).contains { Int($0) != nil && Int($1) == nil }
    }

    /// A final reply that says the task was not done, so the selected model should try it. Only its first sentence
    /// counts: "Replied to 3 mails. I couldn't find any others." is a finished task.
    static func gaveUp(_ reply: String) -> Bool {
        let text = reply.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        let end = text.range(of: #"[.!?]\s|\n"#, options: .regularExpression)?.lowerBound ?? text.endIndex
        let first = text[..<end]
        let phrases = ["i couldn't", "i could not", "i can't", "i cannot", "i was unable", "i'm unable", "i am unable",
                       "i wasn't able", "i was not able", "i'm not able", "i am not able"]
        return first.hasPrefix("unable to") || phrases.contains { first.contains($0) }
    }
}
