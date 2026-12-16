import Foundation

/// Tokens Glide itself spent, one line per model reply in ~/.glide/usage.jsonl. improve.py appends to the same file.
struct Tokens: Codable, Equatable {
    var input = 0
    var output = 0
    var cacheWrite = 0
    var cacheRead = 0

    var total: Int { input + output + cacheWrite + cacheRead }

    static func + (a: Tokens, b: Tokens) -> Tokens {
        Tokens(input: a.input + b.input, output: a.output + b.output,
               cacheWrite: a.cacheWrite + b.cacheWrite, cacheRead: a.cacheRead + b.cacheRead)
    }
}

extension Tokens {
    /// From the `usage` of a claude result event, which is per turn. `modelUsage` beside it is cumulative.
    init?(event: [String: Any]) {
        guard let u = event["usage"] as? [String: Any] else { return nil }
        self.init(input: u["input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0,
                  cacheWrite: u["cache_creation_input_tokens"] as? Int ?? 0, cacheRead: u["cache_read_input_tokens"] as? Int ?? 0)
    }
}

enum Usage {
    static let file = Journal.home.appendingPathComponent("usage.jsonl")
    private static let lock = NSLock()

    private struct Line: Codable {
        let at: String
        let source: String
        let tokens: Tokens
    }

    static func record(_ source: String, _ tokens: Tokens, to url: URL = file, at date: Date = Date()) {
        guard var data = try? JSONEncoder().encode(Line(at: ISO8601DateFormatter().string(from: date), source: source, tokens: tokens)) else { return }
        data.append(0x0A)
        lock.withLock {
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    static func totals(since: Date = .distantPast, in url: URL = file) -> [String: Tokens] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        let dates = ISO8601DateFormatter()
        var sums: [String: Tokens] = [:]
        for row in text.split(separator: "\n") {
            guard let line = try? JSONDecoder().decode(Line.self, from: Data(row.utf8)),
                  let at = dates.date(from: line.at), at >= since
            else { continue }
            sums[line.source] = (sums[line.source] ?? Tokens()) + line.tokens
        }
        return sums
    }

    static func short(_ n: Int) -> String {
        n.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
    }
}
