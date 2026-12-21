import CryptoKit
import Foundation
import Security

/// One thing a saved task does.
struct TaskStep: Codable, Hashable {
    enum Kind: String, Codable { case open, command, ask }
    var kind: Kind
    /// What to open, the command line, or what to ask Glide.
    var text: String
    /// Where a command runs; the home folder when empty.
    var folder = ""
    /// A command such as a server that keeps running, so the task does not wait for it.
    var keepRunning = false
    /// The user wants a yes before this step, every time.
    var asksFirst = false
    /// Seconds a command may take; the default when zero.
    var timeout = 0
    var signature = ""

    /// Short enough for the dangerous-command scan to read all of it.
    static let commandLimit = 50_000

    /// The whole step in words, as the user must see it before allowing it.
    var described: String {
        var options = [String]()
        if !folder.isEmpty { options.append("in \(folder)") }
        if keepRunning { options.append("keeps running") }
        if asksFirst { options.append("asks first") }
        if timeout > 0 { options.append("stops after \(timeout) seconds") }
        return "\(kind.title)\(options.isEmpty ? "" : " (\(options.joined(separator: ", ")))"): \(text)"
    }
}

extension SavedTask {
    /// A question about the whole task, each step on a line of its own with anything unreadable made visible.
    func card(_ question: String) -> String {
        // The count is said up front, so a long line that wraps to look like one more step stands out.
        let count = steps.count == 1 ? "1 step:" : "\(steps.count) steps:"
        return ([question, count] + steps.enumerated().map { "\($0.offset + 1). \($0.element.described)" }).map(Self.readable).joined(separator: "\n")
    }

    /// Past this a card is too slow to draw and too long to read.
    static let cardLimit = 20_000

    static func shortened(_ card: String) -> String {
        card.count <= cardLimit ? card : card.prefix(cardLimit) + "…\n(Too long to show here. Settings has all of it.)"
    }

    /// Text for a card. A script's later lines are indented so none can pass for a step of its own, and a long
    /// run of spaces is named so it cannot push the rest of a line out of sight.
    static func readable(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            ConfirmText.clean(line.replacingOccurrences(of: "\t", with: "    ")
                .replacingOccurrences(of: "(?<=\\S) {8,}", with: " ‹many spaces› ", options: .regularExpression))
        }.joined(separator: "\n      ")
    }

    static func tidied(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A task as the model drafts it. It is only a proposal: nothing is saved or run without the user's yes.
    static func proposed(_ args: [String: Any]) throws -> SavedTask {
        guard let name = args["name"] as? String, let listed = args["steps"] as? [[String: Any]] else {
            throw GlideError("save_task needs a name and a list of steps")
        }
        let steps = try listed.map { item in
            guard let kind = (item["kind"] as? String).flatMap(TaskStep.Kind.init(rawValue:)), let text = item["text"] as? String else {
                throw GlideError("Each step needs a kind (command, open or ask) and a text")
            }
            var step = TaskStep(kind: kind, text: tidied(text))
            step.asksFirst = item["ask_first"] as? Bool ?? false
            if kind == .command {
                step.folder = item["folder"] as? String ?? ""
                step.keepRunning = item["keeps_running"] as? Bool ?? false
            }
            return step
        }
        let task = SavedTask(name: name.trimmingCharacters(in: .whitespacesAndNewlines), steps: steps)
        if let problem = task.problem { throw GlideError(problem) }
        return task
    }
}

/// Signs saved steps. The file they live in can be written by the AI, so only a step signed with this key,
/// which lives in the Keychain, runs without being asked about again.
struct TaskKey {
    let key: SymmetricKey
    /// Made just now: nothing on this Mac has been signed yet.
    let isNew: Bool

    /// Nil on any Keychain failure, so that nothing is trusted. May wait on a system prompt: never call on the main thread.
    static func keychain(service: String = "Glide saved tasks") -> TaskKey? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "key"]
        var read = query
        read[kSecReturnData as String] = true
        var item: CFTypeRef?
        switch SecItemCopyMatching(read as CFDictionary, &item) {
        case errSecSuccess:
            guard let data = item as? Data, data.count == 32 else { return nil }
            return TaskKey(key: SymmetricKey(data: data), isNew: false)
        case errSecItemNotFound:
            let key = SymmetricKey(size: .bits256)
            var add = query
            add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return nil }
            return TaskKey(key: key, isNew: true)
        default:
            return nil
        }
    }

    /// A key that exists only while Glide runs, for tests and screenshots.
    static func temporary(isNew: Bool = false) -> TaskKey {
        TaskKey(key: SymmetricKey(size: .bits256), isNew: isNew)
    }

    /// Covers where the step sits and how many there are, so steps cannot be moved, copied between tasks or dropped.
    func signature(of step: TaskStep, task: String, index: Int, count: Int) -> String {
        let fields = [task, "\(index)", "\(count)", step.kind.rawValue, step.text, step.folder, "\(step.keepRunning)", "\(step.asksFirst)", "\(step.timeout)"]
        // An array of strings always encodes; an empty result would only fail to verify.
        let data = (try? JSONEncoder().encode(fields)) ?? Data()
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: key)).base64EncodedString()
    }
}
