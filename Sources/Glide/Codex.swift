import Foundation
import os

/// The ChatGPT plan as a second brain (beta), through the official Codex CLI: `codex app-server`, JSON-RPC over stdio.
/// Codex gets only Glide's own MCP server. Its shell, edits, web search, apps, plugins, hooks, memories, helper agents
/// and every other MCP server are off, and Glide refuses to start it when it cannot prove that. The sign-in stays in
/// Codex: Glide never opens its files and only asks `codex login status`.
enum Codex {
    static let name = "ChatGPT (Codex)"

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
    /// With the shell off Codex still lists these as on, and a live check found no shell then.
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
            guard let name = words.first, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) }) else { continue }
            found[String(name)] = words.last != "false"
        }
        return found
    }

    /// The features to switch off: every known tool this Codex lists, and any listed feature that is named like one.
    /// `code_mode_host` stays: models that only call tools through `exec` reach Glide's own tools with it, and with it
    /// off every call answers "code-mode host is disabled".
    static func featuresToDisable(_ listed: [String: Bool]) -> [String] {
        listed.keys.filter { $0 != "code_mode_host" && (tools.contains($0) || toolWords.contains(where: $0.contains)) }.sorted()
    }

    static func disableArguments(_ features: [String]) -> [String] { features.flatMap { ["--disable", $0] } }

    /// What is still on after the flags, which means Codex must not start. Empty when it is safe.
    static func offenders(listed: [String: Bool], requested: [String]) -> [String] {
        guard listed["shell_tool"] == false else { return ["shell_tool"] }
        return requested.filter { listed[$0] != false && !shellHelpers.contains($0) }.sorted()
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
            // The user's own program, which Codex would run after every turn.
            "-c", "notify=[]",
            "-c", "mcp_servers.glide.url=\"http://127.0.0.1:\(port)/mcp\"",
            "-c", "mcp_servers.glide.bearer_token_env_var=\"GLIDE_MCP_TOKEN\"",
            "-c", "mcp_servers.glide.default_tools_approval_mode=\"approve\"",
            "-c", "mcp_servers.glide.startup_timeout_sec=30", "-c", "mcp_servers.glide.tool_timeout_sec=600",
        ] + otherServers.sorted().flatMap { ["-c", "mcp_servers.\($0).enabled=false"] }
    }

    // MARK: Environment

    /// No API keys and nothing else Codex does not need. The token for Glide's server is the only secret added.
    static func environment(path: String, token: String, parent: [String: String], loginPath: String) -> [String: String] {
        let keep: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "CODEX_HOME",
                                 "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "no_proxy", "ALL_PROXY", "all_proxy",
                                 "SSL_CERT_FILE", "SSL_CERT_DIR", "CODEX_CA_CERTIFICATE"]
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
        let env = environment(path: path, token: "", parent: login.merging(parent) { $1 }, loginPath: login["PATH"] ?? "")
        return Providers.withProxy(env.merging(Providers.textEncoding(for: env)) { $1 })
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
        func track(_ p: Process?) -> Bool {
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
                    cancel: Cancel? = nil, withErrors: Bool = false) -> (text: String, status: Int32)? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.environment = env ?? commandEnvironment(path: path)
        // The folder the app-server runs in, so a project config there is proved too.
        p.currentDirectoryURL = URL(fileURLWithPath: workspace)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = withErrors ? out : FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        guard cancel?.track(p) ?? true else { return nil }
        defer { _ = cancel?.track(nil) }
        guard let data = Providers.output(of: p, out, within: seconds), cancel?.isCancelled != true else { return nil }
        return (String(decoding: data, as: UTF8.self), p.terminationStatus)
    }

    /// Whether Codex is signed in with a ChatGPT plan. Never reads Codex's own files.
    static func signIn(path: String, env: [String: String]? = nil, cancel: Cancel? = nil) -> SignIn {
        // `login status` prints its line to stderr.
        guard let r = run(path, ["login", "status"], env: env, cancel: cancel, withErrors: true) else { return .unknown }
        return signIn(output: r.text, status: r.status)
    }

    private static let lock = NSLock()
    /// By proof key: the agent and the hands-free gate start Codex on different ports, and both proofs are kept.
    private static var proven: [String: (arguments: [String], at: Date)] = [:]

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
        guard let kept = lock.withLock({ proven[key] }), Date().timeIntervalSince(kept.at) < 600 else { return nil }
        return kept.arguments
    }

    /// After a start that failed, so the next one checks everything again, the sign-in too.
    static func forget() { lock.withLock { proven = [:] } }

    private static let otherWay = "Update Codex, or pick another AI in Settings > AI."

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
        guard let version = run(["--version"]), !version.isEmpty else {
            throw Refusal("Codex did not answer, so Glide did not start it. \(otherWay)")
        }
        switch signedIn(path, env, cancel) {
        case .chatgpt: break
        case .apiKey: throw Refusal(FriendlyError.codexPaidKey)
        case .signedOut: throw Refusal(FriendlyError.codexSignedOut)
        case .unknown: throw Refusal("Glide could not tell if Codex is signed in, so it did not start it. Check it in Settings > AI, then try again.")
        }

        // The user gets the plain sentence; which step failed goes to the log.
        func refuse(_ sentence: String, _ detail: String) -> Refusal {
            if cancel?.isCancelled != true { VoiceLog.add("Codex not started: \(detail)") }
            return Refusal("\(sentence) \(otherWay)")
        }
        let unread = "Glide could not check which tools Codex has, so it did not start it."
        guard let before = run(["features", "list"]) else { throw refuse(unread, "features list did not answer") }
        let requested = featuresToDisable(parseFeatures(before))
        guard parseFeatures(before)["shell_tool"] != nil else { throw refuse("Glide does not work with this version of Codex.", "no shell_tool in \(version)") }
        let flags = disableArguments(requested)
        guard let after = run(flags + ["features", "list"]) else { throw refuse(unread, "features list with flags did not answer") }
        let on = offenders(listed: parseFeatures(after), requested: requested)
        guard on.isEmpty else {
            throw refuse("Glide could not switch off Codex's own tools, so it did not start it.", "still on: \(on.joined(separator: ", "))")
        }
        guard let listed = run(flags + ["mcp", "list", "--json"], within: 20), let others = servers(listed) else {
            throw refuse(unread, "mcp list did not answer, or a server's name can't be switched off")
        }
        guard others["glide"] == nil else {
            throw Refusal("Codex already has a tool server named \"glide\", which Glide needs for itself. Remove or rename it in Codex's settings, then try again.")
        }
        // One that is off already is left alone: Codex rejects an override for a server it only knows from a plugin.
        let arguments = arguments(disabled: requested, otherServers: others.filter(\.value).map(\.key), port: port)
        // The same flags again: only Glide's server may be on, whatever the user's own Codex settings say.
        let listFlags = arguments.filter { $0 != "app-server" && $0 != "--strict-config" }
        guard let check = run(listFlags + ["mcp", "list", "--json"], within: 20), let now = servers(check), onlyGlide(now)
        else { throw refuse("Glide could not switch off the other tools added to Codex, so it did not start it.", "another MCP server stayed on") }
        guard cancel?.isCancelled != true else { throw Refusal("Stopped.") }
        lock.withLock {
            proven = proven.filter { Date().timeIntervalSince($0.value.at) < 600 }
            proven[key] = (arguments, Date())
        }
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

    /// The words inside an error. OpenAI's answers can arrive as JSON written into the message, a few levels deep.
    static func readable(_ raw: String, depth: Int = 0) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard depth < 4, text.hasPrefix("{"), let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return text }
        let inner = (json["error"] as? [String: Any])?["message"] ?? json["error"] ?? json["message"] ?? json["detail"]
        guard let inner = inner as? String, !inner.isEmpty else { return text }
        return readable(inner, depth: depth + 1)
    }

    /// The message of an `error` object, in plain words where Glide knows them.
    static func failure(_ error: [String: Any]) -> String {
        let said = readable(error["message"] as? String ?? "request failed")
        return FriendlyError.known(said, for: .codex) ?? "\(name): \(said.prefix(160))"
    }

    /// A page of a `model/list` reply, and where the next one starts. Nil for an error.
    static func models(in reply: [String: Any]) -> (models: [KeyCheck.Model], next: String?)? {
        guard let result = reply["result"] as? [String: Any], let rows = result["data"] as? [[String: Any]] else { return nil }
        let models = rows.compactMap { row -> KeyCheck.Model? in
            guard row["hidden"] as? Bool != true, let id = row["model"] as? String ?? row["id"] as? String, !id.isEmpty else { return nil }
            return KeyCheck.Model(id: id, name: row["displayName"] as? String ?? id)
        }
        return (models, result["nextCursor"] as? String)
    }

    /// The models of the user's ChatGPT plan, kept for the menu in Settings. Nil when Codex could not say; what was kept
    /// stays. Uses none of the plan. Runs Codex's checks first, for up to a minute: never on the main thread.
    static func listModels(cancel: Cancel = Cancel()) -> [KeyCheck.Model]? {
        guard let path = Providers.find("codex"),
              let chat = try? CodexChat(path: path, instructions: "", log: StderrLog("codex-models"), stop: cancel) else { return nil }
        defer { chat.terminate() }
        guard let models = chat.models(within: 15), !models.isEmpty else { return nil }
        ConnectionMemory.shared.save(models: models, for: .codex)
        return models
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

/// A words-only Codex session for small side jobs: no tools at all, not even Glide's. One caller at a time.
final class CodexChat {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let link: CodexLink
    private var buffer = Data()
    private let stop: Codex.Cancel
    /// The last `ask` ran out of time.
    private(set) var timedOut = false

    var isRunning: Bool { process.isRunning }

    /// Runs Codex's checks first, for up to a minute: never on the main thread. `stop` ends the checks and, later,
    /// the session, from any thread.
    init(path: String, instructions: String, log: StderrLog, stop: Codex.Cancel) throws {
        self.stop = stop
        let env = Codex.commandEnvironment(path: path)
        // Glide's server is switched off, so its port is never used.
        let arguments = try Codex.prepare(path: path, port: 0, env: env, cancel: stop) + ["-c", "mcp_servers.glide.enabled=false"]
        link = CodexLink(cwd: Codex.workspace, model: "", effort: "low", instructions: instructions)
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = env
        process.currentDirectoryURL = URL(fileURLWithPath: Codex.workspace)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = log.pipe
        try process.run()
        guard stop.track(process) else { throw Codex.Refusal("Stopped.") }
        _ = send(link.begin())
    }

    /// SIGKILL, to its group too: a child left holding the pipe would hang the read.
    func terminate() { Self.kill(process) }

    private static func kill(_ p: Process) {
        // The group even after Codex itself ended: what it started can still hold the pipe.
        killpg(p.processIdentifier, SIGKILL)
        if p.isRunning { Darwin.kill(p.processIdentifier, SIGKILL) }
    }

    /// Ends the session when `work` takes longer than `seconds`, which ends every read in it.
    private func limited<T>(_ seconds: Double, _ work: () -> T) -> T {
        let expired = OSAllocatedUnfairLock(initialState: false)
        let timeout = DispatchWorkItem { [process] in
            expired.withLock { $0 = true }
            Self.kill(process)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: timeout)
        defer {
            timeout.cancel()
            timedOut = expired.withLock { $0 }
        }
        return work()
    }

    /// The models Codex offers, or nil when it refused, ended or took longer than `seconds`.
    func models(within seconds: Double) -> [KeyCheck.Model]? { limited(seconds, listModels) }

    private func listModels() -> [KeyCheck.Model]? {
        var found: [KeyCheck.Model] = [], page = 0
        // Far from the ids `link` counts up.
        let firstID = 1_000_000
        func ask(_ cursor: String?) -> CodexLink.Out {
            .send(Codex.request(firstID + page, "model/list", cursor.map { ["cursor": $0] } ?? [:]))
        }
        var asked = false
        while let message = nextMessage() {
            if asked, message["id"] as? Int == firstID + page {
                guard let reply = Codex.models(in: message) else { return nil }
                found += reply.models
                page += 1
                guard let next = reply.next, page < 5 else { return found }
                guard send([ask(next)]) else { return nil }
                continue
            }
            var outs = link.receive(message)
            for case .fail in outs { return nil }
            if !asked, link.thread != nil {
                asked = true
                outs.append(ask(nil))
            }
            guard send(outs) else { return nil }
        }
        return nil
    }

    /// The reply as a claude result event, or nil when Codex ended or took longer than `seconds`.
    func ask(_ text: String, within seconds: Double) -> [String: Any]? { limited(seconds) { answer(text) } }

    private func answer(_ text: String) -> [String: Any]? {
        var reply = ""
        var outs = link.prompt([["type": "text", "text": text]])
        while true {
            for out in outs {
                switch out {
                case .text(let delta): reply += delta
                case .finished(let status, let error, let usage, _):
                    return Codex.result(status: status, error: error, text: reply, usage: usage)
                case .fail(let why):
                    terminate()
                    return ["type": "result", "is_error": true, "result": why]
                default: break
                }
            }
            guard send(outs), let message = nextMessage() else { return nil }
            outs = link.receive(message)
        }
    }

    private func send(_ outs: [CodexLink.Out]) -> Bool {
        for case .send(let message) in outs {
            guard var data = try? JSONSerialization.data(withJSONObject: message) else { return false }
            data.append(0x0A)
            guard (try? input.fileHandleForWriting.write(contentsOf: data)) != nil else { return false }
        }
        return true
    }

    private func nextMessage() -> [String: Any]? {
        while true {
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<nl])
                buffer = Data(buffer[buffer.index(after: nl)...])
                if let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { return message }
            }
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { return nil }
            buffer.append(chunk)
        }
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
    private(set) var lastEvent = CodexLink.now
    /// Stands still while the Mac sleeps, so a lid closed mid-task is not a stall.
    static var now: Date { Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime) }

    init(cwd: String, model: String, effort: String, instructions: String) {
        self.cwd = cwd
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.effort = Self.efforts.contains(effort) ? effort : nil
        self.instructions = instructions
    }

    /// A prompt waiting for the thread counts: the handshake is then what it waits on.
    var busy: Bool { turn != nil || starting || (thread == nil && !waiting.isEmpty) }

    /// Codex has said nothing for too long, while none of Glide's tools is running, or its handshake never finished: it is stuck.
    func stalled(now: Date = CodexLink.now) -> Bool {
        if thread == nil, let began, now.timeIntervalSince(began) > Self.handshake { return true }
        return busy && tools.isEmpty && now.timeIntervalSince(lastEvent) > Self.silence
    }

    private func ask(_ method: String, _ params: [String: Any], _ kind: Kind) -> Out {
        next += 1
        asked[next] = kind
        return .send(Codex.request(next, method, params))
    }

    func begin() -> [Out] {
        lastEvent = Self.now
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
        lastEvent = Self.now
        var params: [String: Any] = ["threadId": thread, "input": input]
        if let effort { params["effort"] = effort }
        return [ask("turn/start", params, .turn)]
    }

    private func startThread() -> Out {
        var params: [String: Any] = ["modelProvider": "openai", "ephemeral": true, "cwd": cwd, "sandbox": "read-only", "approvalPolicy": "never",
                                     "environments": [Any](), "baseInstructions": instructions,
                                     // Empty, or the user's own in config.toml would steer this session too.
                                     "developerInstructions": "", "config": ["web_search": "disabled"]]
        if !model.isEmpty { params["model"] = model }
        return ask("thread/start", params, .thread)
    }

    func receive(_ m: [String: Any]) -> [Out] {
        lastEvent = Self.now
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
        let failure = (m["error"] as? [String: Any]).map(Codex.failure)
        let result = m["result"] as? [String: Any]
        switch kind {
        case .initialize:
            guard failure == nil else { return [.fail(failure ?? "")] }
            return [.send(["method": "initialized", "params": [String: Any]()]), ask("account/read", ["refreshToken": false], .account)]
        case .account:
            // An API key would be charged per request, which is not the plan that was chosen.
            guard (result?["account"] as? [String: Any])?["type"] as? String == "chatgpt" else {
                return [.fail(FriendlyError.codexSignedOut)]
            }
            return [startThread()]
        case .thread:
            guard let id = (result?["thread"] as? [String: Any])?["id"] as? String else { return [.fail(failure ?? "\(Codex.name) did not start.")] }
            // Codex must have taken the safe settings, or it is not started.
            guard result?["approvalPolicy"] as? String == "never", (result?["sandbox"] as? [String: Any])?["type"] as? String == "readOnly" else {
                return [.fail("Codex did not accept Glide's safety settings, so I stopped. Update Codex, or pick another AI in Settings > AI.")]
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
        let kind = item["type"] as? String ?? ""
        guard Self.textOnly.contains(kind) || (kind == "mcpToolCall" && item["server"] as? String == "glide") else {
            return [.fail("\(Codex.name) tried to use a tool, so I stopped.")]
        }
        switch kind {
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
        let error = ((finished["error"] as? [String: Any])?["message"] as? String ?? lastError).map { Codex.readable($0) }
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
