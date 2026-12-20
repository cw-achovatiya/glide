import Foundation

/// Timing and decisions for the bar's small motions. Pure, so the rules can be tested without a screen.
enum PillMotion {
    static let stepFade = 0.14
    static let spinnerRamp = 0.5
    static let spinnerPeriod = 1.2
    static let ringClose = 0.22
    static let checkDraw = 0.20
    /// Reduce Motion: the check shows at once and stays this long, so it can still be seen.
    static let reducedHold = 0.2

    /// Turns the spinner has made `elapsed` seconds after it started: from rest, full speed after the ramp.
    static func spinnerTurns(elapsed: Double) -> Double {
        let t = max(0, elapsed)
        let seconds = t < spinnerRamp ? t * t / (2 * spinnerRamp) : t - spinnerRamp / 2
        return seconds / spinnerPeriod
    }

    /// How long the bar waits on the "done" check before its usual ending.
    static func doneDuration(reduceMotion: Bool) -> Double {
        reduceMotion ? reducedHold : ringClose + checkDraw
    }

    /// Only a working step fades. Listening text changes word by word, and a question's text must change at once.
    static func fadesStep(mode: PillMode, confirmOpen: Bool, reduceMotion: Bool) -> Bool {
        mode == .working && !confirmOpen && !reduceMotion
    }
}

/// The "done" moment at the end of a task: one at a time, and a newer state cancels a pending one.
struct DoneMoment {
    private var token = 0
    private(set) var pending = false

    mutating func begin() -> Int {
        token += 1
        pending = true
        return token
    }

    /// True once for the current moment; a cancelled or older one gets false.
    mutating func complete(_ mine: Int) -> Bool {
        guard pending, mine == token else { return false }
        pending = false
        return true
    }

    /// A newer state takes over. True when the pending ending must still run first, so the answer is not lost: speech,
    /// a notice or the resting bar come right after a task ends. A new task, the user's own input or hiding drop it.
    @discardableResult
    mutating func cancel(by mode: PillMode? = nil) -> Bool {
        defer { pending = false }
        guard pending, let mode else { return false }
        return [.speaking, .flash, .resting].contains(mode)
    }

    /// A notice that comes during the done moment goes on its own line under the answer, so neither is lost.
    static func withNotice(_ answer: String, _ notice: String?) -> String {
        guard let notice, !notice.isEmpty else { return answer }
        return answer.isEmpty ? notice : answer + "\n" + notice
    }

    /// Only a task that really succeeded, from a bar that is showing it working with nothing open on it, and whose
    /// ending only hides the bar: an answer, card or question is shown at once, never after the animation.
    static func eligible(mode: PillMode, shown: Bool, paused: Bool, confirmOpen: Bool, cancelled: Bool, isQuestion: Bool, showsContent: Bool) -> Bool {
        mode == .working && shown && !paused && !confirmOpen && !cancelled && !isQuestion && !showsContent
    }
}

/// When the waveform may stop redrawing: the level has been silent for a while, so it holds a flat line.
struct WaveformPace {
    static let quietLevel: CGFloat = 0.02
    static let quietAfter = 1.0
    private var quietSince: Double?

    /// True once the level has stayed below `quietLevel` for `quietAfter` seconds; any louder frame starts over.
    mutating func isQuiet(level: CGFloat, now: Double) -> Bool {
        guard level < Self.quietLevel else {
            quietSince = nil
            return false
        }
        let since = quietSince ?? now
        quietSince = since
        return now - since >= Self.quietAfter
    }

    mutating func reset() { quietSince = nil }
}
