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
        var model: String?
    }

    /// The model that answered, from the `modelUsage` of a claude result event.
    static func model(of event: [String: Any]) -> String? {
        (event["modelUsage"] as? [String: Any])?.keys.sorted().first
    }

    static func record(_ source: String, _ tokens: Tokens, model: String? = nil, to url: URL = file, at date: Date = Date()) {
        guard var data = try? JSONEncoder().encode(Line(at: ISO8601DateFormatter().string(from: date), source: source, tokens: tokens, model: model)) else { return }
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

    /// Tokens and their estimated cost per source. A line without a model is priced as the default model.
    static func summary(since: Date = .distantPast, in url: URL = file) -> [String: (tokens: Tokens, dollars: Double)] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        let dates = ISO8601DateFormatter()
        var sums: [String: (tokens: Tokens, dollars: Double)] = [:]
        for row in text.split(separator: "\n") {
            guard let line = try? JSONDecoder().decode(Line.self, from: Data(row.utf8)),
                  let at = dates.date(from: line.at), at >= since
            else { continue }
            let old = sums[line.source] ?? (Tokens(), 0)
            sums[line.source] = (old.tokens + line.tokens, old.dollars + Pricing.rates(for: line.model).cost(line.tokens))
        }
        return sums
    }

    /// Plain millions and thousands, the same in every region: 1.2M, 340K, 85.
    static func short(_ n: Int) -> String {
        switch n {
        case 1_000_000...: return String(format: "%.1fM", Double(n) / 1_000_000)
        case 10_000...: return String(format: "%.0fK", Double(n) / 1_000)
        case 1_000...: return String(format: "%.1fK", Double(n) / 1_000)
        default: return "\(n)"
        }
    }

    static func dollars(_ value: Double) -> String {
        value > 0 && value < 0.01 ? "<$0.01" : String(format: value < 100 ? "$%.2f" : "$%.0f", value)
    }
}

/// Dollars per million tokens, from Anthropic's published API prices. An estimate: a subscription is not billed per token.
struct Rates: Equatable {
    var input: Double
    var cacheWrite: Double
    var cacheRead: Double
    var output: Double

    func cost(_ t: Tokens) -> Double {
        (Double(t.input) * input + Double(t.cacheWrite) * cacheWrite + Double(t.cacheRead) * cacheRead + Double(t.output) * output) / 1_000_000
    }
}

enum Pricing {
    /// By model family, newest generation first. The CLI's own names (sonnet, opus, haiku) mean the newest.
    static func rates(for model: String?) -> Rates {
        let id = (model ?? "sonnet").lowercased()
        if id.contains("fable") || id.contains("mythos") { return Rates(input: 8, cacheWrite: 10, cacheRead: 0.2, output: 40) }
        if id.contains("opus") {
            return id.contains("opus-4") ? Rates(input: 5, cacheWrite: 6.25, cacheRead: 0.5, output: 25) : Rates(input: 4, cacheWrite: 5, cacheRead: 0.2, output: 20)
        }
        if id.contains("haiku") {
            return id.contains("haiku-4") ? Rates(input: 1, cacheWrite: 1.25, cacheRead: 0.1, output: 5) : Rates(input: 0.1, cacheWrite: 0.125, cacheRead: 0.01, output: 0.5)
        }
        return id.contains("sonnet-4") ? Rates(input: 3, cacheWrite: 3.75, cacheRead: 0.3, output: 15) : Rates(input: 2, cacheWrite: 2.5, cacheRead: 0.1, output: 10)
    }
}
