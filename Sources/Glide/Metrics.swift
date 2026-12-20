import Foundation

/// One row per request in ~/.glide/metrics.jsonl: timings, counts and tokens only. No words, no screen content.
struct TaskMetrics: Codable, Equatable {
    var at: String
    /// model, fast (the helper session on the fast model), native or early (answered without a model).
    var lane: String
    /// finished, failed or cancelled.
    var outcome: String
    /// From the request being sent to the first `act` call arriving; nil when the task never acted.
    var firstActionSeconds: Double?
    var doneSeconds: Double
    var turns: Int
    var acts: Int
    var input: Int
    var cacheRead: Int
    var cacheWrite: Int
    var output: Int
    /// Prompt size (fresh + cached input) of each model turn in order, to see context grow. Capped.
    var inputPerTurn: [Int]
}

/// Collects one task's numbers. Every time comes in as an argument so tests need no real clock.
struct MetricsBuilder {
    static let maxTurnsKept = 60

    let began: Date
    let lane: String
    private var firstAction: Date?
    private var acts = 0
    private var turnIDs: [String] = []
    private var turnInput: [String: Int] = [:]

    init(began: Date, lane: String) {
        self.began = began
        self.lane = lane
    }

    /// An assistant event; one reply can arrive as several events with the same id, so the latest size wins.
    mutating func turn(id: String?, promptTokens: Int) {
        let key = id ?? "n\(turnIDs.count)"
        if turnInput[key] == nil { turnIDs.append(key) }
        turnInput[key] = promptTokens
    }

    mutating func toolUse(_ name: String, at: Date) {
        guard name == "mcp__glide__act" else { return }
        acts += 1
        if firstAction == nil { firstAction = at }
    }

    func row(journalOutcome: String, tokens: Tokens, now: Date) -> TaskMetrics {
        TaskMetrics(
            at: ISO8601DateFormatter().string(from: began), lane: lane, outcome: Self.outcome(journalOutcome),
            firstActionSeconds: firstAction.map { max(0, $0.timeIntervalSince(began)) },
            doneSeconds: max(0, now.timeIntervalSince(began)), turns: turnIDs.count, acts: acts,
            input: tokens.input, cacheRead: tokens.cacheRead, cacheWrite: tokens.cacheWrite, output: tokens.output,
            inputPerTurn: turnIDs.prefix(Self.maxTurnsKept).compactMap { turnInput[$0] })
    }

    /// A request answered without a model: no turns, no tokens.
    static func local(lane: String, began: Date, now: Date, ok: Bool) -> TaskMetrics {
        TaskMetrics(at: ISO8601DateFormatter().string(from: began), lane: lane, outcome: ok ? "finished" : "failed",
                    firstActionSeconds: nil, doneSeconds: max(0, now.timeIntervalSince(began)), turns: 0, acts: 0,
                    input: 0, cacheRead: 0, cacheWrite: 0, output: 0, inputPerTurn: [])
    }

    static func outcome(_ journalOutcome: String) -> String {
        switch journalOutcome {
        case "finished": return "finished"
        case "failed": return "failed"
        default: return "cancelled"
        }
    }
}

enum MetricsLog {
    /// `GLIDE_METRICS_FILE` points a benchmark run at its own file.
    static var override: URL? { ProcessInfo.processInfo.environment["GLIDE_METRICS_FILE"].map { URL(fileURLWithPath: $0) } }
    static let trimAbove = 512 * 1024
    static let keep = 1000
    private static let lock = NSLock()

    static func append(_ row: TaskMetrics, to url: URL = override ?? Journal.home.appendingPathComponent("metrics.jsonl")) {
        guard var line = try? JSONEncoder().encode(row) else { return }
        line.append(0x0A)
        lock.withLock {
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            let size = Int((try? handle.seekToEnd()) ?? 0)
            try? handle.write(contentsOf: line)
            try? handle.close()
            if size > trimAbove { trim(url) }
        }
    }

    /// Keeps the newest `keep` rows. Runs under `lock`.
    static func trim(_ url: URL, keep: Int = keep) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n")
        guard lines.count > keep else { return }
        try? Data((lines.suffix(keep).joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
