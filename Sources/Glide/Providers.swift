import Foundation
import Security

/// Which agent CLI does the work. Custom is the claude CLI pointed at another Anthropic-compatible server.
enum Provider: String {
    case claude, antigravity, custom, codex

    var name: String {
        switch self {
        case .claude: return "Claude"
        case .antigravity: return "Antigravity"
        case .custom: return "The custom model"
        case .codex: return Codex.name
        }
    }

    var command: String {
        switch self {
        case .antigravity: return "agy"
        case .codex: return "codex"
        default: return "claude"
        }
    }

    /// Answers one prompt per turn over JSON-RPC, with no Claude tools of its own, instead of claude's stream-json.
    var usesTurns: Bool { self == .antigravity || self == .codex }
}

enum Providers {
    private static let lock = NSLock()
    private static var cached: (provider: Provider, path: String, at: Date)?

    /// The provider picked in Settings, or for Automatic the first one that is installed and working.
    /// Runs commands, so never call it on the main thread.
    static func resolve(_ fixed: Provider? = nil) throws -> (Provider, String) {
        if let fixed = fixed ?? Provider(rawValue: Prefs.provider) {
            if fixed == .custom, Prefs.customURL.isEmpty || Prefs.customModel.isEmpty {
                throw GlideError("Enter your custom server's address and model name in Settings > AI.")
            }
            guard let path = find(fixed.command) else {
                switch fixed {
                case .antigravity: throw GlideError("The agy command was not found. Install Antigravity and sign in, or pick another AI in Settings > AI.")
                case .codex: throw GlideError("The codex command was not found. Install Codex and run `codex login`, or pick another AI in Settings > AI.")
                default: throw GlideError("The claude command was not found. Install Claude Code and sign in.")
                }
            }
            return (fixed, path)
        }
        if let c = lock.withLock({ cached }), Date().timeIntervalSince(c.at) < 600 { return (c.provider, c.path) }
        for provider in [Provider.claude, .antigravity] {
            guard let path = find(provider.command), works(provider, path) else { continue }
            lock.withLock { cached = (provider, path, Date()) }
            return (provider, path)
        }
        throw GlideError("Glide has no AI to work with. Install Claude Code and sign in (run `claude` in Terminal), or install Antigravity and sign in with Google. If one is installed, it may be signed out or out of quota.")
    }

    /// What Automatic last picked, for Settings to show without running anything.
    static var lastChoice: Provider? { lock.withLock { cached?.provider } }

    /// After an unexpected failure, so the next request checks again.
    static func forget() { lock.withLock { cached = nil } }

    private static func works(_ provider: Provider, _ path: String) -> Bool {
        if provider == .antigravity {
            guard let data = run(path, ["usage", "--json"]),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return false }
            return hasQuota(json)
        }
        // Too old for Glide's flags: Automatic moves on rather than failing on every request.
        if let version = run(path, ["--version"]),
           HealthCheck.versionAtLeast(String(decoding: version, as: UTF8.self), HealthCheck.minimumClaude) == false {
            return false
        }
        guard let data = run(path, ["auth", "status"]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return json["loggedIn"] as? Bool == true
    }

    /// Every quota bucket of `agy usage --json` must have something left: an empty 5-hour bucket blocks too.
    static func hasQuota(_ usage: [String: Any]) -> Bool {
        let groups = ((usage["command"] as? [String: Any])?["data"] as? [String: Any])?["groups"] as? [[String: Any]] ?? []
        let left = groups.flatMap { $0["buckets"] as? [[String: Any]] ?? [] }.compactMap { $0["remaining_fraction"] as? Double }
        return !left.isEmpty && left.allSatisfy { $0 > 0 }
    }

    private static func run(_ path: String, _ arguments: [String]) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.environment = environment(for: path)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        return output(of: p, out, within: 20)
    }

    // MARK: Finding the commands

    static func find(_ command: String) -> String? {
        (usualFolders(for: command) + loginPath.split(separator: ":").map(String.init))
            .map { "\($0)/\(command)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// `find` without the login shell's PATH, which can take seconds to read, so it is safe on the main thread.
    static func installedInUsualPlace(_ command: String) -> Bool {
        usualFolders(for: command).contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(command)") }
    }

    private static func usualFolders(for command: String) -> [String] {
        let home = NSHomeDirectory()
        return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] + (command == "claude" ? ["\(home)/.claude/local"] : [])
            + (command == "codex" ? ["\(home)/.codex/packages/standalone/current/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin"] : [])
    }

    /// The PATH an interactive login shell sets up, so installs through nvm, volta or asdf are found.
    /// Glide is started by launchd and inherits none of it.
    static var loginPath: String { loginEnvironment["PATH"] ?? "" }

    /// The variables an interactive login shell sets up: PATH, and the API keys, cloud and proxy settings
    /// people export in their profile.
    static let loginEnvironment: [String: String] = {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        p.arguments = ["-ilc", "printf '<<glide>>'; /usr/bin/env; printf '<<glide>>'"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [:] }
        // A shell profile that waits for input, or leaves a child holding the pipe, must not hold up Glide.
        guard let data = Providers.output(of: p, out, within: 5) else { return [:] }
        return Providers.parseEnvironment(String(decoding: data, as: UTF8.self))
    }()

    /// `env` output between the markers as a dictionary. A value spread over several lines keeps only its first.
    static func parseEnvironment(_ text: String) -> [String: String] {
        let parts = text.components(separatedBy: "<<glide>>")
        guard parts.count >= 3 else { return [:] }
        var env: [String: String] = [:]
        for line in parts[1].split(separator: "\n") {
            guard let eq = line.firstIndex(of: "="), eq != line.startIndex else { continue }
            env[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        return env
    }

    /// Everything the process prints, or nil when it runs longer than `seconds`; it and its process group are then killed.
    /// Returns within about `seconds` + 1 whatever the process does: a child it left holding the pipe is not waited for.
    static func output(of p: Process, _ out: Pipe, within seconds: Double) -> Data? {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var data = Data()
            var ended = false
            var closed = false
        }
        let box = Box(), reader = out.fileHandleForReading, fd = reader.fileDescriptor
        // Never blocks a read: a handler can still run after the source is woken with nothing left to read.
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        // A handler already on its way can run after the close below. `availableData` on a closed handle raises an
        // exception that ends the app, and a raw read could hit a reused descriptor, so it reads only under the lock
        // and only while the descriptor is still open.
        reader.readabilityHandler = { handle in
            box.lock.withLock {
                guard !box.closed, !box.ended else { return }
                var chunk = [UInt8](repeating: 0, count: 65_536)
                let n = read(fd, &chunk, chunk.count)
                if n > 0 {
                    box.data.append(contentsOf: chunk[0..<n])
                } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                    box.ended = true
                    handle.readabilityHandler = nil
                }
            }
        }
        defer {
            box.lock.withLock { box.closed = true }
            reader.readabilityHandler = nil
            try? reader.close()
        }
        let deadline = Date().addingTimeInterval(seconds)
        while p.isRunning, Date() < deadline { usleep(2_000) }
        guard !p.isRunning else {
            // Process runs each child in a group of its own, so this reaches what it started too.
            killpg(p.processIdentifier, SIGKILL)
            kill(p.processIdentifier, SIGKILL)
            return nil
        }
        // What is still in the pipe arrives at once; a child left holding it open gets a moment, not a wait.
        let drained = Date().addingTimeInterval(0.3)
        while !box.lock.withLock({ box.ended }), Date() < drained { usleep(5_000) }
        return box.lock.withLock { box.data }
    }

    /// Sign-in, cloud and proxy settings the CLI needs. Not for the custom server: the user's own Anthropic
    /// key or cloud account must not be sent there.
    static func passesThrough(_ key: String, custom: Bool) -> Bool {
        if key == "NODE_EXTRA_CA_CERTS" || key.uppercased().hasSuffix("_PROXY") { return true }
        return !custom && ["ANTHROPIC_", "CLAUDE_CODE_", "AWS_", "GOOGLE_"].contains { key.hasPrefix($0) }
    }

    /// What a CLI child gets: only what it needs from Glide's own environment and the login shell's,
    /// and a PATH that finds node and friends.
    static func environment(for path: String, provider: Provider = .claude) -> [String: String] {
        var env: [String: String] = [:]
        let parent = ProcessInfo.processInfo.environment
        for (key, value) in loginEnvironment.merging(parent, uniquingKeysWith: { $1 }) where passesThrough(key, custom: provider == .custom) {
            env[key] = value
        }
        for key in ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "CLAUDE_CONFIG_DIR"] {
            env[key] = parent[key] ?? loginEnvironment[key]
        }
        if provider == .claude { env.merge(userSignIn(parent.merging(loginEnvironment) { own, _ in own }).env) { $1 } }
        let own = (path as NSString).deletingLastPathComponent
        env["PATH"] = [own, "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", loginPath]
            .filter { !$0.isEmpty }.joined(separator: ":")
        return env
    }

    /// How the user signs in to Claude, when they set it up in Claude Code's settings file. Glide skips that
    /// file so their hooks and permissions stay out, which would skip the sign-in too.
    static func signIn(fromSettings data: Data) -> (env: [String: String], arguments: [String]) {
        guard let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([:], []) }
        let env = (settings["env"] as? [String: String] ?? [:]).filter { passesThrough($0.key, custom: false) }
        let helpers = settings.filter { ["apiKeyHelper", "awsAuthRefresh", "awsCredentialExport"].contains($0.key) }
        guard !helpers.isEmpty, let json = try? JSONSerialization.data(withJSONObject: helpers) else { return (env, []) }
        return (env, ["--settings", String(decoding: json, as: UTF8.self)])
    }

    static func userSignIn(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> (env: [String: String], arguments: [String]) {
        let folder = environment["CLAUDE_CONFIG_DIR"] ?? "\(NSHomeDirectory())/.claude"
        guard let data = FileManager.default.contents(atPath: "\(folder)/settings.json") else { return ([:], []) }
        return signIn(fromSettings: data)
    }

    /// Extra arguments every claude process needs to sign in the way the user does.
    static func signInArguments(_ provider: Provider) -> [String] {
        provider == .claude ? userSignIn(loginEnvironment.merging(ProcessInfo.processInfo.environment) { $1 }).arguments : []
    }

    /// The claude CLI sent to the custom server. A token is always set: without one claude would send the
    /// user's own Claude sign-in to that server.
    static func customEnvironment(url: String, model: String, token: String) -> [String: String] {
        [
            "ANTHROPIC_BASE_URL": url,
            "ANTHROPIC_AUTH_TOKEN": token.isEmpty ? "none" : token,
            "ANTHROPIC_DEFAULT_HAIKU_MODEL": model,
            "ANTHROPIC_SMALL_FAST_MODEL": model,
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
        ]
    }

    // MARK: The custom server's key, kept in the Keychain

    static var customToken: String {
        get { Keychain.read(service: "Glide custom endpoint") }
        set { Keychain.write(newValue, service: "Glide custom endpoint") }
    }
}

/// A secret Glide keeps in the login Keychain, one per service.
enum Keychain {
    private static func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "token"]
    }

    static func read(service: String) -> String {
        var query = query(service)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func write(_ value: String, service: String) {
        SecItemDelete(query(service) as CFDictionary)
        guard !value.isEmpty else { return }
        var query = query(service)
        query[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(query as CFDictionary, nil)
    }
}

/// A CLI's stderr, kept in ~/Library/Logs/Glide so failures can be looked into, with the last line for messages.
final class StderrLog {
    let pipe = Pipe()
    private let url: URL
    private let lock = NSLock()
    private var tail = ""

    init(_ name: String) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Glide")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        url = dir.appendingPathComponent("\(name).log")
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { self?.append(data) }
        }
    }

    var lastLine: String {
        lock.withLock {
            tail.split(separator: "\n").last.map { String($0.trimmingCharacters(in: .whitespaces).prefix(200)) } ?? ""
        }
    }

    /// The last line, or the first `error:` line when the last one is only the CLI's "try '--help'" hint.
    var reason: String {
        let last = lastLine
        guard last.contains("'--help'") else { return last }
        let error = lock.withLock {
            tail.split(separator: "\n").first { $0.lowercased().hasPrefix("error:") }.map { String($0.prefix(200)) }
        }
        return error ?? last
    }

    private func append(_ data: Data) {
        lock.withLock {
            tail = String((tail + String(decoding: data, as: UTF8.self)).suffix(2000))
            let fm = FileManager.default
            // Capped at about 2 MB: one older file is kept beside the current one.
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
                let old = url.deletingPathExtension().appendingPathExtension("old.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }
}

/// Agent Client Protocol (JSON-RPC over stdio), as `agy acp` speaks it, translated to and from the claude
/// stream-json events the rest of Glide already handles.
enum ACP {
    static let arguments = ["acp", "--include-default-customizations=false"]

    /// agy reads files in its workspace without asking, so it gets an empty folder rather than ~/.glide.
    static var workspace: String {
        let dir = Journal.home.appendingPathComponent("antigravity")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir.path
    }

    static func request(_ id: Int, _ method: String, _ params: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
    }

    static func newSession(cwd: String, port: UInt16, token: String, prompt: String) -> [String: Any] {
        [
            "cwd": cwd,
            "mcpServers": [["type": "http", "name": "glide", "url": "http://127.0.0.1:\(port)/mcp/normalized",
                            "headers": [["name": "Authorization", "value": "Bearer \(token)"]]] as [String: Any]],
            "_meta": ["antigravity": ["systemPrompt": ["append": prompt]]],
        ]
    }

    /// Claude message content blocks to ACP prompt blocks. Without `images`, pictures are left out and the model is told.
    static func prompt(_ content: [[String: Any]], images: Bool = true) -> [[String: Any]] {
        var dropped = 0
        var blocks: [[String: Any]] = content.compactMap { block in
            if block["type"] as? String == "document" { return ["type": "text", "text": Attachments.words(of: block)] }
            if let source = block["source"] as? [String: Any] {
                guard images else {
                    dropped += 1
                    return nil
                }
                return ["type": "image", "mimeType": source["media_type"] ?? "image/jpeg", "data": source["data"] ?? ""]
            }
            return block["type"] as? String == "text" ? block : nil
        }
        if dropped > 0 {
            blocks.append(["type": "text", "text": "(Glide left out \(dropped) picture\(dropped == 1 ? "" : "s") from this message: this session cannot take pictures, so you cannot see the screen or anything the user attached. If the request needs them, say so.)"])
        }
        return blocks
    }

    /// Whether agy's initialize reply says prompts may hold images. The protocol treats a missing value as no.
    static func takesImages(_ result: Any?) -> Bool {
        let capabilities = (result as? [String: Any])?["agentCapabilities"] as? [String: Any]
        return (capabilities?["promptCapabilities"] as? [String: Any])?["image"] as? Bool ?? false
    }

    /// Only Glide's own tools may run. Everything else agy asks about (shell, edits, reading outside its folder) is refused.
    static func permissionReply(_ message: [String: Any]) -> [String: Any] {
        let params = message["params"] as? [String: Any] ?? [:]
        let call = params["toolCall"] as? [String: Any] ?? [:]
        let glide = call["name"] as? String == "call_mcp_tool" && (call["rawInput"] as? [String: Any])?["ServerName"] as? String == "glide"
        let options = params["options"] as? [[String: Any]] ?? []
        let pick = options.first { ($0["kind"] as? String ?? "") == (glide ? "allow_once" : "reject_once") }
        let outcome: [String: Any] = pick.map { ["outcome": "selected", "optionId": $0["optionId"] ?? ""] } ?? ["outcome": "cancelled"]
        return ["jsonrpc": "2.0", "id": message["id"] ?? NSNull(), "result": ["outcome": outcome]]
    }

    /// A `session/update` as the claude event Agent.handle understands, or nil.
    static func event(_ update: [String: Any]) -> [String: Any]? {
        switch update["sessionUpdate"] as? String {
        case "tool_call":
            let raw = update["rawInput"] as? [String: Any] ?? [:]
            let glide = raw["ServerName"] as? String == "glide"
            let name = glide ? "mcp__glide__\(raw["ToolName"] as? String ?? "")" : update["name"] as? String ?? update["title"] as? String ?? "tool"
            let block: [String: Any] = ["type": "tool_use", "id": update["toolCallId"] ?? "", "name": name,
                                        "input": glide ? raw["Arguments"] ?? [:] : raw]
            return ["type": "assistant", "message": ["content": [block]]]
        case "tool_call_update" where ["failed", "completed"].contains(update["status"] as? String ?? ""):
            let failed = update["status"] as? String == "failed"
            let text = (update["content"] as? [[String: Any]] ?? [])
                .compactMap { ($0["content"] as? [String: Any])?["text"] as? String }.joined(separator: " ")
            return ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": update["toolCallId"] ?? "",
                                                             "is_error": failed, "content": text.isEmpty && failed ? "failed" : text] as [String: Any]]]]
        case "agent_thought_chunk":
            guard let text = (update["content"] as? [String: Any])?["text"] as? String, !text.isEmpty else { return nil }
            return Activity.streamEvent(.thinking(text))
        case "plan":
            let entries = (update["entries"] as? [[String: Any]] ?? []).compactMap { entry -> String? in
                guard let text = entry["content"] as? String, !text.isEmpty else { return nil }
                return entry["status"] as? String == "completed" ? "✓ \(text)" : text
            }
            return ["type": "system", "subtype": "plan", "entries": entries]
        case "usage_update":
            return ["type": "assistant", "message": ["content": [[String: Any]](), "usage": ["input_tokens": update["used"] ?? 0]]]
        default:
            return nil
        }
    }

    /// The reply to a `session/prompt` as a claude result event.
    static func result(_ response: [String: Any], text: String) -> [String: Any] {
        if let error = response["error"] as? [String: Any] {
            let why = error["message"] as? String ?? "unknown error"
            return ["type": "result", "is_error": true, "result": "Antigravity could not finish: \(why)"]
        }
        let result = response["result"] as? [String: Any] ?? [:]
        let u = result["usage"] as? [String: Any] ?? [:]
        let reason = result["stopReason"] as? String ?? ""
        let failed = ["refusal", "max_tokens", "max_turn_requests"].contains(reason)
        return [
            "type": "result", "is_error": failed, "subtype": reason,
            "result": failed && text.isEmpty ? "Antigravity could not finish (\(reason))." : text,
            "usage": ["input_tokens": u["inputTokens"] ?? 0, "output_tokens": u["outputTokens"] ?? 0,
                      "cache_read_input_tokens": u["cachedReadTokens"] ?? 0, "cache_creation_input_tokens": u["cachedWriteTokens"] ?? 0],
        ]
    }
}
