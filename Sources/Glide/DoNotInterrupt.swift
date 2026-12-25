import Foundation

/// "Don't interrupt": while a task runs, the user's own clicks, keys and scrolls no longer pause Glide, and hands-free
/// hears nothing but stop words and the switch itself. Esc, questions before a send, pay or delete, and every other
/// check work as always. Switched on before a task, it waits for one; it ends with the task.
struct DoNotInterrupt: Equatable {
    var on = false

    /// Whether the user touching the Mac pauses the task.
    func pausesOnTouch(working: Bool) -> Bool { !(on && working) }

    enum Heard: Equatable {
        /// Handle it as usual.
        case usual
        case stop
        case turnOff
        /// Not queued, not judged, not acted on.
        case ignore
    }

    /// What hands-free does with an utterance.
    func heard(_ utterance: String, working: Bool) -> Heard {
        guard on, working else { return .usual }
        if Self.command(utterance) == false { return .turnOff }
        return Self.isStop(utterance) ? .stop : .ignore
    }

    private static func phrase(_ text: String) -> String { Routines.words(of: text).joined(separator: " ") }

    private static let onPhrases: Set<String> = [
        "don t interrupt", "dont interrupt", "do not interrupt", "don t interrupt me", "do not interrupt me", "dont interrupt me",
    ]
    private static let offPhrases: Set<String> = [
        "you can be interrupted", "you can interrupt", "interruptions are ok", "interruptions are okay", "allow interruptions",
    ]
    private static let stopPhrases: Set<String> = [
        "stop", "stop it", "stop now", "stop glide", "stop the task", "cancel", "cancel it", "ruko", "ruk jao", "bas", "band karo",
    ]

    /// True for "don't interrupt", false for "you can be interrupted", nil for anything else.
    static func command(_ text: String) -> Bool? {
        let said = phrase(text)
        if onPhrases.contains(said) { return true }
        return offPhrases.contains(said) ? false : nil
    }

    /// Also in the language chosen in Settings.
    static func isStop(_ text: String, language: String = Prefs.language) -> Bool {
        let said = phrase(text)
        return stopPhrases.contains(said) || SpokenWords.isStop(said, language: language)
    }
}
