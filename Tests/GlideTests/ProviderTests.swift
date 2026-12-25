import Foundation
import Testing
@testable import Glide

struct ACPPermissionTests {
    private func request(name: String, server: String?) -> [String: Any] {
        var raw: [String: Any] = ["Arguments": [String: Any]()]
        if let server { raw["ServerName"] = server }
        return ["jsonrpc": "2.0", "id": "7", "method": "session/request_permission", "params": [
            "toolCall": ["name": name, "rawInput": raw],
            "options": [["optionId": "allow", "kind": "allow_once"], ["optionId": "deny", "kind": "reject_once"]],
        ] as [String: Any]]
    }

    private func picked(_ reply: [String: Any]) -> String? {
        ((reply["result"] as? [String: Any])?["outcome"] as? [String: Any])?["optionId"] as? String
    }

    @Test func onlyGlidesOwnToolsAreAllowed() {
        #expect(picked(ACP.permissionReply(request(name: "call_mcp_tool", server: "glide"))) == "allow")
        #expect(ACP.permissionReply(request(name: "call_mcp_tool", server: "glide"))["id"] as? String == "7")
        #expect(picked(ACP.permissionReply(request(name: "call_mcp_tool", server: "other"))) == "deny")
        #expect(picked(ACP.permissionReply(request(name: "run_command", server: nil))) == "deny")
        // A shell call whose input happens to name the glide server is still a shell call.
        #expect(picked(ACP.permissionReply(request(name: "run_command", server: "glide"))) == "deny")
        #expect(picked(ACP.permissionReply(request(name: "read_file", server: nil))) == "deny")
    }
}

struct ACPTranslationTests {
    @Test func glideToolCallsBecomeClaudeToolUses() {
        let event = ACP.event(["sessionUpdate": "tool_call", "toolCallId": "c1", "title": "MCP Tool act",
                               "rawInput": ["ServerName": "glide", "ToolName": "act", "Arguments": ["say": "Opening mail"]]])
        let block = ((event?["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first
        #expect(event?["type"] as? String == "assistant")
        #expect(block?["name"] as? String == "mcp__glide__act")
        #expect(block?["id"] as? String == "c1")
        #expect(Agent.describe(block?["name"] as? String ?? "", block?["input"] as? [String: Any] ?? [:]) == "Opening mail")
    }

    @Test func failedToolCallsBecomeErrors() {
        let event = ACP.event(["sessionUpdate": "tool_call_update", "toolCallId": "c1", "status": "failed",
                               "content": [["type": "content", "content": ["type": "text", "text": "Nothing was typed"]]]])
        let block = ((event?["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first
        #expect(block?["is_error"] as? Bool == true)
        #expect(block?["content"] as? String == "Nothing was typed")
        let done = ACP.event(["sessionUpdate": "tool_call_update", "toolCallId": "c1", "status": "completed"])
        let doneBlock = ((done?["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first
        #expect(doneBlock?["is_error"] as? Bool == false)
        #expect(doneBlock?["tool_use_id"] as? String == "c1")
        #expect(ACP.event(["sessionUpdate": "tool_call_update", "toolCallId": "c1", "status": "in_progress"]) == nil)
    }

    @Test func thoughtsAndPlansBecomeLiveActivity() throws {
        let thought = try #require(ACP.event(["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "Mail is open"]]))
        #expect(Activity.delta(thought) == .thinking("Mail is open"))
        #expect(ACP.event(["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": ""]]) == nil)
        let plan = ACP.event(["sessionUpdate": "plan", "entries": [["content": "Open Mail", "status": "completed"],
                                                                     ["content": "Reply to Sam", "status": "pending"], ["content": ""]]])
        #expect(plan?["subtype"] as? String == "plan")
        #expect(plan?["entries"] as? [String] == ["✓ Open Mail", "Reply to Sam"])
    }

    @Test func promptResultsCarryTextUsageAndFailures() {
        let done = ACP.result(["id": 4, "result": ["stopReason": "end_turn", "usage": [
            "inputTokens": 10, "outputTokens": 2, "cachedReadTokens": 30, "cachedWriteTokens": 1, "thoughtTokens": 1,
        ]]], text: "Done.")
        #expect(done["result"] as? String == "Done.")
        #expect(done["is_error"] as? Bool == false)
        #expect(Tokens(event: done) == Tokens(input: 10, output: 2, cacheWrite: 1, cacheRead: 30))
        #expect(ACP.result(["id": 4, "result": ["stopReason": "cancelled"]], text: "")["is_error"] as? Bool == false)
        #expect(ACP.result(["id": 4, "result": ["stopReason": "refusal"]], text: "")["is_error"] as? Bool == true)
        let failed = ACP.result(["id": 4, "error": ["code": 429, "message": "quota exhausted"]], text: "")
        #expect(failed["is_error"] as? Bool == true)
        #expect((failed["result"] as? String)?.contains("quota exhausted") == true)
    }

    @Test func imagesAreConvertedForThePrompt() {
        let blocks = ACP.prompt([
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": "abc"]],
            ["type": "text", "text": "hi"],
        ])
        #expect(blocks.count == 2)
        #expect(blocks[0]["mimeType"] as? String == "image/jpeg")
        #expect(blocks[0]["data"] as? String == "abc")
        #expect(blocks[1]["text"] as? String == "hi")
    }
}

struct NormalizedCoordinateTests {
    @Test func geminiPositionsBecomeFramePixels() {
        let size = CGSize(width: 1280, height: 800)
        let act = Tools.scaled(["say": "Closing", "actions": [["do": "drag", "x": 500, "y": 250, "to_x": 1000, "to_y": 0], ["do": "type", "text": "hi"]]], to: size)
        let actions = act["actions"] as? [[String: Any]] ?? []
        #expect(actions[0]["x"] as? Double == 640 && actions[0]["y"] as? Double == 200)
        #expect(actions[0]["to_x"] as? Double == 1280 && actions[0]["to_y"] as? Double == 0)
        #expect(actions[1]["text"] as? String == "hi")
        #expect(act["say"] as? String == "Closing")
        let zoom = Tools.scaled(["x": 100, "y": 100, "width": 250, "height": 500], to: size)
        #expect(zoom["width"] as? Double == 320 && zoom["height"] as? Double == 400)
    }
}

struct ProviderCheckTests {
    private func usage(_ fractions: [Double]) -> [String: Any] {
        ["command": ["data": ["groups": [["buckets": fractions.map { ["remaining_fraction": $0] }]]]]]
    }

    @Test func antigravityNeedsQuotaInEveryBucket() {
        #expect(Providers.hasQuota(usage([0.92, 0.95])))
        #expect(!Providers.hasQuota(usage([0.92, 0])))
        #expect(!Providers.hasQuota(usage([])))
        #expect(!Providers.hasQuota([:]))
    }

    @Test func customEndpointNeverFallsBackToTheClaudeSignIn() {
        let env = Providers.customEnvironment(url: "http://localhost:11434", model: "qwen3", token: "")
        #expect(env["ANTHROPIC_BASE_URL"] == "http://localhost:11434")
        #expect(env["ANTHROPIC_AUTH_TOKEN"] == "none")
        #expect(Providers.customEnvironment(url: "u", model: "m", token: "sk-1")["ANTHROPIC_AUTH_TOKEN"] == "sk-1")
        #expect(Providers.customEnvironment(url: "http://example.com", model: "m", token: "sk-1")["ANTHROPIC_AUTH_TOKEN"] == "none", "in the clear")
        #expect(Providers.customEnvironment(url: "http://localhost:1", model: "m", token: "sk-1")["ANTHROPIC_AUTH_TOKEN"] == "sk-1")
    }

    @Test func aNoticeAroundTheAnswerIsSkipped() {
        let noisy = "npm notice {new version}\n{\n  \"loggedIn\": true\n}\nWarning: old terminal\n"
        #expect(Providers.object(in: Data(noisy.utf8))?["loggedIn"] as? Bool == true)
        #expect(Providers.object(in: Data("nothing here".utf8)) == nil)
    }

    private func picked(claude: Detection.Problem?, antigravity: Detection.Problem?, limited: Bool = false) -> Result<Provider, Error> {
        Result {
            try Providers.pick(claudeLimited: limited) { provider in
                Detection(provider: provider, path: "/bin/\(provider.command)", problem: provider == .claude ? claude : antigravity)
            }.0
        }
    }

    @Test func automaticLeavesClaudeWhileItsLimitIsUsedUp() throws {
        #expect(try picked(claude: nil, antigravity: nil, limited: true).get() == .antigravity)
        #expect(try picked(claude: nil, antigravity: .missing, limited: true).get() == .claude, "nothing else works, so it says why")
    }

    @Test func automaticTakesClaudeThenAntigravity() throws {
        #expect(try picked(claude: nil, antigravity: nil).get() == .claude)
        for problem in [Detection.Problem.missing, .signedOut, .outdated, .noAnswer] {
            #expect(try picked(claude: problem, antigravity: nil).get() == .antigravity)
        }
    }

    @Test(arguments: [
        (Detection.Problem.signedOut, FriendlyError.signedOut), (.outdated, FriendlyError.update),
        (.noAnswer, FriendlyError.noAnswer), (.missing, FriendlyError.noAI),
    ])
    func withNoAIReadyTheErrorSaysWhatIsWrongWithClaude(problem: Detection.Problem, message: String) {
        guard case .failure(let error) = picked(claude: problem, antigravity: .noQuota) else {
            Issue.record("an AI that is not ready was picked")
            return
        }
        #expect(error.localizedDescription == message)
    }
}

struct AutomaticTests {
    /// What is remembered, what a check would find now, and which commands are on this Mac.
    private final class Mac {
        var last: [Provider: Detection] = [:]
        var now: [Provider: Detection.Problem?] = [.claude: .missing, .antigravity: .missing]
        var removed: Set<Provider> = []
        var checked: [Provider] = [], later: [Provider] = []

        func found(_ provider: Provider, _ problem: Detection.Problem?, age: TimeInterval = 0) -> Detection {
            Detection(provider: provider, path: problem == .missing ? nil : "/bin/\(provider.command)", problem: problem, checkedAt: Date() - age)
        }

        func pick(limited: Bool = false) throws -> Provider {
            try Providers.Automatic(last: { self.last[$0] }, check: { provider in
                self.checked.append(provider)
                let found = self.found(provider, self.now[provider] ?? nil)
                self.last[provider] = found
                return found
            }, checkLater: { self.later.append($0) }, place: { provider in
                self.removed.contains(provider) || self.last[provider]?.path == nil ? nil : "/bin/\(provider.command)"
            }, isGone: { self.last[$0] = self.found($0, .missing) }).pick(claudeLimited: limited).0
        }
    }

    /// Screenshots must not go to Google only because the Claude account in use has no result yet.
    @Test func aClaudeAccountThatWasNeverCheckedIsCheckedFirst() throws {
        let mac = Mac()
        mac.last[.antigravity] = mac.found(.antigravity, nil)
        mac.now[.claude] = .some(nil)
        #expect(try mac.pick() == .claude)
        #expect(mac.checked == [.claude])
    }

    @Test func aRequestDoesNotWaitWhileAnAIWorks() throws {
        let mac = Mac()
        mac.last = [.claude: mac.found(.claude, nil, age: 90_000), .antigravity: mac.found(.antigravity, .missing)]
        #expect(try mac.pick() == .claude)
        #expect(mac.checked.isEmpty && mac.later.isEmpty)
    }

    @Test func anOldProblemIsLookedAtAgainBehindTheRequest() throws {
        let mac = Mac()
        mac.last = [.claude: mac.found(.claude, .signedOut, age: 700), .antigravity: mac.found(.antigravity, nil)]
        #expect(try mac.pick() == .antigravity)
        #expect(mac.later == [.claude])
        mac.last[.claude] = mac.found(.claude, .signedOut, age: 60)
        #expect(try mac.pick() == .antigravity)
        #expect(mac.later == [.claude] && mac.checked.isEmpty)
    }

    @Test func withNothingReadyEverythingIsCheckedBeforeSayingSo() throws {
        let mac = Mac()
        mac.last = [.claude: mac.found(.claude, .missing), .antigravity: mac.found(.antigravity, .noQuota)]
        #expect(throws: GlideError.self) { try mac.pick() }
        #expect(mac.checked == [.claude, .antigravity], "once each")
        mac.now[.antigravity] = .some(nil)
        #expect(try mac.pick() == .antigravity)
    }

    @Test func anAIThatWasUninstalledMakesWayForTheOther() throws {
        let mac = Mac()
        mac.last = [.claude: mac.found(.claude, nil), .antigravity: mac.found(.antigravity, nil)]
        mac.removed = [.claude]
        #expect(try mac.pick() == .antigravity)
        #expect(mac.last[.claude]?.problem == .missing)
        mac.last = [.claude: mac.found(.claude, .missing), .antigravity: mac.found(.antigravity, nil)]
        mac.removed = [.antigravity]
        mac.now[.claude] = .some(nil)
        #expect(try mac.pick() == .claude)
    }
}

struct FindingCommandsTests {
    /// Folders inside a private one, each with an executable `claude` unless named in `empty`.
    private func folders(_ names: [String], in root: URL, empty: Set<String> = []) throws -> [String] {
        try names.map { name in
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if !empty.contains(name) {
                FileManager.default.createFile(atPath: dir.appendingPathComponent("claude").path, contents: Data(), attributes: [.posixPermissions: 0o755])
            }
            return dir.path
        }
    }

    @Test func aCopyTooOldIsPassedOverForANewerOneOnThePath() throws {
        let root = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: root) }
        let f = try folders(["usual", "path"], in: root)
        let old = "\(f[0])/claude", new = "\(f[1])/claude"
        #expect(Providers.find("claude", folders: [f[0]], loginPath: f[1], tooOld: { $0 == old }) == new)
        #expect(Providers.find("claude", folders: [f[0]], loginPath: f[1], tooOld: { _ in true }) == old, "so it can be updated")
        #expect(Providers.find("claude", folders: [f[0]], loginPath: "", tooOld: { _ in false }) == old)
    }

    @Test func theLoginShellIsReadOnlyWhenTheUsualFoldersDoNotHaveIt() throws {
        let root = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: root) }
        let f = try folders(["usual", "none", "path"], in: root, empty: ["none"])
        var reads = 0
        func path() -> String {
            reads += 1
            return f[2]
        }
        #expect(Providers.find("claude", folders: [f[0]], loginPath: path(), tooOld: { _ in false }) == "\(f[0])/claude")
        #expect(reads == 0)
        #expect(Providers.find("claude", folders: [f[1]], loginPath: path(), tooOld: { _ in false }) == "\(f[2])/claude")
        #expect(Providers.find("claude", folders: [f[1]], loginPath: "", tooOld: { _ in false }) == nil)
    }

    @Test func packageManagersAreCoveredWithTheNewestNodeFirst() throws {
        let root = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: root) }
        for version in ["v9.1.0", "v22.3.0", "v18.20.1"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(".nvm/versions/node/\(version)/bin"), withIntermediateDirectories: true)
        }
        let found = Providers.usualFolders(for: "claude", home: root.path)
        #expect(found.suffix(3) == ["v22.3.0", "v18.20.1", "v9.1.0"].map { "\(root.path)/.nvm/versions/node/\($0)/bin" })
        for folder in [".npm-global/bin", ".bun/bin", ".volta/bin", ".asdf/shims"] { #expect(found.contains("\(root.path)/\(folder)")) }
    }

    @Test func versionsKeptByFnmAndMiseAreFound() throws {
        let root = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = ["Library/Application Support/fnm/node-versions/v22.1.0/installation/bin", ".local/share/mise/installs/node/22.1.0/bin"]
        for folder in folders {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let found = Providers.usualFolders(for: "claude", home: root.path)
        for folder in folders { #expect(found.contains("\(root.path)/\(folder)")) }
    }

    @Test func theDetailsSayWhatIsInEveryFolderLookedIn() throws {
        let root = TestSetup.workdir(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let f = try folders(["good", "empty", "locked", "stale"], in: root, empty: ["empty", "stale"])
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: "\(f[2])/claude")
        try fm.createSymbolicLink(atPath: "\(f[3])/claude", withDestinationPath: "\(root.path)/uninstalled")
        let looked = Providers.whereLooked("claude", folders: f, loginPath: "\(f[0]):/no/such/folder")
        #expect(looked == ["Looked for claude in:", "  \(f[0]): found", "  \(f[1]): not there", "  \(f[2]): there, but can't be opened",
                           "  \(f[3]): there, but can't be opened", "  /no/such/folder: no such folder"])
        #expect(Providers.brokenCopy("claude", folders: [f[0], f[1]], loginPath: "") == nil)
        #expect(Providers.brokenCopy("claude", folders: f, loginPath: "") == "\(f[2])/claude")
    }

    @Test func theDetailsHoldNoKeyAndNoUserName() {
        var found = Detection(provider: .claude, path: "\(NSHomeDirectory())/.local/bin/claude", problem: .noAnswer)
        found.add("claude --version: ended with code 1, and said: ANTHROPIC_API_KEY=abcdef123456")
        #expect(found.details.contains("~/.local/bin/claude"))
        #expect(found.details.contains("ended with code 1"))
        #expect(!found.details.contains(NSHomeDirectory()) && !found.details.contains("abcdef123456"))
    }
}

struct LoginShellTests {
    private final class Shell: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [[String: String]]
        private(set) var reads = 0
        init(_ replies: [[String: String]]) { self.replies = replies }
        func read(_ cancel: Codex.Cancel?) -> LoginShell.Read {
            lock.withLock {
                reads += 1
                return LoginShell.Read(env: replies.isEmpty ? [:] : replies.removeFirst())
            }
        }
    }

    @Test func aProfileThatHangsStillLeavesWhatASimplerShellKnows() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let slow = dir.appendingPathComponent("slow").path, simple = dir.appendingPathComponent("simple").path
        try TestSetup.command(at: slow, "sleep 20")
        try TestSetup.command(at: simple, #"printf '<<glide>>PATH=/simple\n<<glide>>'"#)
        let read = Providers.readLoginShell(nil, shells: [(slow, "-c", 0.5), (simple, "-c", 10)])
        #expect(read.env == ["PATH": "/simple"])
        #expect(read.partial)
        #expect(!Providers.readLoginShell(nil, shells: [(simple, "-c", 10)]).partial)
        let login = LoginShell(retryAfter: 60) { _ in read }
        #expect(await environment(login) == ["PATH": "/simple"])
        #expect(login.failed, "a key only in the user's profile may be missing, so nothing is settled on it")
    }

    /// The main thread never waits for a shell, so the reads run on another one, as in the app.
    private func environment(_ login: LoginShell, cancel: Codex.Cancel? = nil) async -> [String: String] {
        await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: login.environment(cancel: cancel)) } }
    }

    @Test func aFailedReadIsTriedAgainAndAGoodOneIsKept() async {
        let shell = Shell([[:], ["PATH": "/nvm"], ["PATH": "/other"]])
        let login = LoginShell(retryAfter: 0, read: shell.read)
        #expect(await environment(login).isEmpty)
        #expect(login.failed)
        #expect(await environment(login) == ["PATH": "/nvm"])
        #expect(await environment(login) == ["PATH": "/nvm"])
        #expect(shell.reads == 2)
        #expect(!login.failed)
    }

    @Test func aProfileThatNeverWorksIsNotReadForEveryCall() async {
        let shell = Shell([])
        let login = LoginShell(retryAfter: 60, read: shell.read)
        _ = await environment(login)
        _ = await environment(login)
        #expect(shell.reads == 1)
        login.expire()
        _ = await environment(login)
        #expect(shell.reads == 2, "a check the user asks for reads it at once")
    }

    @Test func checkingAgainKeepsWhatIsKnownWhenTheReadFails() async {
        let shell = Shell([["PATH": "/nvm"], [:]])
        let login = LoginShell(retryAfter: 60, read: shell.read)
        _ = await environment(login)
        login.expire()
        #expect(await environment(login) == ["PATH": "/nvm"])
        #expect(shell.reads == 2)
    }

    @Test func aCancelledReadIsNotTakenForAFailure() async {
        let shell = Shell([[:], ["PATH": "/nvm"]])
        let login = LoginShell(retryAfter: 60, read: shell.read)
        let cancel = Codex.Cancel()
        cancel.cancel()
        _ = await environment(login, cancel: cancel)
        #expect(await environment(login) == ["PATH": "/nvm"])
    }

    @Test @MainActor func theMainThreadNeverWaitsForTheShell() {
        let shell = Shell([["PATH": "/nvm"]])
        #expect(LoginShell(read: shell.read).environment().isEmpty)
        #expect(shell.reads == 0)
    }
}

struct ClaudeAccountTests {
    @Test func theAccountThatPaysIsNamed() {
        func account(_ json: String) -> (name: String?, keySource: String?) { ClaudeStatus.account(Data(json.utf8)) }
        #expect(account(#"{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty"}"#).name == "your Claude plan")
        let key = account(#"{"loggedIn":true,"authMethod":"api_key","apiKeySource":"ANTHROPIC_API_KEY","apiProvider":"firstParty"}"#)
        #expect(key.name?.contains("charged per use") == true)
        #expect(key.keySource == "ANTHROPIC_API_KEY")
        #expect(account(#"{"loggedIn":true,"apiProvider":"bedrock"}"#).name == "Amazon Bedrock")
        #expect(account("").name == nil)
    }

    @Test func terminalScriptsQuoteThePath() {
        let script = ClaudeTerminal.script("/Users/o'neil/bin/claude", ["auth", "login"])
        #expect(script.contains(#"'/Users/o'\''neil/bin/claude' 'auth' 'login' &&"#))
    }

    /// A Homebrew copy only prints what to do, and can still end as if it had worked.
    @Test(arguments: [("1.0.0", false), (HealthCheck.minimumClaude, true), ("99.0.1", true)])
    func anUpdateIsDoneOnlyWhenTheVersionIsNewEnough(version: String, done: Bool) throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let claude = dir.appendingPathComponent("claude").path
        try TestSetup.command(at: claude, #"[ "$1" = --version ] && echo '\#(version) (Claude Code)'; exit 0"#)
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", ClaudeTerminal.script(claude, ["update"])]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let said = String(decoding: try #require(Providers.output(of: p, out, within: 20)), as: UTF8.self)
        #expect(said.contains("Done.") == done)
        #expect(said.contains("was not updated (version \(version))") == !done)
    }
}
