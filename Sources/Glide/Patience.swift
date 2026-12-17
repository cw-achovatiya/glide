import Foundation

/// How long a task may run before Glide is told to wrap up, and before it is stopped and asks the user.
/// Time spent waiting for the user's answer to a confirmation does not count.
final class Patience {
    private let lock = NSLock()
    private let shortNudge: TimeInterval
    private let shortGiveUp: TimeInterval
    private var long = false
    private var nudgeAfter: TimeInterval { long ? 3000 : shortNudge }
    private var giveUpAfter: TimeInterval { long ? 3600 : shortGiveUp }
    private let now: () -> Date
    private var startedAt: Date?
    private var pausedAt: Date?
    private var paused: TimeInterval = 0
    private var nudged = false

    init(nudgeAfter: TimeInterval = 90, giveUpAfter: TimeInterval = 180, now: @escaping () -> Date = Date.init) {
        shortNudge = nudgeAfter
        shortGiveUp = giveUpAfter
        self.now = now
    }

    /// A new task, or new direction from the user for the running one. `long` is for Complex mode.
    func start(long: Bool = false) {
        lock.withLock {
            self.long = long
            startedAt = now()
            pausedAt = nil
            paused = 0
            nudged = false
        }
    }

    func end() {
        lock.withLock { startedAt = nil }
    }

    func pause() {
        lock.withLock { if pausedAt == nil { pausedAt = now() } }
    }

    func resume() {
        lock.withLock {
            if let p = pausedAt { paused += now().timeIntervalSince(p) }
            pausedAt = nil
        }
    }

    private var spent: TimeInterval {
        guard let startedAt else { return 0 }
        return (pausedAt ?? now()).timeIntervalSince(startedAt) - paused
    }

    var shouldGiveUp: Bool {
        lock.withLock { startedAt != nil && pausedAt == nil && spent >= giveUpAfter }
    }

    /// The wrap-up message for the agent, handed out once per task.
    func takeNudge() -> String? {
        lock.withLock {
            guard startedAt != nil, !nudged, spent >= nudgeAfter else { return nil }
            nudged = true
            return "[From Glide, not the user's screen] This task has been running for \(Int(spent)) seconds. If it is nearly done, finish it now. Otherwise stop working and make your final message one short question to the user: what is blocking you and what you need from them."
        }
    }
}
