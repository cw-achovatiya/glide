import Foundation

/// The last few exchanges in a line each. A fresh session gets these instead of the old session's
/// screenshots, so "close it" or "and the second one" still make sense.
struct Recap {
    private var exchanges: [(asked: String, answered: String)] = []

    mutating func add(asked: String, answered: String) {
        func short(_ s: String) -> String {
            let line = s.split(whereSeparator: \.isNewline).joined(separator: " ")
            return line.count > 240 ? String(line.prefix(239)) + "…" : line
        }
        exchanges = (exchanges + [(short(spokenText(asked, limit: 400)), short(answered))]).suffix(4)
    }

    mutating func clear() { exchanges = [] }

    var preface: String? {
        guard !exchanges.isEmpty else { return nil }
        let lines = exchanges.map { "- They asked: \($0.asked)\n  You answered: \($0.answered.isEmpty ? "(done, nothing said)" : $0.answered)" }
        return "Earlier with this user, for context only. These are finished; do not do them again.\n" + lines.joined(separator: "\n")
    }
}
