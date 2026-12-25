import Foundation

/// Requests heard while Glide was busy with something else, run in order once it is free.
struct TaskQueue {
    /// Known by its id, so removing one from the list on screen cannot hit another after the queue has moved on.
    struct Item: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }

    static let limit = 10
    private(set) var waiting: [Item] = []

    var count: Int { waiting.count }

    /// False when too many are waiting already: the request was not taken, and the user must be told.
    @discardableResult
    mutating func add(_ request: String) -> Bool {
        guard waiting.count < Self.limit else { return false }
        waiting.append(Item(text: request))
        return true
    }

    mutating func remove(_ id: Item.ID) { waiting.removeAll { $0.id == id } }

    /// What to run now that a task has ended with this message. A task that ended by asking the user
    /// something is not over yet, so nothing else starts on top of it.
    mutating func next(after message: String) -> String? {
        guard !waiting.isEmpty, !message.endsInQuestion else { return nil }
        return waiting.removeFirst().text
    }

    mutating func clear() { waiting = [] }
}

extension String {
    /// Chinese and Japanese use "？", Arabic, Persian and Urdu "؟".
    var endsInQuestion: Bool {
        last { !$0.isWhitespace }.map { "?？؟".contains($0) } ?? false
    }
}

/// Whether the user is in the middle of saying something. Set by the microphone, read before Glide submits anything.
final class SpeechActivity {
    static let shared = SpeechActivity()
    private let lock = NSLock()
    private var last = Date.distantPast

    func heard(at date: Date = Date()) {
        lock.withLock { last = date }
    }

    func isTalking(at date: Date = Date()) -> Bool {
        lock.withLock { date.timeIntervalSince(last) < 1.5 }
    }

    func heard(within seconds: TimeInterval, of date: Date = Date()) -> Bool {
        lock.withLock { date.timeIntervalSince(last) < seconds }
    }
}

/// Dictation: what is said is typed as it is, until the user says to send it or to stop. No model is involved,
/// so only whole utterances count as commands; the same words inside a sentence are just text.
enum Dictation: Equatable {
    case start, send, end

    static func command(_ text: String, dictating: Bool) -> Dictation? {
        var words = text.lowercased().split { !$0.isLetter && $0 != "'" && $0 != "’" }.map { $0.replacingOccurrences(of: "’", with: "'") }
        while let first = words.first, ["hey", "glide", "okay", "ok", "please", "now"].contains(first) { words.removeFirst() }
        if words.last == "please" { words.removeLast() }
        let phrase = words.joined(separator: " ")
        if dictating {
            if ["send it", "send", "send that"].contains(phrase) { return .send }
            if ["stop dictation", "stop dictating", "end dictation", "stop typing"].contains(phrase) { return .end }
            return nil
        }
        return ["start dictation", "start dictating", "take dictation", "dictation mode", "let me dictate", "i'll dictate"].contains(phrase) ? .start : nil
    }

    /// Why a step was refused, for the user: `Desktop` words it for the AI, which has looks to take and a user to tell.
    static func reason(_ message: String) -> String {
        let changes = [
            (#" (Call look|Look)\b[^.]*\."#, ""), ("The user can turn it on in Glide's Settings", "Turn it on in Settings"),
            ("the user has", "you have"), ("the user is", "you are"), ("the user's", "your"), ("the user", "you"),
        ]
        let text = changes.reduce(message) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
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
