import Foundation

/// Picks the model for one request. Clearly simple one-step requests can go to the fast, cheap model;
/// anything longer, compound or needing thought stays on the model the user picked.
enum ModelTier {
    static let fast = "haiku"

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

    /// The model, and why, without the request's words so the reason can be logged.
    static func decide(request: String, complex: Bool, selected: String, provider: Provider, fastEnabled: Bool,
                       running: Bool) -> (model: String, reason: String) {
        if complex { return (ComplexMode.model, "complex mode") }
        guard provider == .claude else { return (selected, "provider is \(provider.rawValue)") }
        guard fastEnabled else { return (selected, "fast tier off") }
        guard !running else { return (selected, "follow-up to a running task") }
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
    static func choose(request: String, complex: Bool, selected: String, provider: Provider, fastEnabled: Bool,
                       running: Bool) -> String {
        let (model, reason) = decide(request: request, complex: complex, selected: selected, provider: provider,
                                     fastEnabled: fastEnabled, running: running)
        VoiceLog.add("Model: \(model) (\(reason))")
        return model
    }

    /// A number followed by more words ("find 25 people", "scroll 3 times"); "tab 2" or a port at the end is fine.
    private static func countsItems(_ words: [String]) -> Bool {
        zip(words, words.dropFirst()).contains { Int($0) != nil && Int($1) == nil }
    }

    /// A final reply that says the task was not done, so the selected model should try it.
    static func gaveUp(_ reply: String) -> Bool {
        let text = reply.lowercased().replacingOccurrences(of: "’", with: "'")
        let phrases = ["i couldn't", "i could not", "i can't", "i cannot", "i was unable", "i'm unable", "i am unable",
                       "i wasn't able", "i was not able", "i'm not able", "i am not able", "unable to"]
        return phrases.contains { text.contains($0) }
    }
}
