import Foundation

/// The last few exchanges in a line each, the newest answer nearly whole. A fresh session gets these instead of the
/// old session's screenshots, so "close it" or "make it shorter" still make sense.
struct Recap {
    private var exchanges: [(asked: String, answered: String)] = []
    /// The last task when it ended part way, with the steps it took, so a new session can carry on from there.
    private var unfinished: (asked: String, steps: [String])?

    /// `steps` are given when the task did not finish: it was stopped, failed, or ended asking the user something.
    mutating func add(asked: String, answered: String, unfinishedSteps steps: [String]? = nil) {
        let newest = answered.count > 4000 ? String(answered.prefix(3999)) + "…" : answered
        exchanges = (exchanges.map { ($0.asked, short($0.answered)) } + [(short(spokenText(asked, limit: 400)), newest)]).suffix(4)
        unfinished = steps.map { (spokenText(asked, limit: 2000), Array($0.suffix(30)).map(short)) }
    }

    /// The end of a saved chat, after Glide restarts or an earlier chat is opened again. What is already here wins.
    mutating func seed(_ turns: [ChatLog.Turn]) {
        guard !hasExchanges, !hasUnfinishedTask else { return }
        let real = turns.filter { $0.notice != true && $0.outcome != .working && $0.outcome != .replied("Continued below") }
        for turn in real.suffix(4) {
            if case .replied(let text) = turn.outcome, text != "Stopped." {
                add(asked: turn.request, answered: text)
            } else {
                add(asked: turn.request, answered: "Stopped part way.", unfinishedSteps: turn.steps.map(\.text))
            }
        }
    }

    mutating func clear() {
        exchanges = []
        unfinished = nil
    }

    var hasExchanges: Bool { !exchanges.isEmpty }
    var hasUnfinishedTask: Bool { unfinished != nil }

    var preface: String? {
        guard !exchanges.isEmpty || unfinished != nil else { return nil }
        var parts: [String] = []
        if !exchanges.isEmpty {
            let lines = exchanges.map { "- They asked: \($0.asked)\n  You answered: \($0.answered.isEmpty ? "(done, nothing said)" : $0.answered)" }
            parts.append("Earlier with this user, for context only. Do not do these again.\n" + lines.joined(separator: "\n"))
        }
        if let unfinished {
            let steps = unfinished.steps.isEmpty ? "(none recorded)" : unfinished.steps.map { "- \($0)" }.joined(separator: "\n")
            parts.append("The last task did not finish: \(unfinished.asked)\nWhat was done so far, oldest first:\n\(steps)\n"
                + "If the user wants it carried on, continue from there. Check the screen first and never repeat a step that already took effect.")
        }
        return parts.joined(separator: "\n\n")
    }

    private func short(_ s: String) -> String {
        let line = s.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > 240 ? String(line.prefix(239)) + "…" : line
    }
}
