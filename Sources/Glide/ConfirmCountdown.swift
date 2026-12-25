import AppKit
import SwiftUI

/// How long a question waits for an answer before it counts as "no".
/// The clock is passed in, so it is tested without waiting.
struct ConfirmCountdown {
    static let duration: TimeInterval = 60
    /// A pointer that has not moved for this long is parked, not a hand on the card.
    static let idleAfter: TimeInterval = 5
    /// One tick never counts for more than this, so a sleeping Mac does not wake to a card that has already said no.
    static let longestTick: TimeInterval = 1

    private(set) var remaining: TimeInterval
    private var last: Date
    private var pointer: CGPoint?
    private var pointerMoved: Date

    init(now: Date, duration: TimeInterval = ConfirmCountdown.duration) {
        remaining = duration
        last = now
        pointerMoved = .distantPast
    }

    var fraction: Double { max(0, min(1, remaining / Self.duration)) }
    var secondsLeft: Int { max(0, Int(remaining.rounded(.up))) }

    /// Moves the clock on. Returns true once time is up, which must act exactly like pressing "no".
    /// While the pointer is moving over the card the user is reading it: the full time is given back.
    mutating func tick(now: Date, pointerInside: Bool, pointer location: CGPoint) -> Bool {
        let step = min(max(0, now.timeIntervalSince(last)), Self.longestTick)
        last = now
        if pointer != location { pointerMoved = now }
        pointer = location
        if pointerInside, now.timeIntervalSince(pointerMoved) < Self.idleAfter {
            remaining = Self.duration
            return false
        }
        remaining -= step
        return remaining <= 0
    }
}

/// What the card's shrinking line reads from.
final class ConfirmCountdownModel: ObservableObject {
    @Published private(set) var fraction = 1.0
    @Published private(set) var secondsLeft = Int(ConfirmCountdown.duration)

    func show(_ countdown: ConfirmCountdown) {
        if fraction != countdown.fraction { fraction = countdown.fraction }
        if secondsLeft != countdown.secondsLeft { secondsLeft = countdown.secondsLeft }
    }
}

/// Says each state once to VoiceOver, never every step.
struct StateAnnouncer {
    private(set) var last: String?

    /// The words to say, or nil when this state was the last one said.
    mutating func next(_ text: String) -> String? {
        guard text != last else { return nil }
        last = text
        return text
    }

    mutating func reset() { last = nil }

    static func post(_ text: String) {
        guard let element = NSApp else { return }
        NSAccessibility.post(element: element, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

extension PillMode {
    /// What VoiceOver says when the bar enters this state; nil for states that are not worth a spoken change.
    var spoken: String? {
        switch self {
        case .listening: return "Listening"
        case .working: return "Glide is working"
        case .paused: return "Glide is paused"
        default: return nil
        }
    }
}
