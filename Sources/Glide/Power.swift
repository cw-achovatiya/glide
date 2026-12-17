import Foundation

/// What is switched on right now. A pause turns both off until it runs out, without changing the switches.
struct Power: Equatable {
    var assistant: Bool
    var dictation: Bool
    var pausedUntil: Date?

    func paused(at now: Date = Date()) -> Bool {
        pausedUntil.map { $0 > now } ?? false
    }

    func assistantActive(at now: Date = Date()) -> Bool { assistant && !paused(at: now) }
    func dictationActive(at now: Date = Date()) -> Bool { dictation && !paused(at: now) }

    /// The one-key switch: anything on means turn it all off; all off means everything back on.
    func toggledAll(at now: Date = Date()) -> Power {
        let anything = assistantActive(at: now) || dictationActive(at: now)
        if anything { return Power(assistant: false, dictation: false) }
        if paused(at: now), assistant || dictation { return Power(assistant: assistant, dictation: dictation) }
        return Power(assistant: true, dictation: true)
    }

    static var saved: Power {
        get {
            let until = UserDefaults.standard.object(forKey: "pausedUntil") as? Date
            return Power(assistant: Prefs.assistantOn, dictation: Prefs.dictationOn, pausedUntil: until)
        }
        set {
            Prefs.assistantOn = newValue.assistant
            Prefs.dictationOn = newValue.dictation
            UserDefaults.standard.set(newValue.pausedUntil, forKey: "pausedUntil")
        }
    }
}
