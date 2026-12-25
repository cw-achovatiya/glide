import Foundation

/// Requests that Glide has done the same short way more than once, replayed without asking the model.
/// Only steps that go somewhere are ever replayed: opening things and harmless navigation keys.
/// Nothing that types, clicks, submits, closes or deletes can become a routine.
final class Routines {
    enum Step: Codable, Equatable {
        case open(String, app: String?)
        case key(String)

        init?(_ action: Action) {
            switch action {
            case let .open(target, app):
                self = .open(target, app: app)
            case let .key(combo, times) where times == 1 && Self.navigation.contains(combo.lowercased()):
                self = .key(combo.lowercased())
            default:
                return nil
            }
        }

        static let navigation: Set<String> = Set([
            "cmd+t", "cmd+l", "cmd+r", "cmd+[", "cmd+]", "cmd+shift+[", "cmd+shift+]", "ctrl+tab", "ctrl+shift+tab",
        ] + (1...9).map { "cmd+\($0)" })

        var action: Action {
            switch self {
            case let .open(target, app): return .open(target, app: app)
            case let .key(combo): return .key(combo, times: 1)
            }
        }
    }

    private struct Entry: Codable {
        var steps: [Step]
        var seen: Int
    }

    static let shared = Routines(url: Journal.home.appendingPathComponent("routines.json"))

    private let url: URL
    private let lock = NSLock()
    private var recording: (key: String, steps: [Step], usable: Bool)?

    init(url: URL) { self.url = url }

    /// The words that carry meaning: lowercased, without punctuation, politeness or the wake phrase,
    /// so "Hey Glide, can you open Gmail please" and "open gmail" are the same request.
    static func words(of request: String) -> [String] {
        var words = spokenText(request, limit: 1000).lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        for pair in [["hey", "glide"], ["can", "you"], ["could", "you"], ["would", "you"], ["will", "you"]] {
            var i = 0
            while i + 1 < words.count {
                if Array(words[i...i + 1]) == pair { words.removeSubrange(i...i + 1) } else { i += 1 }
            }
        }
        if words.first == "glide" { words.removeFirst() }
        return words.filter { !["please", "pls", "plz", "kindly"].contains($0) }
    }

    /// The request as a lookup key, or nil if what it means depends on the moment.
    static func key(for request: String) -> String? {
        let words = Self.words(of: request)
        let situational: Set<String> = [
            "it", "this", "that", "these", "those", "here", "there", "again", "same", "one", "next", "previous", "last",
            "current", "him", "her", "them", "back", "now", "today", "tomorrow", "yesterday", "latest", "new",
            // A question wants an answer, and replaying the steps would not give one.
            "what", "what's", "whats", "who", "when", "where", "how", "why", "which", "is", "are", "am", "do", "does", "did",
            "any", "have", "has", "check", "tell", "find", "read", "summarize", "summarise", "summary", "list", "count",
            "compare", "translate", "explain",
        ]
        guard words.count >= 2, words.count <= 16, !words.contains(where: situational.contains),
              goingVerbs.contains(words[0]) || words.last == "kholo" else { return nil }
        return words.joined(separator: " ")
    }

    /// Only a request to go somewhere is done once the steps have run; any other also wants something said or changed.
    private static let goingVerbs: Set<String> = ["open", "go", "show", "launch", "start", "take", "kholo"]

    func begin(_ request: String) {
        lock.withLock { recording = Self.key(for: request).map { ($0, [], true) } }
    }

    func performed(_ action: Action, ok: Bool) {
        lock.withLock {
            guard recording != nil else { return }
            if case .wait = action { return }
            guard ok, let step = Step(action), recording!.steps.count < 4 else {
                recording!.usable = false
                return
            }
            recording!.steps.append(step)
        }
    }

    /// Something was done that `performed` does not see, so replaying the recorded steps would leave it out.
    func spoil() { lock.withLock { recording?.usable = false } }

    /// Call when the task ends. It only counts if it finished cleanly.
    func end(succeeded: Bool) {
        lock.withLock {
            defer { recording = nil }
            // Keys on their own would go to whichever app happens to be in front next time.
            guard succeeded, let r = recording, r.usable, case .open = r.steps.first, Self.named(r.steps, in: r.key) else { return }
            guard var all = load() else { return }
            if var entry = all[r.key], entry.steps == r.steps {
                entry.seen += 1
                all[r.key] = entry
            } else {
                guard all.count < 300 || all[r.key] != nil else { return }
                all[r.key] = Entry(steps: r.steps, seen: 1)
            }
            guard let data = try? JSONEncoder().encode(all) else { return }
            FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }

    /// The steps for a request that has gone the same way at least twice.
    func steps(for request: String) -> [Step]? {
        guard let key = Self.key(for: request) else { return nil }
        return lock.withLock {
            // The file can be written by other programs, and the steps run without the safety gate.
            guard let entry = load()?[key], entry.seen >= 2, entry.steps.count <= 4, entry.steps.allSatisfy({ Step($0.action) == $0 }),
                  Self.named(entry.steps, in: key) else { return nil }
            return entry.steps
        }
    }

    /// True when the request names everything the steps open, by app name or site, so "open it" in any
    /// language, which means whatever is on screen, is never stored or replayed.
    static func named(_ steps: [Step], in key: String) -> Bool {
        let words = Set(key.split(separator: " ").map(String.init))
        return steps.allSatisfy { step in
            guard case let .open(target, app) = step else { return true }
            let host = URL(string: target)?.host ?? ""
            let generic: Set<String> = ["www", "com", "org", "net", "app", "the", "http", "https", "applications"]
            let names = (host.isEmpty ? "\(target) \(app ?? "")" : host).lowercased()
                .split { !$0.isLetter && !$0.isNumber }.map(String.init)
                .filter { $0.count >= 3 && !generic.contains($0) }
            return !words.isDisjoint(with: names)
        }
    }

    func forget(_ request: String) {
        guard let key = Self.key(for: request) else { return }
        lock.withLock {
            guard var all = load(), all.removeValue(forKey: key) != nil, let data = try? JSONEncoder().encode(all) else { return }
            FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }

    /// Nil when the file is damaged and could not be put aside: nothing may be written over it then.
    private func load() -> [String: Entry]? {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        if let all = try? JSONDecoder().decode([String: Entry].self, from: data) { return all }
        return DamagedFile.setAside(url) ? [:] : nil
    }
}
