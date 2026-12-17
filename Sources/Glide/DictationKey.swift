import AppKit

/// The key held to dictate. Modifier keys are told apart by side, so Right Option leaves Left Option alone.
enum DictationKey: String, CaseIterable, Identifiable {
    case rightOption, rightCommand, rightControl, rightShift, fn

    var id: String { rawValue }

    var name: String {
        switch self {
        case .rightOption: return "Right Option ⌥"
        case .rightCommand: return "Right Command ⌘"
        case .rightControl: return "Right Control ⌃"
        case .rightShift: return "Right Shift ⇧"
        case .fn: return "Fn 🌐"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption: return 61
        case .rightCommand: return 54
        case .rightControl: return 62
        case .rightShift: return 60
        case .fn: return 63
        }
    }

    /// The bit that is set while this particular key is down (the device-dependent masks from IOLLEvent.h).
    var mask: UInt {
        switch self {
        case .rightOption: return 0x40
        case .rightCommand: return 0x10
        case .rightControl: return 0x2000
        case .rightShift: return 0x04
        case .fn: return NSEvent.ModifierFlags.function.rawValue
        }
    }
}

/// Hold to dictate, double-tap to keep dictating, press again to finish. Pure, so the timing rules can be tested.
struct DictationPress {
    enum Action: Equatable {
        case none
        /// Open the microphone.
        case begin
        /// Dictation stays on without the key being held.
        case lock
        /// Stop and only copy what was said.
        case keep
        /// Stop and use what was said.
        case finish
        /// Stop and throw away what was heard.
        case cancel
        /// A short tap: keep recording for `doubleTap` seconds in case a second one comes, then call `tapExpired`.
        case waitForSecondTap
    }

    private enum State: Equatable {
        case idle, held(since: TimeInterval), tapped, locked
    }

    static let shortest: TimeInterval = 0.3
    static let doubleTap: TimeInterval = 0.4

    private var state = State.idle

    var active: Bool { state != .idle }
    var locked: Bool { state == .locked }

    mutating func down(at t: TimeInterval) -> Action {
        switch state {
        case .idle:
            state = .held(since: t)
            return .begin
        case .tapped:
            state = .locked
            return .lock
        case .locked:
            state = .idle
            return .finish
        case .held:
            return .none
        }
    }

    mutating func up(at t: TimeInterval) -> Action {
        guard case .held(let since) = state else { return .none }
        if t - since < Self.shortest {
            state = .tapped
            return .waitForSecondTap
        }
        state = .idle
        return .finish
    }

    mutating func tapExpired() -> Action {
        guard state == .tapped else { return .none }
        state = .idle
        return .cancel
    }

    /// Another key went down. While the key is held that means it is being used as a modifier (Option+E for é).
    mutating func otherKey(escape: Bool) -> Action {
        switch state {
        case .idle: return .none
        case .locked where !escape: return .none
        case .locked:
            state = .idle
            return .keep
        default:
            state = .idle
            return .cancel
        }
    }

    mutating func reset() { state = .idle }
}
