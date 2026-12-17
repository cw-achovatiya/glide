import Foundation

/// What is switched on right now. The main switch and a pause both turn everything off
/// without changing which modes the user had picked.
struct Power: Equatable {
    var assistant: Bool
    var dictation: Bool
    var main = true
    var pausedUntil: Date?

    func paused(at now: Date = Date()) -> Bool {
        pausedUntil.map { $0 > now } ?? false
    }

    func assistantActive(at now: Date = Date()) -> Bool { assistant && main && !paused(at: now) }
    func dictationActive(at now: Date = Date()) -> Bool { dictation && main && !paused(at: now) }

    /// The one-key switch: off if anything is on, otherwise back to what was on before.
    func toggledAll(at now: Date = Date()) -> Power {
        if assistantActive(at: now) || dictationActive(at: now) {
            return Power(assistant: assistant, dictation: dictation, main: false)
        }
        guard assistant || dictation else { return Power(assistant: true, dictation: true) }
        return Power(assistant: assistant, dictation: dictation)
    }

    static var saved: Power {
        get {
            let d = UserDefaults.standard
            return Power(assistant: Prefs.assistantOn, dictation: Prefs.dictationOn,
                         main: d.object(forKey: "glideOn") as? Bool ?? true,
                         pausedUntil: d.object(forKey: "pausedUntil") as? Date)
        }
        set {
            Prefs.assistantOn = newValue.assistant
            Prefs.dictationOn = newValue.dictation
            UserDefaults.standard.set(newValue.main, forKey: "glideOn")
            UserDefaults.standard.set(newValue.pausedUntil, forKey: "pausedUntil")
        }
    }
}
