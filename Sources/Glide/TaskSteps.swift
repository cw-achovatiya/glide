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
    static let commandLimit = 2_000
    static let countLimit = 20

    /// The whole step in words, as the user must see it before allowing it.
    var described: String {
        var options = [String]()
        if !folder.isEmpty { options.append("in \(folder)") }
        if keepRunning { options.append("keeps running") }
        if asksFirst { options.append("asks first") }
        if timeout > 0 { options.append("stops after \(timeout) seconds") }
        return "\(kind.rawValue)\(options.isEmpty ? "" : " (\(options.joined(separator: ", ")))"): \(text)"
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
