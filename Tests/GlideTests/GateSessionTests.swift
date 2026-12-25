import Foundation
import os
import Testing
@testable import Glide

struct GateSessionTests {
    @Test func antigravitySessionRequestCarriesThePromptAsText() throws {
        let params = Gate.sessionParams(language: "en-IN")
        try #require(JSONSerialization.isValidJSONObject(params))
        let meta = params["_meta"] as? [String: [String: [String: String]]]
        #expect(meta?["antigravity"]?["systemPrompt"]?["append"] == gatePrompt(language: "en-IN"))
    }

    @Test func antigravitySaysWhyItCouldNotStart() {
        let refusal: [String: Any] = ["id": 2, "error": ["code": -32000, "message": "Quota used up"]]
        #expect(Gate.sessionFailure(refusal, stderr: "a warning") == "Antigravity could not start: Quota used up")
        for raw in ["panic: exit status 2", ""] {
            #expect(Gate.sessionFailure(nil, stderr: raw) == "Antigravity could not start: Check that it is signed in, in Settings > AI.")
        }
    }
}

/// The hands-free classifier's process, played by a script that notes each start and answers ACT every time.
struct GateProcessTests {
    private final class FakeCLI {
        let dir = TestSetup.workdir()
        var path: String { dir.appendingPathComponent("claude").path }
        private var starts: URL { dir.appendingPathComponent("starts") }

        init() throws {
            TestSetup.ignoreBrokenPipes()
            try TestSetup.command(at: path, """
            echo started >> '\(starts.path)'
            while IFS= read -r line; do echo '{"type":"result","result":"ACT"}'; done
            """)
        }

        deinit { try? FileManager.default.removeItem(at: dir) }

        var started: Int { ((try? String(contentsOf: starts, encoding: .utf8)) ?? "").split(separator: "\n").count }
    }

    @Test func turningOffWhileTheAIIsBeingFoundStartsNothing() async throws {
        let cli = try FakeCLI(), path = cli.path
        let finding = DispatchSemaphore(value: 0), found = DispatchSemaphore(value: 0)
        let gate = Gate(provider: .claude, settings: { [] }, folder: cli.dir) { _ in
            finding.signal()
            _ = found.wait(timeout: .now() + 10)
            return (.claude, path)
        }
        gate.warm()
        #expect(await TestSetup.signalled(finding, within: 5))
        gate.shutdown()
        found.signal()
        // Judged after the interrupted start, so by its answer that start is over.
        #expect(await gate.judge("open my calendar", working: false) == .ignore)
        #expect(cli.started == 0)
    }

    @Test func turningOnAgainAfterTurningOffWorks() async throws {
        let cli = try FakeCLI(), path = cli.path
        let gate = Gate(provider: .claude, settings: { [] }, folder: cli.dir) { _ in (.claude, path) }
        defer { gate.shutdown() }
        gate.shutdown()
        gate.rearm()
        #expect(await gate.judge("open my calendar", working: false) == .act)
    }

    @Test func aChangedSettingReplacesTheSessionBeforeTheNextWordsAreSent() async throws {
        let cli = try FakeCLI(), path = cli.path
        let provider = OSAllocatedUnfairLock(initialState: "claude")
        let gate = Gate(provider: .claude, settings: { [provider.withLock { $0 }] }, folder: cli.dir) { _ in (.claude, path) }
        defer { gate.shutdown() }
        #expect(await gate.judge("open my calendar", working: false) == .act)
        #expect(await gate.judge("open my mail", working: false) == .act)
        #expect(cli.started == 1)
        provider.withLock { $0 = "custom" }
        #expect(await gate.judge("open my notes", working: false) == .act)
        #expect(cli.started == 2)
    }

    @Test func aFullSessionIsReplacedWithoutWaitingForTheNextWords() async throws {
        let cli = try FakeCLI(), path = cli.path
        let gate = Gate(provider: .claude, settings: { [] }, folder: cli.dir) { _ in (.claude, path) }
        defer { gate.shutdown() }
        for i in 1...12 { #expect(await gate.judge("open file \(i)", working: false) == .act) }
        #expect(await TestSetup.until(5) { cli.started == 2 })
    }

    @Test func aProcessThatIgnoresTheRequestToStopIsKilled() async throws {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "trap '' TERM; echo ready; sleep 30"]
        p.standardOutput = out
        try p.run()
        _ = out.fileHandleForReading.availableData
        p.terminateOrKill()
        #expect(await TestSetup.until(5) { !p.isRunning })
    }
}
