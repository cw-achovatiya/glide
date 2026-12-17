import Foundation

/// Requests heard while Glide was busy with something else, run in order once it is free.
struct TaskQueue {
    private(set) var waiting: [String] = []

    var count: Int { waiting.count }

    mutating func add(_ request: String) {
        guard waiting.count < 10 else { return }
        waiting.append(request)
    }

    /// What to run now that a task has ended with this message. A task that ended by asking the user
    /// something is not over yet, so nothing else starts on top of it.
    mutating func next(after message: String) -> String? {
        guard !waiting.isEmpty, !message.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") else { return nil }
        return waiting.removeFirst()
    }

    mutating func clear() { waiting = [] }
}

/// The reply to "what are you doing?", made from what Glide already knows so it needs no model and no pause.
func statusReply(task: String, step: String?, seconds: Int, queued: Int) -> String {
    var lines = ["Working on: \(spokenText(task))"]
    if let step, !step.isEmpty { lines.append("Right now: \(step)") }
    lines.append(seconds < 60 ? "\(seconds) seconds so far" : "\(seconds / 60) min \(seconds % 60) s so far")
    if queued > 0 { lines.append(queued == 1 ? "1 more request waiting" : "\(queued) more requests waiting") }
    return lines.joined(separator: "\n")
}

/// A request as the user said it, without the marker that records how it arrived.
func spokenText(_ request: String, limit: Int = 120) -> String {
    let text = request.replacingOccurrences(of: #"^\((spoken|heard hands-free)\)\s*"#, with: "", options: .regularExpression)
    return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
}
