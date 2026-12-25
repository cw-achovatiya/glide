import Foundation

/// Ways of doing things that worked after the obvious way failed. Written by the agent as it works,
/// read into its instructions whenever a new session starts.
struct Playbook {
    var url = Journal.home.appendingPathComponent("playbook.md")

    var text: String {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func add(_ note: String) {
        let clean = String(note.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300))
        guard !clean.isEmpty else { return }
        var lines = text.split(separator: "\n").map(String.init).filter { $0 != "- \(clean)" }
        lines.append("- \(clean)")
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        fm.createFile(atPath: url.path, contents: Data((lines.suffix(40).joined(separator: "\n") + "\n").utf8), attributes: [.posixPermissions: 0o600])
    }
}

/// What happened on each real task, kept on this Mac for the daily self-review. Used from the agent's queue only.
/// Screen content and typed text are left out on purpose.
final class Journal {
    /// Private to this user: folders made by older versions are tightened on first use. A test run gets a temporary
    /// folder, decided here because any test may be the first to use it.
    static let home: URL = {
        let fm = FileManager.default
        let testing = CommandLine.arguments.contains { $0.contains(".xctest") }
        let dir = testing ? fm.temporaryDirectory.appendingPathComponent("glide-test-home-\(getpid())")
            : fm.homeDirectoryForCurrentUser.appendingPathComponent(".glide")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        for name in ["chat.json", "voice.log", "system-prompt.txt", "usage.jsonl", "journal.jsonl", "metrics.jsonl"] {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dir.appendingPathComponent(name).path)
        }
        return dir
    }()

    private var entry: [String: Any]?
    private var steps: [String] = []
    private var errors: [String] = []
    private var tools: [String: String] = [:]
    /// Never written: only taken out of what is, since it can be a password.
    private var typed: [String] = []
    private var began = Date()
    private var tokens = Tokens()
    private var metrics: MetricsBuilder?
    private let lane: String
    /// An eval agent keeps no journal lines; it writes metrics only when a benchmark names a file for them.
    private let writesJournal: Bool

    init(lane: String = "model", writesJournal: Bool = true) {
        self.lane = lane
        self.writesJournal = writesJournal
    }

    func spent(_ more: Tokens) {
        tokens = tokens + more
    }

    func turn(id: String?, promptTokens: Int) {
        metrics?.turn(id: id, promptTokens: promptTokens)
    }

    /// `submitted` is when the request was handed to the agent, before the screenshot was taken.
    /// `pictures` are attachment file names; the pictures themselves never go in the journal.
    func request(_ text: String, pictures: [String] = [], submitted: Date = Date()) {
        if entry != nil {
            steps.append("user added while it was working: \(Redact.clean(text).prefix(300))" + (pictures.isEmpty ? "" : " (pictures: \(pictures.joined(separator: ", ")))"))
            return
        }
        defer { if !pictures.isEmpty { entry?["pictures"] = pictures } }
        began = Date()
        _ = ActionLog.shared.drain()
        _ = ActionLog.shared.drainSent()
        tokens = Tokens()
        steps = []
        errors = []
        tools = [:]
        typed = []
        entry = ["at": ISO8601DateFormatter().string(from: began), "request": String(Redact.clean(text).prefix(600))]
        metrics = MetricsBuilder(began: submitted, lane: lane)
    }

    func toolUse(id: String, name: String, input: [String: Any]) {
        tools[id] = name
        metrics?.toolUse(name, at: Date())
        guard entry != nil else { return }
        let actions = name == "mcp__glide__act" ? input["actions"] as? [[String: Any]] : nil
        typed += (actions ?? []).filter { $0["do"] as? String == "type" }.compactMap { $0["text"] as? String }
        guard steps.count < 60 else { return }
        if let actions {
            steps.append("act: " + actions.map { a in
                switch a["do"] as? String ?? "?" {
                case "type": return "type(\((a["text"] as? String ?? "").count) chars)"
                case "key": return "key \(a["keys"] as? String ?? "")"
                case "open": return "open \(String((a["target"] as? String ?? "").prefix(80)))"
                case let other: return other
                }
            }.joined(separator: ", "))
        } else {
            steps.append(name.replacingOccurrences(of: "mcp__glide__", with: ""))
        }
    }

    func toolError(id: String, content: Any?) {
        guard entry != nil, errors.count < 20 else { return }
        let name = tools[id] ?? "tool"
        // Only Glide's own error messages are kept; other tools' output can contain anything.
        guard name.hasPrefix("mcp__glide__") else {
            errors.append("\(name) failed")
            return
        }
        var text = content as? String ?? ""
        if let blocks = content as? [[String: Any]] {
            text = blocks.compactMap { $0["text"] as? String }.joined(separator: " ")
        }
        // What a field holds is the user's own text. It can have quotes in it, so nothing after its start is kept.
        text = text.replacingOccurrences(of: #"(?s)\bholds ".*"#, with: "holds something else", options: .regularExpression)
        errors.append(String(Redact.clean(text, typed: typed).prefix(300)))
    }

    func end(_ outcome: String, _ message: String, stoppedBy: String? = nil) {
        guard var e = entry else { return }
        entry = nil
        if let builder = metrics, writesJournal || MetricsLog.override != nil {
            MetricsLog.append(builder.row(journalOutcome: outcome, tokens: tokens, now: Date()))
        }
        metrics = nil
        guard writesJournal else { return }
        e["outcome"] = outcome
        if let stoppedBy { e["stopped_by"] = stoppedBy }
        if tokens.total > 0 { e["tokens"] = tokens.total }
        e["said"] = String(Redact.clean(message, typed: typed).prefix(300))
        e["seconds"] = Int(Date().timeIntervalSince(began))
        e["steps"] = steps
        if !errors.isEmpty { e["errors"] = errors }
        let actions = ActionLog.shared.drain()
        if !actions.isEmpty { e["actions"] = actions }
        let sent = ActionLog.shared.drainSent()
        e["frames"] = sent.frames
        e["table_lines"] = sent.tableLines
        guard var line = try? JSONSerialization.data(withJSONObject: e, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = Self.home.appendingPathComponent("journal.jsonl")
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
        try? handle.close()
        Self.trim()
    }

    static func trim(in home: URL = home, keep: Int = 500) {
        _ = withReviewLock(in: home) {
            let url = home.appendingPathComponent("journal.jsonl")
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
            let lines = text.split(separator: "\n")
            let dropped = lines.count - keep
            guard dropped > 0 else { return }
            let kept = Data((lines.suffix(keep).joined(separator: "\n") + "\n").utf8)
            guard (try? kept.write(to: url, options: .atomic)) != nil else { return }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            moveReviewCursor(in: home) { max(0, $0 - dropped) }
        }
    }

    /// False if a file could not be removed or a self-review is running.
    static func deleteActivity(in home: URL = home) -> Bool {
        var ok = true
        let ran = withReviewLock(in: home) {
            let fm = FileManager.default
            for name in ["journal.jsonl", "usage.jsonl", "metrics.jsonl"] {
                let path = home.appendingPathComponent(name).path
                if fm.fileExists(atPath: path), (try? fm.removeItem(atPath: path)) == nil { ok = false }
            }
            Attachments.removeAll(except: [], in: home.appendingPathComponent("attachments"))
            if !PastChats.removeAll(in: home) { ok = false }
            if !fm.fileExists(atPath: home.appendingPathComponent("journal.jsonl").path) {
                moveReviewCursor(in: home) { _ in 0 }
            }
        }
        return ran && ok
    }

    private static let fileLock = NSLock()

    /// improve.py holds this lock for a whole review, and its cursor counts journal lines, so lines
    /// are only removed while no review is running.
    static func withReviewLock(in home: URL, _ body: () -> Void) -> Bool {
        let dir = home.appendingPathComponent("improve")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(dir.appendingPathComponent("lock").path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        fileLock.withLock(body)
        return true
    }

    private static func moveReviewCursor(in home: URL, _ change: (Int) -> Int) {
        let url = home.appendingPathComponent("improve/state.json")
        guard let data = try? Data(contentsOf: url),
              var state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let seen = state["journal_lines"] as? Int
        else { return }
        state["journal_lines"] = change(seen)
        try? JSONSerialization.data(withJSONObject: state).write(to: url, options: .atomic)
    }
}
