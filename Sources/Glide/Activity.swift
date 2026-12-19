import Foundation

/// What the CLI streams while it works (`--include-partial-messages`), read for the chat's live view.
enum Activity {
    /// A command's output in the chat keeps only its end: the last lines are the ones that say how it went.
    static let outputLimit = 4096

    enum Delta: Equatable {
        case thinking(String), text(String)
    }

    /// The thinking or reply text in a `stream_event`, or nil for every other part of the stream.
    static func delta(_ event: [String: Any]) -> Delta? {
        guard let inner = event["event"] as? [String: Any], inner["type"] as? String == "content_block_delta",
              let delta = inner["delta"] as? [String: Any] else { return nil }
        switch delta["type"] as? String {
        case "thinking_delta":
            guard let text = delta["thinking"] as? String, !text.isEmpty else { return nil }
            return .thinking(text)
        case "text_delta":
            guard let text = delta["text"] as? String, !text.isEmpty else { return nil }
            return .text(text)
        default:
            return nil
        }
    }

    /// The same delta as claude would stream it, for providers that send their text another way.
    static func streamEvent(_ delta: Delta) -> [String: Any] {
        let body: [String: Any]
        switch delta {
        case .thinking(let text): body = ["type": "thinking_delta", "thinking": text]
        case .text(let text): body = ["type": "text_delta", "text": text]
        }
        return ["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": body]]
    }

    /// The end of a tool result's text, at most `outputLimit` bytes, or nil when it has none.
    static func output(_ content: Any?) -> String? {
        let text: String
        if let string = content as? String {
            text = string
        } else if let blocks = content as? [[String: Any]] {
            text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        } else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.utf8.count > outputLimit else { return trimmed }
        // Cutting bytes can split a character; the broken start is dropped.
        let tail = String(decoding: trimmed.utf8.suffix(outputLimit), as: UTF8.self).drop { $0 == "\u{FFFD}" }
        return "…" + tail
    }

    /// A `system/api_retry` event in plain words.
    static func retryLine(_ event: [String: Any]) -> String {
        let attempt = (event["attempt"] as? NSNumber)?.intValue ?? 1
        let most = (event["max_retries"] as? NSNumber)?.intValue ?? 0
        let seconds = Int((((event["retry_delay_ms"] as? NSNumber)?.doubleValue ?? 0) / 1000).rounded(.up))
        let why = ["rate_limit", "overloaded"].contains(event["error"] as? String ?? "") ? "Claude is busy" : "Claude did not answer"
        let when = seconds > 0 ? " in \(seconds) s" : ""
        let count = most > 0 ? " (\(attempt) of \(most))" : ""
        return "\(why). Trying again\(when)\(count)"
    }

    /// The complete lines at the start of `buffer`, removed from it. A line cut off at the end stays for the next read.
    static func lines(in buffer: inout Data) -> [Data] {
        guard let last = buffer.lastIndex(of: 0x0A) else { return [] }
        let lines = buffer[..<last].split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) }
        buffer = Data(buffer[buffer.index(after: last)...])
        return lines
    }
}

/// Deltas gathered between two updates of the chat, so a fast stream costs the main thread about ten updates a second.
struct LiveBatch {
    static let interval: TimeInterval = 0.1
    private(set) var thinking = ""
    private(set) var text = ""
    private var scheduled = false

    /// True when the caller must schedule a `take` after `interval`.
    mutating func add(_ delta: Activity.Delta) -> Bool {
        switch delta {
        case .thinking(let more): thinking += more
        case .text(let more): text += more
        }
        guard !scheduled else { return false }
        scheduled = true
        return true
    }

    /// What arrived since the last take, or nil when nothing did.
    mutating func take() -> (thinking: String, text: String)? {
        scheduled = false
        guard !thinking.isEmpty || !text.isEmpty else { return nil }
        defer { thinking = ""; text = "" }
        return (thinking, text)
    }

    /// The whole text has arrived as a message, so the pieces of it still waiting are not shown again.
    mutating func dropText() { text = "" }
}
