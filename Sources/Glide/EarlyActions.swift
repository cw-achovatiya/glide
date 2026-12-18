import Foundation

/// Runs the clear, reversible start of a spoken request while the user is still talking, and leaves the rest
/// for the model. A clause runs only once it is finished: a joiner follows it, or the words have stopped
/// changing for `settle` seconds. Clauses run in spoken order and stop at the first one that needs the model.
struct EarlyActions {
    enum State: Equatable { case queued, done, failed }

    struct Step: Equatable {
        let text: String
        let command: InstantCommand
        var state: State
    }

    static let settle: TimeInterval = 0.4

    /// Index i is the i-th clause of the request; once queued, a clause is never run again.
    private(set) var steps: [Step] = []
    /// A negation was heard, so nothing more runs early.
    private(set) var stopped = false
    /// Esc or Stop: nothing more runs, and the request is dropped rather than handed to the model.
    private(set) var cancelled = false
    private var heard = ""
    private var heardAt = Date.distantPast

    /// A partial transcript. Returns the indices of `steps` to run now, in order.
    mutating func hear(_ partial: String, at now: Date, apps: @autoclosure () -> [String] = InstalledApps.names) -> [Int] {
        if partial != heard {
            heard = partial
            heardAt = now
        }
        return queue(Self.clauses(in: partial), lastEnded: now.timeIntervalSince(heardAt) >= Self.settle, apps: apps)
    }

    /// The finished sentence: its last clause has ended too.
    mutating func finish(_ final: String, apps: @autoclosure () -> [String] = InstalledApps.names) -> [Int] {
        queue(Self.clauses(in: final), lastEnded: true, apps: apps)
    }

    mutating func cancel() {
        stopped = true
        cancelled = true
    }

    mutating func mark(_ index: Int, ok: Bool) {
        steps[index].state = ok ? .done : .failed
    }

    var ranAny: Bool { steps.contains { $0.state == .done } }

    /// Step `index` may still run: nothing stopped them and no step before it failed, since later steps
    /// assume the earlier ones worked ("open Orbit and scroll down" must not scroll another app).
    func mayRun(_ index: Int) -> Bool {
        !stopped && !steps[..<index].contains { $0.state == .failed }
    }

    /// What is left of `final` for the model, or nil when everything was done. When the rest is not
    /// something `local` handles without the model, a note says what already ran so it is not redone.
    func request(final: String, local: (String) -> Bool, apps: @autoclosure () -> [String] = InstalledApps.names) -> String? {
        let clauses = Self.clauses(in: final)
        // A recogniser revision that means the same command ("open crome", "open chrome") was already done.
        func same(_ i: Int) -> Bool {
            clauses[i].text == steps[i].text || Instant.match(clauses[i].text, apps: apps()) == steps[i].command
        }
        var kept = 0
        while kept < clauses.count, kept < steps.count, steps[kept].state == .done, same(kept) {
            kept += 1
        }
        guard kept < clauses.count else { return nil }
        let rest = String(final[clauses[kept].start...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let done = steps.filter { $0.state == .done }.map { "\"\($0.text)\"" }
        // A step that ran but is part of `rest` (its words were revised) would run again on the no-model path.
        let doneInRest = steps[kept...].contains { $0.state == .done }
        if done.isEmpty || !doneInRest && local(rest) { return rest }
        return rest + "\n(Already done while I was speaking, do not redo: " + done.joined(separator: ", ") + ".)"
    }

    private mutating func queue(_ clauses: [Clause], lastEnded: Bool, apps: () -> [String]) -> [Int] {
        guard !stopped else { return [] }
        if clauses.contains(where: \.negated) {
            stopped = true
            return []
        }
        let next = steps.count
        guard next < clauses.count else { return [] }
        guard !steps.contains(where: { $0.state == .failed }) else { return [] }
        var queued: [Int] = []
        for i in next..<clauses.count {
            guard clauses[i].ended || lastEnded,
                  let command = Instant.match(clauses[i].text, apps: apps()), Self.safe(command)
            else { break }
            steps.append(Step(text: clauses[i].text, command: command, state: .queued))
            queued.append(i)
        }
        return queued
    }

    /// Reversible and sends nothing. Searches wait for the finished sentence; going back or reloading can lose
    /// what was typed on a page.
    static func safe(_ command: InstantCommand) -> Bool {
        switch command {
        case .scroll: return true
        case .window(let goal): return goal == .minimized
        case .open(let target): return !NativeParser.isURL(target)
        case .web: return false
        case .key(let combo): return ["pagedown", "pageup", "ctrl+tab", "ctrl+shift+tab", "cmd+t", "cmd+=", "cmd+-"].contains(combo)
        }
    }

    // MARK: Clauses

    struct Clause: Equatable {
        let text: String
        let start: String.Index
        /// A joiner or punctuation follows it.
        let ended: Bool
        let negated: Bool
    }

    private static let joiners: Set<String> = ["and", "then", "also", "aur", "phir", "fir", ",", ".", ";", "!", "?"]
    private static let negations: Set<String> = [
        "don't", "dont", "not", "no", "never", "cancel", "stop", "wait", "actually", "instead", "mat", "nahi", "nahin",
    ]

    static func clauses(in text: String) -> [Clause] {
        // A dot inside a word ("youtube.com") is part of it.
        let tokens = text.ranges(of: #/(?:[^\s,.;!?]|\.(?=[^\s.]))+|[,.;!?]/#).map { (word: text[$0].lowercased().replacingOccurrences(of: "’", with: "'"), range: $0) }
        var clauses: [Clause] = []
        var words: [String] = []
        var start: String.Index?
        func close(ended: Bool) {
            guard let first = start, !words.isEmpty else { return }
            clauses.append(Clause(text: words.joined(separator: " "), start: first, ended: ended,
                                  negated: words.contains(where: negations.contains)))
            words = []
            start = nil
        }
        for (i, token) in tokens.enumerated() {
            let isAfterThat = token.word == "after" && tokens.indices.contains(i + 1) && tokens[i + 1].word == "that"
            if joiners.contains(token.word) || isAfterThat || (token.word == "that" && i > 0 && tokens[i - 1].word == "after") {
                close(ended: true)
                continue
            }
            if start == nil { start = token.range.lowerBound }
            words.append(token.word)
        }
        close(ended: false)
        return clauses
    }
}
