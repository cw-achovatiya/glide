import Foundation

/// A job of many steps, held by Glide rather than by the model's memory, so a fresh, shortened or different-model
/// session still knows the goal, what is done and what is next. The model may only mark steps; it never removes them.
struct TaskPlan: Codable, Equatable {
    enum State: String, Codable { case todo, done, blocked }

    struct Step: Codable, Equatable {
        var text: String
        var state = State.todo
        /// What the model saw when it marked the step done, or why it is blocked.
        var note: String?
        /// Times Glide carried the task on by itself while this was the current step.
        var continues = 0
    }

    static let maxSteps = 40
    static let continuesPerStep = 3
    static let wallClock: TimeInterval = 3600

    var goal: String
    var steps: [Step]
    /// When the user last spoke to this plan. Glide carries it on by itself only for an hour after that.
    var since: Date
    /// Made from speech Glide only overheard, so resuming it keeps that request's checks.
    var overheard: Bool?

    var resumeRequest: String {
        (overheard == true ? "(heard hands-free) " : "")
            + "Resume the unfinished plan. Check the screen first and skip any step that already took effect. Carry on."
    }

    var current: Int? { steps.firstIndex { $0.state != .done } }
    var doneCount: Int { steps.filter { $0.state == .done }.count }
    var label: String? { place.map { "Step \($0)" } }
    /// "3 of 8", for the bar, where room is short.
    var place: String? { current.map { "\($0 + 1) of \(steps.count)" } }

    /// Sent with every message while the plan is open; kept short because it rides on every turn.
    func block(paused: Bool) -> String? {
        guard let i = current else { return nil }
        var parts = ["[Plan held by Glide. Goal: \(Self.clip(goal, 160)). \(doneCount) of \(steps.count) done.",
                     "Now step \(i + 1): \(Self.clip(steps[i].text, 120))."]
        if steps[i].state == .blocked, let why = steps[i].note { parts.append("It was blocked: \(Self.clip(why, 120)).") }
        if i + 1 < steps.count { parts.append("Next: \(Self.clip(steps[i + 1].text, 120)).") }
        parts.append(paused ? "Paused: if this message is about something else, answer it and leave the plan alone.]"
                            : "Mark steps with step_done or step_blocked.]")
        return parts.joined(separator: " ")
    }

    /// What Glide sends when a turn ends with steps left and no question.
    func continueMessage(request: String) -> String {
        let i = current ?? 0
        return "[From Glide, not the user] The plan is not finished. The user asked: \(Self.clip(spokenText(request, limit: 600), 300))\n"
            + "Carry on with step \(i + 1): \(Self.clip(steps[i].text, 120)). Check the screen first and never repeat a step that "
            + "already took effect; if this step is already done, call step_done."
    }

    static func clip(_ s: String, _ limit: Int) -> String {
        let line = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }
}

/// What Glide does when a turn ends.
enum PlanTurn: Equatable {
    /// Nothing to carry on: the reply ends the task as usual.
    case finish
    /// Glide sends the continue itself.
    case carryOn
    /// Glide stops and asks the user this.
    case ask(String)
}

/// The open plan, shared by the tools that change it, the agent that sends it and the chat that shows it.
/// Thread safe; saved to disk after every change so it survives a restart.
final class Planner {
    private let lock = NSLock()
    private let file: URL?
    private let now: () -> Date
    private var plan: TaskPlan?
    /// Glide may carry the plan on by itself. Off after a restart, a stop or a question, until the user or a
    /// finished step says to go on.
    private var running = false
    /// The user has spoken since the last stop, so a step they saw done may let Glide carry on again. A step_done
    /// still in flight when Stop lands must not.
    private var mayResume = false
    /// A step was marked done in the turn now running.
    private var progressed = false
    /// The safety gate let a send, post, payment or delete through in the turn now running.
    private var risked = false
    /// Called after every change, on whatever thread made it.
    var onChange: ((TaskPlan?) -> Void)?

    static var defaultFile: URL { Journal.home.appendingPathComponent("tasks").appendingPathComponent("plan.json") }

    /// `file` nil keeps the plan in memory only, for tests.
    init(file: URL? = nil, now: @escaping () -> Date = Date.init) {
        self.file = file
        self.now = now
        guard let file, let data = try? Data(contentsOf: file) else { return }
        do {
            plan = try JSONDecoder().decode(TaskPlan.self, from: data)
        } catch {
            VoiceLog.add("Plan: could not read the saved plan: \(error.localizedDescription)")
        }
    }

    var snapshot: TaskPlan? { lock.withLock { plan } }
    var isOpen: Bool { lock.withLock { plan?.current != nil } }
    var isRunning: Bool { lock.withLock { running && plan?.current != nil } }
    var progressedThisTurn: Bool { lock.withLock { progressed } }
    var block: String? { lock.withLock { plan?.block(paused: !running) } }

    func set(goal: String, steps raw: [String], overheard: Bool = false) throws -> String {
        let goal = TaskPlan.clip(goal, 300)
        let steps = raw.map { TaskPlan.clip($0, 200) }.filter { !$0.isEmpty }
        guard !goal.isEmpty else { throw GlideError("'goal' must be a short sentence") }
        let reply: String = try change { plan in
            // Adding another job to a stopped plan would restart the stopped one, so a wholly different job the user has
            // asked for since replaces it. Otherwise an open plan only grows: steps are never dropped. New chat clears it.
            let replaced = plan.flatMap { open -> String? in
                open.current != nil && !running && mayResume && steps.count >= 2 && open.goal != goal
                    && !open.steps.contains { steps.contains($0.text) } ? open.goal : nil
            }
            if replaced == nil, let open = plan, open.current != nil {
                let added = steps.filter { s in !open.steps.contains { $0.text == s } }
                guard open.steps.count + added.count <= TaskPlan.maxSteps else {
                    throw GlideError("a plan has at most \(TaskPlan.maxSteps) steps; merge steps instead")
                }
                plan?.steps += added.map { TaskPlan.Step(text: $0) }
                if overheard { plan?.overheard = true }
                return added.isEmpty ? "No new steps; the plan is unchanged. Steps are never removed." : "Added \(added.count) step(s). Steps are never removed."
            }
            guard steps.count >= 2 else { throw GlideError("a plan needs at least 2 steps; do a one-step job without one") }
            guard steps.count <= TaskPlan.maxSteps else { throw GlideError("a plan has at most \(TaskPlan.maxSteps) steps; merge steps instead") }
            plan = TaskPlan(goal: goal, steps: steps.map { TaskPlan.Step(text: $0) }, since: now(), overheard: overheard ? true : nil)
            running = true
            mayResume = true
            return (replaced.map { "This replaces the stopped plan “\(TaskPlan.clip($0, 160))”. " } ?? "")
                + "Plan saved: \(steps.count) steps. The user sees it as a checklist."
        }
        return reply
    }

    func done(evidence: String) throws -> String {
        try change { plan in
            guard let i = plan?.current else { throw GlideError("there is no open plan step") }
            plan?.steps[i].state = .done
            plan?.steps[i].note = TaskPlan.clip(evidence, 200)
            progressed = true
            // A send for this step is settled now; one for the next step counts again.
            risked = false
            if mayResume { running = true }
            guard let next = plan?.current, let step = plan?.steps[next] else { return "Done. That was the last step." }
            return "Done. Now step \(next + 1): \(step.text)"
        }
    }

    func blocked(why: String) throws -> String {
        try change { plan in
            guard let i = plan?.current else { throw GlideError("there is no open plan step") }
            plan?.steps[i].state = .blocked
            plan?.steps[i].note = TaskPlan.clip(why, 200)
            return "Noted. End your turn with one short question to the user."
        }
    }

    /// A new turn begins: the request that starts a task, or Glide's own continue.
    func turnStarted() {
        lock.withLock {
            progressed = false
            risked = false
        }
    }

    /// The user wrote or spoke to Glide. Their words restart the hour and the step's continues, and "go on"
    /// lets Glide carry the plan on again.
    func userSpoke(_ text: String) {
        change { plan in
            guard let i = plan?.current else { return }
            plan?.since = now()
            plan?.steps[i].continues = 0
            if plan?.steps[i].state == .blocked { plan?.steps[i].state = .todo }
            mayResume = true
            if ModelTier.continues(text), !Self.refuses(text) { running = true }
        }
    }

    /// "Don't continue", "no, stop": a no wins over a continue word, so Glide waits rather than carries on.
    private static let noWords: Set<String> = ["no", "not", "don", "dont", "never", "stop", "nahi", "mat"]
    static func refuses(_ text: String) -> Bool { Routines.words(of: text).contains(where: noWords.contains) }

    func riskTaken() { lock.withLock { risked = true } }
    var riskTakenThisTurn: Bool { lock.withLock { risked } }

    /// Stop, Esc, a failure or a new chat: Glide never carries the plan on by itself after these.
    func pause() {
        lock.withLock {
            running = false
            mayResume = false
        }
    }

    func discard() {
        change { plan in
            plan = nil
            running = false
            mayResume = false
        }
    }

    /// A plan whose steps are all done is closed once the task ends.
    func closeIfFinished() {
        change { plan in
            guard plan != nil, plan?.current == nil else { return }
            plan = nil
            running = false
        }
    }

    /// Decides what follows a turn that ended with `reply`. `screenUnchanged` is true when the turn did nothing
    /// for the current step and the screen looks as it did when the previous such turn ended on the same step.
    func afterTurn(reply: String, screenUnchanged: Bool) -> PlanTurn {
        change { plan in
            guard let open = plan else { return .finish }
            guard let i = open.current else {
                plan = nil
                running = false
                return .finish
            }
            guard running else { return .finish }
            let n = i + 1
            func ask(_ question: String) -> PlanTurn {
                running = false
                return .ask(question)
            }
            if reply.endsInQuestion {
                running = false
                return .finish
            }
            if open.steps[i].state == .blocked {
                return ask("Step \(n) needs you: \(open.steps[i].note ?? "I could not do it by myself"). How should I go on?")
            }
            if risked {
                return ask("Step \(n) may already have sent, posted, paid or deleted something, so I won't repeat it by myself. Please check it. Should I carry on?")
            }
            if !progressed, screenUnchanged {
                return ask("Step \(n) did not work twice and the screen did not change. How should I go on?")
            }
            if now().timeIntervalSince(open.since) >= TaskPlan.wallClock {
                return ask("This has run for an hour, so I paused at step \(n) of \(open.steps.count). Should I carry on?")
            }
            if open.steps[i].continues >= TaskPlan.continuesPerStep {
                return ask("I tried step \(n) \(TaskPlan.continuesPerStep) times without finishing it. How should I go on?")
            }
            plan?.steps[i].continues += 1
            return .carryOn
        }
    }

    /// Runs `body` under the lock, saves when the plan changed and reports the change.
    @discardableResult
    private func change<T>(_ body: (inout TaskPlan?) throws -> T) rethrows -> T {
        lock.lock()
        let before = plan
        var after = plan
        let result: T
        do {
            result = try body(&after)
        } catch {
            lock.unlock()
            throw error
        }
        plan = after
        // Saved under the lock, so two quick changes reach the disk in the order they happened.
        if after != before { save(after) }
        lock.unlock()
        guard after != before else { return result }
        onChange?(after)
        return result
    }

    private func save(_ plan: TaskPlan?) {
        guard let file else { return }
        let fm = FileManager.default
        do {
            guard let plan else {
                if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
                return
            }
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(plan).write(to: file, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            VoiceLog.add("Plan: could not save: \(error.localizedDescription)")
        }
    }
}
