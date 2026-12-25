import Foundation
import Testing
@testable import Glide

struct CodexSafetyTests {
    private let listing = """
    shell_tool                               stable             true
    unified_exec                             stable             true
    apps                                     stable             true
    web_search_request                       deprecated         true
    future_browser_helper                    under development  true
    fast_mode                                stable             true
    code_mode_host                           stable             true
    """

    @Test func everyToolFeatureIsSwitchedOffIncludingNewOnesNamedLikeATool() {
        let off = Codex.featuresToDisable(Codex.parseFeatures(listing))
        #expect(Set(off) == ["shell_tool", "unified_exec", "apps", "web_search_request", "future_browser_helper"])
        let flags = Codex.disableArguments(off)
        for name in off { #expect(flags.contains(name)) }
        #expect(!flags.contains("fast_mode"))
        #expect(!flags.contains("code_mode_host"), "without the host, Glide's own tools cannot be called")
    }

    @Test func startsOnlyWhenTheShellAndEveryToolReportOff() {
        let requested = ["shell_tool", "unified_exec", "apps"]
        #expect(Codex.offenders(listed: ["shell_tool": false, "unified_exec": true, "apps": false], requested: requested).isEmpty)
        #expect(Codex.offenders(listed: ["shell_tool": false, "unified_exec": false, "apps": true], requested: requested) == ["apps"])
        #expect(Codex.offenders(listed: ["shell_tool": true, "unified_exec": false, "apps": false], requested: requested) == ["shell_tool"])
        #expect(Codex.offenders(listed: ["unified_exec": false, "apps": false], requested: requested) == ["shell_tool"])
        #expect(Codex.offenders(listed: ["shell_tool": true], requested: []) == ["shell_tool"])
        // A tool that went missing from the second list is not proof that it is off.
        #expect(Codex.offenders(listed: ["shell_tool": false, "unified_exec": false], requested: requested) == ["apps"])
    }

    @Test func aCodexOfAnyVersionStartsOnceItsToolsReportOff() throws {
        let fake = try fakeCodex(version: "0.180.0", features: "shell_tool stable false\nunified_exec stable true")
        defer { try? FileManager.default.removeItem(at: fake.dir) }
        Codex.forget()
        let flags = try Codex.prepare(path: fake.path, port: 4242, env: ["HOME": NSHomeDirectory()])
        #expect(flags.first == "app-server")
        Codex.forget()
    }

    @Test func theStartFlagsKeepCodexToGlideAlone() {
        let args = Codex.arguments(disabled: ["shell_tool", "apps"], otherServers: ["chrome-devtools"], port: 4242)
        #expect(args.first == "app-server")
        #expect(args.contains("--strict-config"))
        for setting in ["web_search=\"disabled\"", "approval_policy=\"never\"", "sandbox_mode=\"read-only\"", "project_doc_max_bytes=0", "notify=[]",
                        "mcp_servers.glide.url=\"http://127.0.0.1:4242/mcp\"", "mcp_servers.glide.default_tools_approval_mode=\"approve\"",
                        "mcp_servers.chrome-devtools.enabled=false"] {
            #expect(args.contains(setting), "missing \(setting)")
        }
        #expect(zip(args, args.dropFirst()).contains { $0 == "--disable" && $1 == "shell_tool" })
        #expect(!args.joined().contains("bearer_token\""), "the token is never in the arguments")
    }

    @Test func aDottedFeatureNameIsStillRead() {
        #expect(Codex.parseFeatures("shell_exec.v2 stable true") == ["shell_exec.v2": true])
    }

    @Test func otherMCPServersMustBeOffAndNamesMustBePlain() {
        #expect(Codex.servers("not json") == nil)
        #expect(Codex.servers(#"[{"name":"a b","enabled":true}]"#) == nil)
        #expect(Codex.servers(#"[{"name":"x\"=1","enabled":true}]"#) == nil)
        #expect(Codex.servers("[]") == [:])
        #expect(Codex.onlyGlide(["glide": true, "chrome-devtools": false]))
        #expect(!Codex.onlyGlide(["glide": true, "chrome-devtools": true]))
        #expect(!Codex.onlyGlide(["chrome-devtools": false]))
    }

    @Test func noKeysOrOtherSecretsReachCodex() {
        let parent = ["HOME": "/Users/a", "OPENAI_API_KEY": "sk-1", "CODEX_API_KEY": "k", "ANTHROPIC_API_KEY": "k", "AWS_SECRET_ACCESS_KEY": "s",
                      "GITHUB_TOKEN": "g", "HTTPS_PROXY": "http://p", "CODEX_HOME": "/c", "SSL_CERT_FILE": "/f"]
        let env = Codex.environment(path: "/usr/local/bin/codex", token: "tok", parent: parent, loginPath: "/nvm/bin")
        #expect(Set(env.keys) == ["HOME", "HTTPS_PROXY", "CODEX_HOME", "SSL_CERT_FILE", "PATH", "GLIDE_MCP_TOKEN"])
        #expect(env["GLIDE_MCP_TOKEN"] == "tok")
        #expect(env["PATH"]?.contains("/nvm/bin") == true)
    }

    @Test func signInIsReadFromTheStatusLineOnly() {
        #expect(Codex.signIn(output: "Logged in using ChatGPT\n", status: 0) == .chatgpt)
        #expect(Codex.signIn(output: "Logged in using an API key - sk-...abcd", status: 0) == .apiKey)
        #expect(Codex.signIn(output: "Not logged in", status: 1) == .signedOut)
        #expect(Codex.signIn(output: "Logged in using ChatGPT", status: 1) == .unknown)
        #expect(Codex.signIn(output: "", status: 0) == .unknown)
    }

    @Test func prepareRefusesACodexThatDoesNotAnswerBeforeAnythingStarts() {
        #expect(throws: Codex.Refusal.self) { try Codex.prepare(path: "/nonexistent/codex", port: 1, env: [:]) }
    }

    /// A stand-in for codex that answers like a safe, signed-in 0.172 and logs the CODEX_HOME each command got.
    private func fakeCodex(version: String = "0.172.0", features: String = "shell_tool stable false") throws -> (path: String, log: URL, dir: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glide-fake-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        echo "${CODEX_HOME:-none}" >> "$(dirname "$0")/calls.log"
        case "$*" in
          --version) echo "codex-cli \(version)" ;;
          "login status") echo "Logged in using ChatGPT" >&2 ;;
          *"features list"*) printf '%s\\n' '\(features)' ;;
          *mcp_servers.glide.url*) echo '[{"name":"glide","enabled":true}]' ;;
          *"mcp list"*) echo '[]' ;;
        esac
        """
        let path = dir.appendingPathComponent("codex").path
        try TestSetup.command(at: path, script)
        return (path, dir.appendingPathComponent("calls.log"), dir)
    }

    private func calls(_ log: URL) -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    @Test func aCodexHomeSetOnlyInTheLoginShellReachesEveryCheckAndTheProofIsKept() throws {
        let fake = try fakeCodex()
        defer { try? FileManager.default.removeItem(at: fake.dir) }
        let home = fake.dir.appendingPathComponent("home").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        try "".write(toFile: "\(home)/config.toml", atomically: true, encoding: .utf8)
        let env = Codex.commandEnvironment(path: fake.path, login: ["CODEX_HOME": home, "PATH": "/usr/bin:/bin"], parent: ["HOME": NSHomeDirectory()])
        #expect(env["CODEX_HOME"] == home)
        Codex.forget()
        _ = try Codex.prepare(path: fake.path, port: 4242, env: env)
        let first = calls(fake.log)
        #expect(first.count == 6, "version, sign-in, two feature lists, two server lists")
        #expect(first.allSatisfy { $0 == home }, "every command saw the login shell's CODEX_HOME: \(first)")
        func commandsRun() throws -> Int {
            let before = calls(fake.log).count
            _ = try Codex.prepare(path: fake.path, port: 4242, env: env)
            return calls(fake.log).count - before
        }
        // Kept: no command runs again, not even --version or login status. Tests running beside this one drop every
        // proof when their own Codex fails, so it gets a few tries.
        #expect(try (0..<5).contains { _ in try commandsRun() == 0 })
        // The config file in that CODEX_HOME changed: everything is checked again.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: "\(home)/config.toml")
        #expect(try commandsRun() == 6)
        Codex.forget()
        #expect(try commandsRun() == 6, "a failed start drops the proof")
        Codex.forget()
    }

    @Test func aProjectConfigInTheFolderCodexRunsInIsPartOfTheProof() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glide-codex-ws-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let before = Codex.proofKey(path: "/bin/sh", port: 1, env: [:], workspace: dir.path)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try "".write(to: dir.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        #expect(Codex.proofKey(path: "/bin/sh", port: 1, env: [:], workspace: dir.path) != before)
    }
}

struct CodexGateTests {
    /// Answers the checks and the app-server's handshake, and replies ACT. Claude's flags would get nothing back.
    @Test func handsFreeOnCodexSpeaksCodexsProtocol() async throws {
        TestSetup.ignoreBrokenPipes()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glide-fake-gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = #"""
        #!/bin/sh
        case "$*" in
          --version) echo "codex-cli 0.180.0" ;;
          "login status") echo "Logged in using ChatGPT" >&2 ;;
          app-server*)
            while IFS= read -r line; do
              case "$line" in
                *'"id":1,'*|*'"id":1}'*) echo '{"id":1,"result":{}}' ;;
                *'"id":2,'*|*'"id":2}'*) echo '{"id":2,"result":{"account":{"type":"chatgpt"}}}' ;;
                *'"id":3,'*|*'"id":3}'*) echo '{"id":3,"result":{"thread":{"id":"t1"},"approvalPolicy":"never","sandbox":{"type":"readOnly"}}}' ;;
                *'"id":4,'*|*'"id":4}'*)
                  echo '{"id":4,"result":{"turn":{"id":"u1"}}}'
                  echo '{"method":"item/agentMessage/delta","params":{"threadId":"t1","itemId":"m1","delta":"ACT"}}'
                  echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"completed"}}}' ;;
              esac
            done ;;
          *"features list"*) echo "shell_tool stable false" ;;
          *mcp_servers.glide.url*) echo '[{"name":"glide","enabled":true}]' ;;
          *"mcp list"*) echo '[]' ;;
        esac
        """#
        let path = dir.appendingPathComponent("codex").path
        try TestSetup.command(at: path, script)
        let gate = Gate(provider: .codex, resolve: { _ in (.codex, path) })
        defer { gate.shutdown() }
        #expect(await gate.judge("open my calendar", working: false) == .act)
    }

    /// Two pages of models, asked for once the thread is ready; the fake answers nothing else.
    @Test func theModelsOfThePlanAreReadPageByPage() throws {
        TestSetup.ignoreBrokenPipes()
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = #"""
        #!/bin/sh
        case "$*" in
          --version) echo "codex-cli 0.180.0" ;;
          "login status") echo "Logged in using ChatGPT" >&2 ;;
          app-server*)
            while IFS= read -r line; do
              case "$line" in
                *'"cursor":"p2"'*) echo '{"id":1000001,"result":{"data":[{"id":"two"}],"nextCursor":null}}' ;;
                *model*list*) echo '{"id":1000000,"result":{"data":[{"id":"one"}],"nextCursor":"p2"}}' ;;
                *'"id":1,'*|*'"id":1}'*) echo '{"id":1,"result":{}}' ;;
                *'"id":2,'*|*'"id":2}'*) echo '{"id":2,"result":{"account":{"type":"chatgpt"}}}' ;;
                *'"id":3,'*|*'"id":3}'*) echo '{"id":3,"result":{"thread":{"id":"t1"},"approvalPolicy":"never","sandbox":{"type":"readOnly"}}}' ;;
              esac
            done ;;
          *"features list"*) echo "shell_tool stable false" ;;
          *mcp_servers.glide.url*) echo '[{"name":"glide","enabled":true}]' ;;
          *"mcp list"*) echo '[]' ;;
        esac
        """#
        let path = dir.appendingPathComponent("codex").path
        try TestSetup.command(at: path, script)
        let chat = try CodexChat(path: path, instructions: "", log: StderrLog("test", in: dir), stop: Codex.Cancel())
        defer { chat.terminate() }
        #expect(chat.models(within: 10)?.map(\.id) == ["one", "two"])
    }

    @Test func theFirstErrorLineIsTheReason() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = StderrLog("test", in: dir)
        log.pipe.fileHandleForWriting.write(Data("error: unexpected argument '--input-format'\n\nFor more information, try '--help'.\n".utf8))
        #expect(await TestSetup.until(3) { log.reason == "error: unexpected argument '--input-format'" })
    }

    @Test func aKeyThatArrivesInTwoPiecesIsStillTakenOut() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = StderrLog("test", in: dir)
        let kept = { (try? String(contentsOf: dir.appendingPathComponent("test.log"), encoding: .utf8)) ?? "" }
        log.pipe.fileHandleForWriting.write(Data("invalid key sk-ant-api03-abc".utf8))
        try await Task.sleep(for: .milliseconds(200))
        #expect(kept() == "")
        log.pipe.fileHandleForWriting.write(Data("DEF123456_ghiJKL-789\n".utf8))
        #expect(await TestSetup.until(3) { kept() == "invalid key [key]\n" })
        #expect(log.lastLine == "invalid key [key]")
    }
}

/// A command that never ends, or a child left holding the pipe, must not hold up whoever reads its output.
struct ProcessOutputTests {
    private func shell(_ script: String) throws -> (Process, Pipe) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
        return (p, out)
    }

    @Test func aChildLeftHoldingThePipeDoesNotHoldUpTheReader() throws {
        let (p, out) = try shell("echo hi; sleep 30 &")
        let t0 = Date()
        let data = Providers.output(of: p, out, within: 5)
        #expect(Date().timeIntervalSince(t0) < 2)
        #expect(data.map { String(decoding: $0, as: UTF8.self) } == "hi\n")
    }

    @Test func aCommandThatRunsTooLongIsKilledWithWhatItStarted() throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("glide-child-\(UUID().uuidString)").path
        let (p, out) = try shell("sleep 30 & echo $! > '\(marker)'; sleep 30")
        defer { try? FileManager.default.removeItem(atPath: marker) }
        let t0 = Date()
        #expect(Providers.output(of: p, out, within: 1) == nil)
        #expect(Date().timeIntervalSince(t0) < 2.5)
        let child = pid_t((try? String(contentsOfFile: marker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
        #expect(child > 0)
        usleep(200_000)
        #expect(child > 0 && Darwin.kill(child, 0) != 0, "the background child was killed too")
    }

    /// The pipe is still full when the command is killed, so a read can land after the handle is closed.
    @Test func killingACommandThatKeepsWritingNeverCrashesTheReader() throws {
        let t0 = Date()
        for _ in 0..<200 {
            let (p, out) = try shell("exec /usr/bin/yes")
            #expect(Providers.output(of: p, out, within: 0.02) == nil)
        }
        #expect(Date().timeIntervalSince(t0) < 30)
    }
}

private final class QuietDesktop: Desktop {
    func frame() async throws -> Data { throw GlideError("no screen in tests") }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { try await frame() }
    func perform(_ action: Action) async throws {}
    func settle() async {}
    func context() async -> String { "" }
}

private final class QuietPresenter: Presenter {
    func show(_ text: String) async {}
    func highlight(x: Double, y: Double, width: Double, height: Double, label: String) async {}
    func confirm(_ summary: String) async -> ConfirmAnswer { .no }
}

/// Codex's start checks, as slow as they can be: they end only when cancelled, or after `limit` seconds.
private final class SlowCheck: @unchecked Sendable {
    let started = DispatchSemaphore(value: 0)
    let cancelled = DispatchSemaphore(value: 0)
    let limit: Double = 5

    func run(_ path: String, _ port: UInt16, _ env: [String: String], _ cancel: Codex.Cancel) throws -> [String] {
        started.signal()
        let end = Date().addingTimeInterval(limit)
        while !cancel.isCancelled, Date() < end { usleep(10_000) }
        if cancel.isCancelled { cancelled.signal() }
        throw Codex.Refusal("Stopped.")
    }
}

struct AgentCodexStartTests {
    @Test func slowCodexChecksBlockNeitherSendNorStopNorShutdown() async {
        let slow = SlowCheck()
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = MCPServer(tools: Tools(desktop: QuietDesktop(), presenter: QuietPresenter()))
        let agent = Agent(desktop: QuietDesktop(), server: server, model: "test", provider: .codex,
                          resolve: { _ in (.codex, "/nonexistent/codex") }, prepareCodex: slow.run, workdir: dir)
        agent.warm()
        #expect(await TestSetup.signalled(slow.started, within: 3))
        let t0 = Date()
        agent.send("hello")
        agent.stop(by: "test")
        // The checks block for 5 s: anything that waited on them would take that long.
        #expect(Date().timeIntervalSince(t0) < 2, "send and stop returned at once")
        #expect(await TestSetup.signalled(slow.cancelled, within: 2), "stop cancelled the checks")
        agent.warm()
        #expect(await TestSetup.signalled(slow.started, within: 3))
        let t1 = Date()
        agent.shutdown()
        #expect(Date().timeIntervalSince(t1) < 1, "shutdown did not wait for the checks")
        #expect(await TestSetup.signalled(slow.cancelled, within: 2), "shutdown cancelled the checks")
    }

    @Test func stoppingSeveralRequestsHeldForTheChecksSaysStoppedOnce() async throws {
        let slow = SlowCheck()
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = MCPServer(tools: Tools(desktop: QuietDesktop(), presenter: QuietPresenter()))
        let agent = Agent(desktop: QuietDesktop(), server: server, model: "test", provider: .codex,
                          resolve: { _ in (.codex, "/nonexistent/codex") }, prepareCodex: slow.run, workdir: dir)
        let events = Events()
        agent.onEvent = events.add
        agent.send("one")
        agent.send("two")
        #expect(await TestSetup.signalled(slow.started, within: 3))
        try await Task.sleep(nanoseconds: 500_000_000)
        agent.stop(by: "test")
        #expect(await TestSetup.signalled(slow.cancelled, within: 2))
        // Events come on the main thread, which other tests can hold for a while.
        #expect(await TestSetup.until(10) { !events.stops.isEmpty })
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(events.stops == [false])
        agent.shutdown()
    }

    @Test func aRequestHeldForTheChecksReadsTheScreenAgainBeforeItIsSent() async throws {
        TestSetup.ignoreBrokenPipes()
        let fake = try FakeAppServer(answers: false)
        defer { fake.remove() }
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let desktop = CountingDesktop(size: 16)
        let server = MCPServer(tools: Tools(desktop: desktop, presenter: QuietPresenter()))
        let agent = Agent(desktop: desktop, server: server, model: "test", provider: .codex,
                          resolve: { _ in (.codex, fake.path) }, prepareCodex: { _, _, _, _ in usleep(300_000); return ["app-server"] },
                          workdir: dir)
        agent.send("hello")
        #expect(await TestSetup.until(5) { desktop.frames >= 2 })
        #expect(desktop.frames == 2)
        agent.shutdown()
    }

    @Test func aCodexThatStopsReadingItsInputDoesNotHoldUpShutdown() async throws {
        TestSetup.ignoreBrokenPipes()
        let fake = try FakeAppServer(answers: true)
        defer { fake.remove() }
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let desktop = CountingDesktop(size: 1_000_000)
        let server = MCPServer(tools: Tools(desktop: desktop, presenter: QuietPresenter()))
        let agent = Agent(desktop: desktop, server: server, model: "test", provider: .codex,
                          resolve: { _ in (.codex, fake.path) }, prepareCodex: { _, _, _, _ in ["app-server"] }, workdir: dir)
        agent.send("hello")
        // The prompt is built, and the fake has answered the handshake that lets Glide write it.
        #expect(await TestSetup.until(20) { desktop.frames >= 1 && FileManager.default.fileExists(atPath: fake.started) })
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let done = DispatchSemaphore(value: 0)
        let t0 = Date()
        DispatchQueue.global().async {
            agent.stop(by: "test")
            agent.shutdown()
            done.signal()
        }
        // The fake sleeps 20 s without reading: a shutdown that waited on it would take that long.
        #expect(await TestSetup.signalled(done, within: 10))
        #expect(Date().timeIntervalSince(t0) < 3)
    }

    @Test func aMessageQueuedBehindATurnKeepsThatTurnsAnswer() async throws {
        let events = try await ScriptedAppServer.run(.queued)
        #expect(events.said.contains("first answer"), "the first turn's answer is shown before the next turn runs")
        #expect(events.finished == ["second answer"])
    }

    @Test func aSteerThatMissesItsTurnIsDroppedAndTheUserIsTold() async throws {
        let events = try await ScriptedAppServer.run(.late)
        #expect(events.finished == ["first answer"])
        #expect(events.notices == [CodexLink.missedMessage])
        #expect(!events.input.contains { $0.contains("\"id\":6") }, "no hidden turn was started")
    }

    @Test func aQueuedTurnThatWritesNothingEndsWithTheFirstTurnsAnswer() async throws {
        let events = try await ScriptedAppServer.run(.queuedSilent)
        #expect(events.finished == ["first answer"])
    }

    @Test func theStepLimitEndsTheTaskAsTheAgentsOwnStop() async throws {
        let events = try await ScriptedAppServer.run(.stepLimit)
        #expect(events.stops == [true], "one stop, tagged as the agent's own")
        #expect(!FinishGuard.isStale(.stopped(byAgent: true), working: true, stopping: false), "so the app ends the task")
    }
}

/// A `codex app-server` that answers Glide's requests in order, then plays one of these endings for a message sent
/// while the first turn runs: its steer fails while the turn still runs (and the next turn answers or writes
/// nothing), or only after the turn completed. `stepLimit` sends no second message: the turn calls tools until
/// Glide's step limit stops it.
private struct ScriptedAppServer {
    enum Ending: String { case queued, queuedSilent, late, stepLimit }

    static func run(_ ending: Ending) async throws -> (said: [String], finished: [String], notices: [String], input: [String], stops: [Bool]) {
        TestSetup.ignoreBrokenPipes()
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("fake-codex").path
        try TestSetup.command(at: path, script(ending, dir: dir.path))
        let desktop = CountingDesktop(size: 16)
        let server = MCPServer(tools: Tools(desktop: desktop, presenter: QuietPresenter()))
        let agent = Agent(desktop: desktop, server: server, model: "test", provider: .codex,
                          resolve: { _ in (.codex, path) }, prepareCodex: { _, _, _, _ in ["app-server"] }, workdir: dir)
        let events = Events()
        agent.onEvent = events.add
        agent.onNotice = events.notice
        defer { agent.shutdown() }
        agent.send("one")
        let started = dir.appendingPathComponent("started").path
        let deadline = Date().addingTimeInterval(10)
        // Waits without holding a thread: Glide's own tasks need the same pool while the other tests run.
        func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
        while !FileManager.default.fileExists(atPath: started), Date() < deadline { try await pause(20) }
        // The thinking the fake sends after the turn's id comes through once Glide has read that id, so the second
        // message steers the turn instead of waiting for it.
        if ending != .stepLimit {
            while !events.thought, Date() < deadline { try await pause(20) }
            agent.send("two")
        }
        let expected = ending == .late ? 2 : 1
        while events.endings < expected, Date() < deadline { try await pause(20) }
        try await pause(300)
        let input = (try? String(contentsOfFile: dir.appendingPathComponent("in.log").path, encoding: .utf8)) ?? ""
        return (events.said, events.finished, events.notices, input.split(separator: "\n").map(String.init), events.stops)
    }

    private static func script(_ ending: Ending, dir: String) -> String {
        let delta = { (text: String) in #"{"method":"item/agentMessage/delta","params":{"threadId":"t1","itemId":"m-\#(text.count)","delta":"\#(text)"}}"# }
        let completed = { (turn: String) in #"{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"\#(turn)","status":"completed"}}}"# }
        let steerFails = #"{"id":5,"error":{"message":"no turn"}}"#
        let thinking = #"{"method":"item/reasoning/textDelta","params":{"threadId":"t1","itemId":"r1","delta":"reading"}}"#
        let steer = ending == .late
            ? [delta("first answer"), completed("u1"), steerFails]
            : [steerFails, delta("first answer"), completed("u1")]
        let second = ending == .queuedSilent ? [completed("u2")] : [delta("second answer"), completed("u2")]
        func say(_ lines: [String]) -> String { lines.map { "printf '%s\\n' '\($0)'" }.joined(separator: "; ") }
        let tool = #"{"method":"item/started","params":{"threadId":"t1","item":{"type":"mcpToolCall","id":"c%s","server":"glide","tool":"look","arguments":{}}}}"#
        let tools = ending == .stepLimit ? "; i=0; while [ $i -lt \(StepBudget.perStep) ]; do printf '\(tool)\\n' \"$i\"; i=$((i+1)); done" : ""
        // The step limit's interrupt is the next request: the turn ends interrupted, as Codex does.
        let interrupted = #"{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"interrupted"}}}"#
        let next = ending == .stepLimit ? ([interrupted], []) : (steer, [#"{"id":6,"result":{"turn":{"id":"u2"}}}"#] + second)
        return """
        #!/bin/sh
        while IFS= read -r line; do
          printf '%s\\n' "$line" >> '\(dir)/in.log'
          case "$line" in
            *'"id":1,'*|*'"id":1}'*) \(say([#"{"id":1,"result":{}}"#])) ;;
            *'"id":2,'*|*'"id":2}'*) \(say([#"{"id":2,"result":{"account":{"type":"chatgpt"}}}"#])) ;;
            *'"id":3,'*|*'"id":3}'*) \(say([#"{"id":3,"result":{"thread":{"id":"t1"},"approvalPolicy":"never","sandbox":{"type":"readOnly"}}}"#])) ;;
            *'"id":4,'*|*'"id":4}'*) \(say([#"{"id":4,"result":{"turn":{"id":"u1"}}}"#, thinking]))\(tools); touch '\(dir)/started' ;;
            *'"id":5,'*|*'"id":5}'*) \(say(next.0)) ;;
            *'"id":6,'*|*'"id":6}'*) \(say(next.1)) ;;
          esac
        done
        """
    }
}

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [AgentEvent] = []
    func add(_ e: AgentEvent) { lock.withLock { all.append(e) } }
    /// Whether each stop was the agent's own.
    var stops: [Bool] { lock.withLock { all.compactMap { if case .stopped(let byAgent) = $0 { return byAgent } else { return nil } } } }
    var thought: Bool { lock.withLock { all.contains { if case .live(let thinking, _) = $0 { return !thinking.isEmpty } else { return false } } } }
    var said: [String] { lock.withLock { all.compactMap { if case .said(let t) = $0 { return t } else { return nil } } } }
    var finished: [String] { lock.withLock { all.compactMap { if case .finished(let t) = $0 { return t } else { return nil } } } }
    private var noticed: [String] = []
    func notice(_ text: String) { lock.withLock { noticed.append(text) } }
    var notices: [String] { lock.withLock { noticed } }
    var endings: Int { finished.count + notices.count + stops.count }
}

/// A screen whose frames are `size` bytes, counting how often it is read.
private final class CountingDesktop: Desktop, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let size: Int
    init(size: Int) { self.size = size }
    var frames: Int { lock.withLock { count } }
    func frame() async throws -> Data {
        lock.withLock { count += 1 }
        return Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { try await frame() }
    func perform(_ action: Action) async throws {}
    func settle() async {}
    func context() async -> String { "" }
}

/// A stand-in `codex app-server` that never reads its input. With `answers` it first replies to the handshake as a
/// safe, signed-in Codex, so the prompt is written.
private struct FakeAppServer {
    let dir: URL
    var path: String { dir.appendingPathComponent("codex").path }
    /// Written once the handshake is answered.
    var started: String { dir.appendingPathComponent("started").path }

    init(answers: Bool) throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("glide-fake-app-server-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let replies = #"""
        printf '%s\n' '{"id":1,"result":{}}' '{"id":2,"result":{"account":{"type":"chatgpt"}}}' \
          '{"id":3,"result":{"thread":{"id":"t1"},"approvalPolicy":"never","sandbox":{"type":"readOnly"}}}'
        """#
        try TestSetup.command(at: path, "\(answers ? replies : "")\n: > '\(dir.path)/started'\nexec /bin/sleep 20\n")
    }

    func remove() { try? FileManager.default.removeItem(at: dir) }
}

struct CodexLinkTests {
    private func link() -> CodexLink { CodexLink(cwd: "/tmp", model: "", effort: "low", instructions: "x") }

    private func sent(_ outs: [CodexLink.Out]) -> [[String: Any]] {
        outs.compactMap { if case .send(let m) = $0 { return m } else { return nil } }
    }

    private func failure(_ outs: [CodexLink.Out]) -> String? {
        for case .fail(let why) in outs { return why }
        return nil
    }

    /// Runs the handshake and returns the link ready on a thread, with the thread's reply settings as given.
    private func ready(policy: String = "never", sandbox: String = "readOnly") -> CodexLink {
        let l = link()
        _ = l.begin()
        _ = l.receive(["id": 1, "result": [String: Any]()])
        _ = l.receive(["id": 2, "result": ["account": ["type": "chatgpt"]]])
        _ = l.receive(["id": 3, "result": ["thread": ["id": "t1"], "approvalPolicy": policy, "sandbox": ["type": sandbox]]])
        return l
    }

    @Test func handshakeAsksForTheSafeThreadAndChecksTheAnswer() {
        let l = link()
        #expect(sent(l.begin()).first?["method"] as? String == "initialize")
        let account = sent(l.receive(["id": 1, "result": [String: Any]()]))
        #expect(account.map { $0["method"] as? String } == ["initialized", "account/read"])
        let thread = sent(l.receive(["id": 2, "result": ["account": ["type": "chatgpt"]]]))
        let params = thread.first?["params"] as? [String: Any]
        #expect(params?["sandbox"] as? String == "read-only")
        #expect(params?["approvalPolicy"] as? String == "never")
        #expect((params?["environments"] as? [Any])?.isEmpty == true)
        #expect(params?["ephemeral"] as? Bool == true)
        #expect(params?["developerInstructions"] as? String == "", "the user's own in config.toml must not steer Glide")
    }

    @Test func anErrorWrittenAsJSONIsShownAsItsWords() {
        #expect(Codex.readable(#"{"error":{"message":"{\"detail\":\"Too many requests\"}"}}"#) == "Too many requests")
        #expect(Codex.readable(#"{"error":{"message":"#) == #"{"error":{"message":"#)
        #expect(Codex.readable(" plain words ") == "plain words")
        #expect(Codex.failure(["message": #"{"detail":"The refresh token was revoked"}"#]) == FriendlyError.codexSignedOut)
        let l = ready()
        _ = l.prompt([["type": "text", "text": "go"]])
        _ = l.receive(["id": 4, "result": ["turn": ["id": "u1"]]])
        let done = l.receive(["method": "turn/completed", "params": ["threadId": "t1", "turn":
            ["id": "u1", "status": "failed", "error": ["message": #"{"error":{"message":"No such model"}}"#]]]])
        for case .finished(_, let error, _, _) in done { #expect(error == "No such model") }
        #expect(!done.isEmpty)
    }

    @Test func theModelListLeavesOutHiddenOnesAndSaysWhereTheNextPageStarts() throws {
        let page = try #require(Codex.models(in: ["id": 1, "result": ["nextCursor": "c2", "data": [
            ["id": "a", "model": "gpt-a", "displayName": "GPT A", "hidden": false], ["id": "b", "hidden": true], ["displayName": "no id"],
        ]]]))
        #expect(page.models == [KeyCheck.Model(id: "gpt-a", name: "GPT A")])
        #expect(page.next == "c2")
        #expect(Codex.models(in: ["id": 1, "error": ["message": "unknown method"]]) == nil)
    }

    @Test func anApiKeySignInOrUnsafeSettingsStopTheStart() {
        let key = link()
        _ = key.begin()
        _ = key.receive(["id": 1, "result": [String: Any]()])
        #expect(failure(key.receive(["id": 2, "result": ["account": ["type": "apiKey"]]])) != nil)
        for (policy, box) in [("onRequest", "readOnly"), ("never", "dangerFullAccess")] {
            let l = link()
            _ = l.begin()
            _ = l.receive(["id": 1, "result": [String: Any]()])
            _ = l.receive(["id": 2, "result": ["account": ["type": "chatgpt"]]])
            let out = l.receive(["id": 3, "result": ["thread": ["id": "t"], "approvalPolicy": policy, "sandbox": ["type": box]]])
            #expect(failure(out) != nil)
            #expect(l.thread == nil)
        }
    }

    @Test func aPromptSentBeforeTheThreadWaitsAndThenRuns() {
        let l = link()
        _ = l.begin()
        #expect(l.prompt([["type": "text", "text": "hi"]]).isEmpty)
        _ = l.receive(["id": 1, "result": [String: Any]()])
        _ = l.receive(["id": 2, "result": ["account": ["type": "chatgpt"]]])
        let out = l.receive(["id": 3, "result": ["thread": ["id": "t1"], "approvalPolicy": "never", "sandbox": ["type": "readOnly"]]])
        #expect(sent(out).first?["method"] as? String == "turn/start")
    }

    @Test func glideToolCallsBecomeClaudeEventsAndOtherToolsStopTheRequest() {
        let l = ready()
        _ = l.prompt([["type": "text", "text": "go"]])
        _ = l.receive(["id": 4, "result": ["turn": ["id": "u1"]]])
        let start = l.receive(["method": "item/started", "params": ["threadId": "t1", "item": ["type": "mcpToolCall", "server": "glide", "tool": "act", "id": "c1", "arguments": ["say": "x"]]]])
        var names: [String] = []
        for case .event(let e) in start {
            for block in ((e["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? [] { names.append(block["name"] as? String ?? "") }
        }
        #expect(names == ["mcp__glide__act"])
        #expect(!l.stalled(now: CodexLink.now.addingTimeInterval(3600)), "a running Glide tool is never a stall")
        for item in [["type": "commandExecution"], ["type": "fileChange"], ["type": "webSearch"], ["type": "dynamicToolCall"],
                     ["type": "mcpToolCall", "server": "other", "tool": "t", "id": "c2"]] {
            let out = l.receive(["method": "item/started", "params": ["threadId": "t1", "item": item]])
            #expect(failure(out) != nil, "\(item["type"] ?? "") must stop the request")
        }
        #expect(failure(l.receive(["method": "item/started", "params": ["threadId": "t1", "item": ["type": "agentMessage"]]])) == nil)
        // A tool reported only when it is done stops the request too.
        #expect(failure(l.receive(["method": "item/completed", "params": ["threadId": "t1", "item": ["type": "commandExecution"]]])) != nil)
        #expect(failure(l.receive(["method": "item/completed", "params": ["threadId": "t1", "item": ["type": "mcpToolCall", "server": "other"]]])) != nil)
    }

    @Test func anApprovalRequestIsRefusedAndEndsTheRequest() {
        let l = ready()
        let out = l.receive(["id": 77, "method": "item/commandExecution/requestApproval", "params": ["threadId": "t1"]])
        #expect(sent(out).first?["error"] != nil)
        #expect(failure(out) != nil)
    }

    @Test func malformedAndUnknownMessagesAreIgnored() {
        let l = ready()
        #expect(l.receive([:]).isEmpty)
        #expect(l.receive(["id": 999, "result": [String: Any]()]).isEmpty)
        #expect(l.receive(["method": "item/agentMessage/delta", "params": "oops"]).isEmpty)
        #expect(l.receive(["method": "item/agentMessage/delta", "params": ["threadId": "other", "delta": "x"]]).isEmpty)
        #expect(l.receive(["method": "mystery/event", "params": ["threadId": "t1"]]).isEmpty)
    }

    @Test func aTurnThatGoesQuietIsAStallButOnlyWhileBusy() {
        let l = ready()
        let later = CodexLink.now.addingTimeInterval(CodexLink.silence + 1)
        #expect(!l.stalled(now: later), "idle is not a stall")
        _ = l.prompt([["type": "text", "text": "go"]])
        #expect(l.stalled(now: later))
        #expect(!l.stalled(now: CodexLink.now.addingTimeInterval(5)))
    }

    @Test func aHandshakeThatNeverAnswersIsAStallFromAColdStart() {
        let l = link()
        _ = l.begin()
        _ = l.prompt([["type": "text", "text": "hi"]])
        #expect(l.busy, "a prompt waiting for the thread keeps the link busy")
        #expect(!l.stalled(now: CodexLink.now.addingTimeInterval(5)))
        #expect(l.stalled(now: CodexLink.now.addingTimeInterval(CodexLink.handshake + 1)))
        let idle = link()
        _ = idle.begin()
        #expect(idle.stalled(now: CodexLink.now.addingTimeInterval(CodexLink.handshake + 1)), "a start that never finishes is caught with no prompt too")
        #expect(!ready().stalled(now: CodexLink.now.addingTimeInterval(CodexLink.handshake + 1)), "a finished handshake never times out")
    }

    @Test func aTurnThatCompletesBeforeItsStartReplyLeavesTheLinkIdle() {
        let l = ready()
        _ = l.prompt([["type": "text", "text": "one"]])
        _ = l.receive(["method": "turn/started", "params": ["threadId": "t1", "turn": ["id": "u1"]]])
        _ = l.receive(["method": "turn/completed", "params": ["threadId": "t1", "turn": ["id": "u1", "status": "completed"]]])
        #expect(l.receive(["id": 4, "result": ["turn": ["id": "u1"]]]).isEmpty)
        #expect(l.turn == nil && !l.busy)
        #expect(sent(l.prompt([["type": "text", "text": "two"]])).first?["method"] as? String == "turn/start")
    }

    @Test func onlyEffortsCodexTakesAreSent() {
        func effort(_ setting: String) -> Any? {
            let l = CodexLink(cwd: "/tmp", model: "", effort: setting, instructions: "x")
            _ = l.begin()
            _ = l.receive(["id": 1, "result": [String: Any]()])
            _ = l.receive(["id": 2, "result": ["account": ["type": "chatgpt"]]])
            _ = l.receive(["id": 3, "result": ["thread": ["id": "t1"], "approvalPolicy": "never", "sandbox": ["type": "readOnly"]]])
            let start = sent(l.prompt([["type": "text", "text": "go"]])).first
            return (start?["params"] as? [String: Any])?["effort"]
        }
        #expect(effort("medium") as? String == "medium")
        #expect(effort("max") == nil)
        #expect(effort("") == nil)
    }

    @Test func aMessageDuringATurnSteersItAndFinishReportsWhatStillWaits() {
        let l = ready()
        _ = l.prompt([["type": "text", "text": "one"]])
        _ = l.receive(["id": 4, "result": ["turn": ["id": "u1"]]])
        let steer = sent(l.prompt([["type": "text", "text": "two"]]))
        #expect(steer.first?["method"] as? String == "turn/steer")
        _ = l.receive(["id": 5, "error": ["message": "no turn"]])
        let done = l.receive(["method": "turn/completed", "params": ["threadId": "t1", "turn": ["id": "u1", "status": "completed"]]])
        var remaining = -1
        for case .finished(_, _, _, let r) in done { remaining = r }
        #expect(remaining == 1)
        #expect(sent(done).first?["method"] as? String == "turn/start")
    }

    @Test func aSteerThatFailsAfterTheTurnWasReportedFinishedIsDroppedWithAMessage() {
        let l = ready()
        _ = l.prompt([["type": "text", "text": "one"]])
        _ = l.receive(["id": 4, "result": ["turn": ["id": "u1"]]])
        _ = l.prompt([["type": "text", "text": "two"]])
        let done = l.receive(["method": "turn/completed", "params": ["threadId": "t1", "turn": ["id": "u1", "status": "completed"]]])
        var remaining = -1
        for case .finished(_, _, _, let r) in done { remaining = r }
        #expect(remaining == 0)
        let late = l.receive(["id": 5, "error": ["message": "no turn"]])
        var missed: [String] = []
        for case .missed(let text) in late { missed.append(text) }
        #expect(missed == [CodexLink.missedMessage])
        #expect(sent(late).isEmpty, "no turn of its own, which would run with the task already ended")
        #expect(!l.busy)
    }

    @Test func stopInterruptsAndDropsQueuedPromptsAndAnInterruptBeforeTheTurnIdStillLands() {
        let l = ready()
        _ = l.prompt([["type": "text", "text": "one"]])
        let early = l.interrupt()
        #expect(early.isEmpty)
        let after = sent(l.receive(["id": 4, "result": ["turn": ["id": "u1"]]]))
        #expect(after.first?["method"] as? String == "turn/interrupt")
        let done = l.receive(["method": "turn/completed", "params": ["threadId": "t1", "turn": ["id": "u1", "status": "interrupted"]]])
        var remaining = -1
        for case .finished(_, _, _, let r) in done { remaining = r }
        #expect(remaining == 0)
    }

    @Test func aFailedTurnCarriesTheMessageAndTokensCountPerTurn() {
        let l = ready()
        _ = l.prompt([["type": "text", "text": "go"]])
        _ = l.receive(["id": 4, "result": ["turn": ["id": "u1"]]])
        _ = l.receive(["method": "thread/tokenUsage/updated", "params": ["threadId": "t1", "tokenUsage": ["last": ["inputTokens": 50], "total": ["inputTokens": 100, "cachedInputTokens": 40, "outputTokens": 7]]]])
        let done = l.receive(["method": "turn/completed", "params": ["threadId": "t1", "turn": ["id": "u1", "status": "failed", "error": ["message": "rate limited"]]]])
        var finished = 0
        for case .finished(let status, let error, let usage, _) in done {
            finished += 1
            #expect(status == "failed")
            #expect(error == "rate limited")
            #expect(usage["input_tokens"] == 60)
            #expect(usage["cache_read_input_tokens"] == 40)
            #expect(usage["output_tokens"] == 7)
            let result = Codex.result(status: status, error: error, text: "", usage: usage)
            #expect(result["is_error"] as? Bool == true)
        }
        #expect(finished == 1)
    }

    @Test func aToolResultKeepsItsTextAndFailure() {
        let ok = Codex.toolResult(["id": "c", "status": "completed", "result": ["content": [["type": "text", "text": "done"]]]])
        let bad = Codex.toolResult(["id": "c", "status": "failed", "error": ["message": "boom"]])
        func block(_ e: [String: Any]) -> [String: Any]? { (((e["message"] as? [String: Any])?["content"]) as? [[String: Any]])?.first }
        #expect(block(ok)?["content"] as? String == "done")
        #expect(block(bad)?["is_error"] as? Bool == true)
        #expect(block(bad)?["content"] as? String == "boom")
    }
}
