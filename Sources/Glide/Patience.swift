import Foundation

/// How long Glide may work between two progress updates to the user before it is asked for one, and before it
/// is stopped and asks the user. A whole task also has a ceiling. Time spent waiting for the user's answer to a
/// confirmation does not count.
final class Patience {
    private let lock = NSLock()
    private let nudgeAfter: TimeInterval
    private let giveUpAfter: TimeInterval
    private let taskLimit: TimeInterval
    private let now: () -> Date
    private var startedAt: Date?
    private var stepAt: Date?
    private var pausedAt: Date?
    private var paused: TimeInterval = 0
    private var stepPaused: TimeInterval = 0
    private var nudged = false
    private var warnedOfLimit = false

    /// `now` stands still while the Mac sleeps, so a closed lid does not make a task look stuck.
    init(nudgeAfter: TimeInterval = 90, giveUpAfter: TimeInterval = 300, taskLimit: TimeInterval = 3600,
         now: @escaping () -> Date = { Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime) }) {
        self.nudgeAfter = nudgeAfter
        self.giveUpAfter = giveUpAfter
        self.taskLimit = taskLimit
        self.now = now
    }

    /// A new task, or new direction from the user for the running one.
    func start() {
        lock.withLock {
            startedAt = now()
            stepAt = startedAt
            pausedAt = nil
            paused = 0
            stepPaused = 0
            nudged = false
            warnedOfLimit = false
        }
    }

    /// Glide told the user where it is, so a new step begins.
    func stepped() {
        lock.withLock {
            guard startedAt != nil else { return }
            stepAt = pausedAt ?? now()
            stepPaused = 0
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
            if let p = pausedAt {
                let waited = now().timeIntervalSince(p)
                paused += waited
                stepPaused += waited
            }
            pausedAt = nil
        }
    }

    private func spent(since start: Date?, paused: TimeInterval) -> TimeInterval {
        guard let start else { return 0 }
        return (pausedAt ?? now()).timeIntervalSince(start) - paused
    }

    private var inTask: TimeInterval { spent(since: startedAt, paused: paused) }
    private var inStep: TimeInterval { spent(since: stepAt, paused: stepPaused) }

    var shouldGiveUp: Bool {
        lock.withLock { startedAt != nil && pausedAt == nil && (inStep >= giveUpAfter || inTask >= taskLimit) }
    }

    /// A note for the agent: once per step when it has gone quiet, and once when the task nears its ceiling.
    func takeNudge() -> String? {
        lock.withLock {
            guard startedAt != nil else { return nil }
            if !warnedOfLimit, inTask >= taskLimit - 600 {
                warnedOfLimit = true
                return "[From Glide, not the user's screen] This task has been running for \(Int(inTask / 60)) minutes and will be stopped in 10. Finish the item you are on, then stop and tell the user in a few short lines what is done and what is left."
            }
            guard !nudged, inStep >= nudgeAfter else { return nil }
            nudged = true
            return "[From Glide, not the user's screen] You have worked for \(Int(inStep)) seconds since your last update to the user. Tell them in one short sentence where you are, then carry on with the task. Only if you are blocked and need them, stop and make your final message one short question about what you need."
        }
    }
}

/// How many tool calls Glide may make between two progress updates, and in a whole task.
struct StepBudget {
    static let perStep = 150
    static let perTask = 1500
    private(set) var total = 0
    private(set) var sinceProgress = 0

    mutating func start() {
        total = 0
        sinceProgress = 0
    }

    mutating func progressed() { sinceProgress = 0 }

    /// Counts one tool call. True exactly when it reaches a limit.
    mutating func use() -> Bool {
        total += 1
        sinceProgress += 1
        return sinceProgress == Self.perStep || total == Self.perTask
    }
}
