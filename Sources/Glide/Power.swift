import Foundation
import IOKit.pwr_mgt

/// Keeps the Mac and its display awake while a task runs, so a long job is not cut off by sleep and Glide can still
/// see the screen. Held only between `set(true)` and `set(false)`; macOS drops it if Glide quits.
final class KeepAwake {
    private let take: () -> IOPMAssertionID?
    private let give: (IOPMAssertionID) -> Void
    private var held: IOPMAssertionID?

    init(take: @escaping () -> IOPMAssertionID? = KeepAwake.assert, give: @escaping (IOPMAssertionID) -> Void = { IOPMAssertionRelease($0) }) {
        self.take = take
        self.give = give
    }

    var isHeld: Bool { held != nil }

    /// Awake while a task runs, but not while it waits on the user: a question left open, or a pause, must not stop
    /// the screen locking when they walk away.
    static func wanted(working: Bool, asking: Bool, paused: Bool) -> Bool { working && !asking && !paused }

    func set(_ on: Bool) {
        if on, held == nil { held = take() }
        if !on, let id = held {
            give(id)
            held = nil
        }
    }

    private static func assert() -> IOPMAssertionID? {
        var id = IOPMAssertionID(0)
        let made = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                               IOPMAssertionLevel(kIOPMAssertionLevelOn), "Glide is doing a task" as CFString, &id)
        return made == kIOReturnSuccess ? id : nil
    }
}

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
