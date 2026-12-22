import Foundation

/// The ChatGPT plan as a second brain (beta), through the official Codex CLI: `codex app-server`, JSON-RPC over stdio.
/// Codex gets only Glide's own MCP server. Its shell, edits, web search, apps, plugins, hooks, memories, helper agents
/// and every other MCP server are off, and Glide refuses to start it when it cannot prove that. The sign-in stays in
/// Codex: Glide never opens its files and only asks `codex login status`.
enum Codex {
    static let name = "ChatGPT (Codex)"

    /// Codex versions whose feature list was read for this. Any other version is refused: an update could add a tool.
    static let checkedVersions = ["codex-cli 0.172.", "codex-cli 0.179."]

    /// Features that give Codex a tool of its own. All of them must report off before it starts.
    static let tools: Set<String> = [
        "shell_tool", "apps", "plugins", "browser_use", "browser_use_external", "browser_use_full_cdp_access", "computer_use",
        "in_app_browser", "image_generation", "view_image", "multi_agent", "multi_agent_v2", "memories", "hooks", "goals",
        "tool_suggest", "web_search_request", "web_search_cached", "standalone_web_search", "js_repl", "code_mode",
        "sleep_tool", "skill_search", "in_app_local_automation",
    ]
    /// A feature that is new in a later version is switched off too when its name says it is a tool.
    private static let toolWords = ["shell", "browser", "computer_use", "web_search", "multi_agent", "plugin", "apps", "exec", "code_mode",
                                    "js_repl", "automation", "agent_message"]
    /// With the shell off Codex still lists these as on, and a live check found no shell then. Only for a checked version.
    private static let shellHelpers: Set<String> = ["unified_exec"]

    static var workspace: String {
        let dir = Journal.home.appendingPathComponent("codex")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir.path
    }

    struct Refusal: Error, LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    // MARK: Features

    /// Each feature in `codex features list` and whether it is on. A row that cannot be read counts as on.
    static func parseFeatures(_ text: String) -> [String: Bool] {
        var found: [String: Bool] = [:]
        for row in text.split(separator: "\n") {
            let words = row.split(whereSeparator: \.isWhitespace)
            guard let name = words.first, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { continue }
            found[String(name)] = words.last != "false"
        }
        return found
    }

    /// The features to switch off: every known tool this Codex lists, and any listed feature that is named like one.
    static func featuresToDisable(_ listed: [String: Bool]) -> [String] {
        listed.keys.filter { tools.contains($0) || toolWords.contains(where: $0.contains) }.sorted()
    }

    static func disableArguments(_ features: [String]) -> [String] { features.flatMap { ["--disable", $0] } }

    /// What is still on after the flags, which means Codex must not start. Empty when it is safe.
    static func offenders(listed: [String: Bool], requested: [String], version: String) -> [String] {
        guard listed["shell_tool"] == false else { return ["shell_tool"] }
        let checked = checkedVersions.contains { version.hasPrefix($0) }
        return requested.filter { listed[$0] != false && !(checked && shellHelpers.contains($0)) }.sorted()
    }

    // MARK: Servers

    private static let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")

    /// The MCP servers in `codex mcp list --json`, with whether each is on. Nil when the list cannot be read or a name
    /// could not be switched off safely.
    static func servers(_ json: String) -> [String: Bool]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] else { return nil }
        var found: [String: Bool] = [:]
        for row in rows {
            guard let name = row["name"] as? String, !name.isEmpty, name.unicodeScalars.allSatisfy(plain.contains) else { return nil }
            found[name] = row["enabled"] as? Bool ?? true
        }
        return found
    }

    /// Glide's own server is the only one allowed on.
    static func onlyGlide(_ servers: [String: Bool]) -> Bool {
        servers["glide"] == true && servers.allSatisfy { $0.key == "glide" || !$0.value }
    }

    /// The flags that start Codex. Strict config makes a setting this version does not know an error, not a no-op.
    static func arguments(disabled: [String], otherServers: [String], port: UInt16) -> [String] {
        ["app-server", "--strict-config"] + disableArguments(disabled) + [
            "-c", "web_search=\"disabled\"", "-c", "model_provider=\"openai\"", "-c", "approval_policy=\"never\"",
            "-c", "sandbox_mode=\"read-only\"", "-c", "project_doc_max_bytes=0",
            "-c", "mcp_servers.glide.url=\"http://127.0.0.1:\(port)/mcp\"",
            "-c", "mcp_servers.glide.bearer_token_env_var=\"GLIDE_MCP_TOKEN\"",
            "-c", "mcp_servers.glide.default_tools_approval_mode=\"approve\"",
            "-c", "mcp_servers.glide.startup_timeout_sec=30", "-c", "mcp_servers.glide.tool_timeout_sec=600",
        ] + otherServers.sorted().flatMap { ["-c", "mcp_servers.\($0).enabled=false"] }
    }

    // MARK: Environment

    /// No API keys and nothing else Codex does not need. The token for Glide's server is the only secret added.
    static func environment(path: String, token: String, parent: [String: String], loginPath: String) -> [String: String] {
        let keep: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "CODEX_HOME", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY",
                                 "https_proxy", "http_proxy", "no_proxy", "ALL_PROXY", "all_proxy", "SSL_CERT_FILE", "SSL_CERT_DIR"]
        var env = parent.filter { keep.contains($0.key) }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent().path
        env["PATH"] = [(path as NSString).deletingLastPathComponent, real, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", loginPath]
            .filter { !$0.isEmpty }.joined(separator: ":")
        env["GLIDE_MCP_TOKEN"] = token
        return env
    }

    /// The one environment for every Codex command and for the app-server: the login shell's, with Glide's own on top.
    /// A CODEX_HOME set only in a shell profile must reach the checks too, or they would prove a different config.
    static func commandEnvironment(path: String, login: [String: String] = Providers.loginEnvironment,
                                   parent: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        environment(path: path, token: "", parent: login.merging(parent) { $1 }, loginPath: login["PATH"] ?? "")
    }

    // MARK: Sign-in

    enum SignIn: Equatable { case chatgpt, apiKey, signedOut, unknown }

    /// `codex login status` prints one line, and exits with 0 only when signed in.
    static func signIn(output: String, status: Int32) -> SignIn {
        let text = output.lowercased()
        if text.contains("not logged in") { return .signedOut }
        guard status == 0 else { return .unknown }
        if text.contains("chatgpt") { return .chatgpt }
        return text.contains("api key") ? .apiKey : .unknown
    }

    // MARK: Running commands

    /// Lets a stop end the checks: the command running is killed, and none starts after it.
    final class Cancel: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var running: Process?

        var isCancelled: Bool { lock.withLock { cancelled } }

        func cancel() {
            let p = lock.withLock { () -> Process? in
                cancelled = true
                return running
            }
            if let p { Self.kill(p) }
        }

        private static func kill(_ p: Process) {
            guard p.isRunning else { return }
            killpg(p.processIdentifier, SIGKILL)
            Darwin.kill(p.processIdentifier, SIGKILL)
        }

        /// The command now running, or nil once it ended. False, and the command killed, when already cancelled.
        fileprivate func track(_ p: Process?) -> Bool {
            let go = lock.withLock { () -> Bool in
                if !cancelled { running = p }
                return !cancelled
            }
            if !go, let p { Self.kill(p) }
            return go
        }
    }

    /// A short Codex command: what it printed and how it ended, or nil when it did not start, took longer than `seconds`
    /// or was cancelled.
    static func run(_ path: String, _ arguments: [String], within seconds: Double = 10, env: [String: String]? = nil,
                    cancel: Cancel? = nil) -> (text: String, status: Int32)? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.environment = env ?? commandEnvironment(path: path)
        // The folder the app-server runs in, so a project config there is proved too.
        p.currentDirectoryURL = URL(fileURLWithPath: workspace)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        guard cancel?.track(p) ?? true else { return nil }
        defer { _ = cancel?.track(nil) }
        guard let data = Providers.output(of: p, out, within: seconds), cancel?.isCancelled != true else { return nil }
        return (String(decoding: data, as: UTF8.self), p.terminationStatus)
    }

    /// Whether Codex is signed in with a ChatGPT plan. Never reads Codex's own files.
    static func signIn(path: String, env: [String: String]? = nil, cancel: Cancel? = nil) -> SignIn {
        guard let r = run(path, ["login", "status"], env: env, cancel: cancel) else { return .unknown }
        return signIn(output: r.text, status: r.status)
    }

    private static let lock = NSLock()
    private static var proven: (key: String, arguments: [String], at: Date)?

    /// What a proof holds for: the same binary, port, environment and config files. A Codex update replaces the binary.
    /// The system and managed files are the paths named in Codex 0.172's own binary.
    static func proofKey(path: String, port: UInt16, env: [String: String], workspace: String = Codex.workspace) -> String {
        func stamp(_ file: String) -> Double {
            ((try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        }
        let binary = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let home = env["CODEX_HOME"] ?? "\(env["HOME"] ?? NSHomeDirectory())/.codex"
        let vars = env.filter { $0.key != "GLIDE_MCP_TOKEN" }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let configs = ["\(home)/config.toml", "\(home)/managed_config.toml", "/etc/codex/config.toml", "/etc/codex/managed_config.toml",
                       "/etc/codex/requirements.toml", "\(workspace)/.codex/config.toml"]
        return ([path, binary, "\(stamp(binary))", "\(port)"] + configs.map { "\(stamp($0))" } + vars).joined(separator: "\n")
    }

    /// The flags of a proof under ten minutes old for exactly this start, without running anything.
    static func cached(path: String, port: UInt16, env: [String: String]) -> [String]? {
        let key = proofKey(path: path, port: port, env: env)
        guard let kept = lock.withLock({ proven }), kept.key == key, Date().timeIntervalSince(kept.at) < 600 else { return nil }
        return kept.arguments
    }

    /// After a start that failed, so the next one checks everything again, the sign-in too.
    static func forget() { lock.withLock { proven = nil } }

    /// The flags to start Codex with, after proving that its tools are off. Runs commands for up to a minute: never on
    /// the main thread or Agent's queue. The proof is kept for ten minutes, and dropped when the binary, the environment
    /// or Codex's config file changes. Every command gets `env`, the environment the app-server gets too.
    static func prepare(path: String, port: UInt16, env: [String: String], cancel: Cancel? = nil,
                        signedIn: (String, [String: String]?, Cancel?) -> SignIn = Codex.signIn(path:env:cancel:)) throws -> [String] {
        if let kept = cached(path: path, port: port, env: env) { return kept }
        let key = proofKey(path: path, port: port, env: env)
        func run(_ arguments: [String], within seconds: Double = 10) -> String? {
            Codex.run(path, arguments, within: seconds, env: env, cancel: cancel)?.text
        }
        guard let version = run(["--version"])?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty else {
            throw Refusal("Codex did not answer, so Glide did not start it.")
        }
        guard checkedVersions.contains(where: version.hasPrefix) else {
            throw Refusal("Glide is checked with Codex 0.172 and 0.179, not \(version). Update Glide, or install a checked Codex, then try again.")
        }
        switch signedIn(path, env, cancel) {
        case .chatgpt: break
        case .apiKey: throw Refusal("Codex is signed in with an API key, which is charged per use. Run `codex login` and choose ChatGPT.")
        case .signedOut: throw Refusal("Codex is not signed in. Run `codex login` in Terminal and choose ChatGPT.")
        case .unknown: throw Refusal("Glide could not tell if Codex is signed in. Run `codex login status` in Terminal.")
        }

        guard let before = run(["features", "list"]) else { throw Refusal("Glide could not read Codex's features, so it did not start it.") }
        let requested = featuresToDisable(parseFeatures(before))
        guard parseFeatures(before)["shell_tool"] != nil else { throw Refusal("This version of Codex is not supported. Update Codex and try again.") }
        let flags = disableArguments(requested)
        guard let after = run(flags + ["features", "list"]) else { throw Refusal("Glide could not read Codex's features, so it did not start it.") }
        let on = offenders(listed: parseFeatures(after), requested: requested, version: version)
        guard on.isEmpty else {
            throw Refusal("Glide could not switch off Codex's own tools (\(on.joined(separator: ", "))), so it did not start it.")
        }
        guard let listed = run(flags + ["mcp", "list", "--json"], within: 20), let others = servers(listed), others["glide"] == nil else {
            throw Refusal("Glide could not read or switch off the MCP servers in Codex (or one is named glide), so it did not start it.")
        }
        // One that is off already is left alone: Codex rejects an override for a server it only knows from a plugin.
        let arguments = arguments(disabled: requested, otherServers: others.filter(\.value).map(\.key), port: port)
        // The same flags again: only Glide's server may be on, whatever the user's own Codex settings say.
        let listFlags = arguments.filter { $0 != "app-server" && $0 != "--strict-config" }
        guard let check = run(listFlags + ["mcp", "list", "--json"], within: 20), let now = servers(check), onlyGlide(now)
        else { throw Refusal("Glide could not switch off the other MCP servers in Codex, so it did not start it.") }
        guard cancel?.isCancelled != true else { throw Refusal("Stopped.") }
        lock.withLock { proven = (key, arguments, Date()) }
        return arguments
    }

    // MARK: Messages

    static func request(_ id: Int, _ method: String, _ params: [String: Any]) -> [String: Any] {
        ["id": id, "method": method, "params": params]
    }

    /// Claude message content blocks as Codex input: pictures as data addresses, then the words.
    static func input(_ content: [[String: Any]]) -> [[String: Any]] {
        content.compactMap { block in
            if block["type"] as? String == "document" {
                return ["type": "text", "text": Attachments.words(of: block), "text_elements": [Any]()]
            }
            if let source = block["source"] as? [String: Any] {
                let type = source["media_type"] as? String ?? "image/jpeg"
                return ["type": "image", "url": "data:\(type);base64,\(source["data"] as? String ?? "")"]
            }
            guard block["type"] as? String == "text", let text = block["text"] as? String else { return nil }
            return ["type": "text", "text": text, "text_elements": [Any]()]
        }
    }

    /// The reply to a turn as a claude result event.
    static func result(status: String, error: String?, text: String, usage: [String: Int]) -> [String: Any] {
        let failed = status == "failed"
        let message = failed ? "\(name) could not finish: \(error ?? "request failed")" : text
        return ["type": "result", "is_error": failed, "subtype": status, "result": message, "usage": usage]
    }

    /// A finished Glide tool call as the claude event Agent.handle understands.
    static func toolResult(_ item: [String: Any]) -> [String: Any] {
        let failed = item["status"] as? String == "failed" || item["error"] is [String: Any]
        let result = item["result"] as? [String: Any]
        var text = (result?["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: " ")
        if text.isEmpty, failed { text = (item["error"] as? [String: Any])?["message"] as? String ?? "failed" }
        return ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": item["id"] ?? "", "is_error": failed, "content": text] as [String: Any]]]]
    }
}

/// One conversation with `codex app-server`: the requests Glide sends and what the replies and events mean.
/// It only decides; Agent does the writing, the showing and the killing, on its own queue.
final class CodexLink {
    enum Out {
        /// A message for Codex's stdin.
        case send([String: Any])
        case text(String)
        case thinking(String)
        /// A tool call starts: what was written before it is shown first.
        case sayReply
        /// An event in the claude shape that Agent.handle already understands.
        case event([String: Any])
        /// The turn ended. `remaining` is how many prompts still wait to run after it.
        case finished(status: String, error: String?, usage: [String: Int], remaining: Int)
        /// A message that missed the turn it steered, after that turn was reported finished. It is dropped, not run:
        /// a turn of its own would act with the task already ended and nothing on screen to stop it.
        case missed(String)
        /// Stop everything: Codex did something Glide does not allow.
        case fail(String)
    }

    /// Item kinds that are only words. Anything else is a tool, and ends the request.
    static let textOnly: Set<String> = ["userMessage", "agentMessage", "reasoning", "plan", "contextCompaction"]
    /// How long Codex may be silent while it is not waiting for one of Glide's tools.
    static let silence: TimeInterval = 120
    /// How long initialize, account/read and thread/start may take together. Above Glide's own MCP startup limit of 30 s,
    /// which thread/start can wait on.
    static let handshake: TimeInterval = 60
    /// The reasoning efforts Codex models take. Any other setting is left out, so Codex uses the model's own.
    static let efforts: Set<String> = ["low", "medium", "high"]
    static let missedMessage = "Your message came after the task ended. Send it again."

    private enum Kind { case initialize, account, thread, turn, steer([[String: Any]]), other }

    private let cwd: String, model: String, effort: String?, instructions: String
    private var began: Date?
    /// The last turn that ended: turn/completed can arrive before the turn/start reply, which must not bring it back.
    private var ended: String?
    private var next = 0
    private var asked: [Int: Kind] = [:]
    private var waiting: [[[String: Any]]] = []
    private(set) var thread: String?
    private(set) var turn: String?
    private var starting = false
    private var cancelled = false
    private var tools: Set<String> = []
    private var streamed: Set<String> = []
    private var total: [String: Int] = [:]
    private var used: [String: Int] = [:]
    private var lastError: String?
    private(set) var lastEvent = Date()

    init(cwd: String, model: String, effort: String, instructions: String) {
        self.cwd = cwd
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.effort = Self.efforts.contains(effort) ? effort : nil
        self.instructions = instructions
    }

    /// A prompt waiting for the thread counts: the handshake is then what it waits on.
    var busy: Bool { turn != nil || starting || (thread == nil && !waiting.isEmpty) }

    /// Codex has said nothing for too long, while none of Glide's tools is running, or its handshake never finished: it is stuck.
    func stalled(now: Date = Date()) -> Bool {
        if thread == nil, let began, now.timeIntervalSince(began) > Self.handshake { return true }
        return busy && tools.isEmpty && now.timeIntervalSince(lastEvent) > Self.silence
    }

    private func ask(_ method: String, _ params: [String: Any], _ kind: Kind) -> Out {
        next += 1
        asked[next] = kind
        return .send(Codex.request(next, method, params))
    }

    func begin() -> [Out] {
        lastEvent = Date()
        began = lastEvent
        return [ask("initialize", ["clientInfo": ["name": "glide", "title": "Glide", "version": "1"], "capabilities": ["experimentalApi": true]], .initialize)]
    }

    /// A prompt from the user: now when Codex is idle, steering the running turn, or after the thread is ready.
    func prompt(_ content: [[String: Any]]) -> [Out] {
        let input = Codex.input(content)
        cancelled = false
        guard thread != nil, !starting else { waiting.append(input); return [] }
        if let turn, let thread {
            return [ask("turn/steer", ["threadId": thread, "expectedTurnId": turn, "input": input], .steer(input))]
        }
        return startTurn(input)
    }

    /// The user pressed Stop: the running turn ends, and nothing queued runs.
    func interrupt() -> [Out] {
        waiting = []
        cancelled = true
        guard let thread, let turn else { return [] }
        return [ask("turn/interrupt", ["threadId": thread, "turnId": turn], .other)]
    }

    private func startTurn(_ input: [[String: Any]]) -> [Out] {
        guard let thread else { return [] }
        starting = true
        used = [:]
        lastEvent = Date()
        var params: [String: Any] = ["threadId": thread, "input": input]
        if let effort { params["effort"] = effort }
        return [ask("turn/start", params, .turn)]
    }

    private func startThread() -> Out {
        var params: [String: Any] = ["modelProvider": "openai", "ephemeral": true, "cwd": cwd, "sandbox": "read-only", "approvalPolicy": "never",
                                     "environments": [Any](), "baseInstructions": instructions, "config": ["web_search": "disabled"]]
        if !model.isEmpty { params["model"] = model }
        return ask("thread/start", params, .thread)
    }

    func receive(_ m: [String: Any]) -> [Out] {
        lastEvent = Date()
        guard let method = m["method"] as? String else { return answer(m) }
        if let id = m["id"] {
            // Codex asks for permission to use something. The answer is always no, and the request ends.
            return [.send(["id": id, "error": ["code": -32601, "message": "Not supported"] as [String: Any]]),
                    .fail("\(Codex.name) tried to use something Glide does not allow, so I stopped.")]
        }
        let p = m["params"] as? [String: Any] ?? [:]
        guard p["threadId"] as? String == thread, thread != nil else { return [] }
        switch method {
        case "turn/started":
            if let id = (p["turn"] as? [String: Any])?["id"] as? String, id != ended { turn = id }
            return []
        case "item/started":
            return itemStarted(p["item"] as? [String: Any] ?? [:])
        case "item/completed":
            return itemCompleted(p["item"] as? [String: Any] ?? [:])
        case "item/agentMessage/delta":
            let delta = p["delta"] as? String ?? ""
            if let id = p["itemId"] as? String { streamed.insert(id) }
            return delta.isEmpty ? [] : [.text(delta)]
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            let delta = p["delta"] as? String ?? ""
            return delta.isEmpty ? [] : [.thinking(delta)]
        case "thread/tokenUsage/updated":
            return tokens(p["tokenUsage"] as? [String: Any] ?? [:])
        case "error":
            if p["willRetry"] as? Bool != true { lastError = (p["error"] as? [String: Any])?["message"] as? String }
            return []
        case "turn/completed":
            return completed(p["turn"] as? [String: Any] ?? [:])
        default:
            return []
        }
    }

    private func answer(_ m: [String: Any]) -> [Out] {
        guard let id = m["id"] as? Int, let kind = asked.removeValue(forKey: id) else { return [] }
        let failure = (m["error"] as? [String: Any]).map { "\(Codex.name): \((($0["message"] as? String) ?? "request failed").prefix(160))" }
        let result = m["result"] as? [String: Any]
        switch kind {
        case .initialize:
            guard failure == nil else { return [.fail(failure ?? "")] }
            return [.send(["method": "initialized", "params": [String: Any]()]), ask("account/read", ["refreshToken": false], .account)]
        case .account:
            // An API key would be charged per request, which is not the plan that was chosen.
            guard (result?["account"] as? [String: Any])?["type"] as? String == "chatgpt" else {
                return [.fail("Codex is not signed in with ChatGPT. Run `codex login` in Terminal.")]
            }
            return [startThread()]
        case .thread:
            guard let id = (result?["thread"] as? [String: Any])?["id"] as? String else { return [.fail(failure ?? "\(Codex.name) did not start.")] }
            // Codex must have taken the safe settings, or it is not started.
            guard result?["approvalPolicy"] as? String == "never", (result?["sandbox"] as? [String: Any])?["type"] as? String == "readOnly" else {
                return [.fail("Codex did not accept the safe settings, so I stopped.")]
            }
            thread = id
            guard !waiting.isEmpty else { return [] }
            return startTurn(waiting.removeFirst())
        case .turn:
            let id = (result?["turn"] as? [String: Any])?["id"] as? String
            // That turn already ended, and `starting` may belong to the next one by now.
            if let id, id == ended { return [] }
            starting = false
            guard let id else { return [.fail(failure ?? "\(Codex.name) did not start.")] }
            turn = id
            guard cancelled, let thread else { return [] }
            return [ask("turn/interrupt", ["threadId": thread, "turnId": id], .other)]
        case .steer(let input):
            // The turn ended just as the message arrived: it runs as the next turn instead.
            guard failure != nil, !cancelled else { return [] }
            // turn/completed came first and already reported nothing waiting, so nothing would start it.
            guard turn == nil, !starting else { waiting.append(input); return [] }
            return [.missed(Self.missedMessage)]
        case .other:
            return []
        }
    }

    private func itemStarted(_ item: [String: Any]) -> [Out] {
        let kind = item["type"] as? String ?? ""
        if kind == "mcpToolCall" {
            guard item["server"] as? String == "glide" else { return [.fail("\(Codex.name) tried to use a tool that is not Glide's, so I stopped.")] }
            let id = item["id"] as? String ?? ""
            tools.insert(id)
            let tool = item["tool"] as? String ?? ""
            let block: [String: Any] = ["type": "tool_use", "id": id, "name": "mcp__glide__\(tool)", "input": item["arguments"] as? [String: Any] ?? [:]]
            return [.sayReply, .event(["type": "assistant", "message": ["content": [block]]])]
        }
        guard Self.textOnly.contains(kind) else { return [.fail("\(Codex.name) tried to use a tool, so I stopped.")] }
        return []
    }

    private func itemCompleted(_ item: [String: Any]) -> [Out] {
        switch item["type"] as? String {
        case "mcpToolCall":
            tools.remove(item["id"] as? String ?? "")
            return [.event(Codex.toolResult(item))]
        case "agentMessage":
            // A message that came whole, without pieces.
            guard let id = item["id"] as? String, !streamed.contains(id), let text = item["text"] as? String, !text.isEmpty else { return [] }
            return [.text(text)]
        default:
            return []
        }
    }

    /// Token counts: this turn's use from the thread's running total, and the size of the last request as the context.
    private func tokens(_ usage: [String: Any]) -> [Out] {
        let last = usage["last"] as? [String: Any] ?? [:]
        let now = usage["total"] as? [String: Any] ?? [:]
        func number(_ d: [String: Any], _ key: String) -> Int { d[key] as? Int ?? 0 }
        let cached = number(now, "cachedInputTokens"), input = number(now, "inputTokens"), output = number(now, "outputTokens")
        used["input_tokens", default: 0] += max(0, input - cached - (total["input"] ?? 0))
        used["cache_read_input_tokens", default: 0] += max(0, cached - (total["cached"] ?? 0))
        used["output_tokens", default: 0] += max(0, output - (total["output"] ?? 0))
        total = ["input": input - cached, "cached": cached, "output": output]
        return [.event(["type": "assistant", "message": ["content": [[String: Any]](), "usage": ["input_tokens": number(last, "inputTokens")]]])]
    }

    private func completed(_ finished: [String: Any]) -> [Out] {
        if let id = finished["id"] as? String, let turn, id != turn { return [] }
        let status = finished["status"] as? String ?? "completed"
        let error = (finished["error"] as? [String: Any])?["message"] as? String ?? lastError
        ended = finished["id"] as? String ?? turn
        turn = nil
        starting = false
        tools = []
        streamed = []
        lastError = nil
        var more: [Out] = []
        if status != "failed", !cancelled, !waiting.isEmpty { more = startTurn(waiting.removeFirst()) } else { waiting = [] }
        return [.finished(status: status, error: error, usage: used, remaining: waiting.count + (more.isEmpty ? 0 : 1))] + more
    }
}
