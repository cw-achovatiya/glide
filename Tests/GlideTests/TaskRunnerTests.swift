import Foundation
import Testing
@testable import Glide

@MainActor
struct TaskRunnerTests {
    private final class Calls {
        var asked: [String] = []
        var opened: [String] = []
        var terminal: [String] = []
    }

    private func actions(_ calls: Calls, answer: Bool = true) -> TaskRunner.Actions {
        TaskRunner.Actions(
            confirm: { calls.asked.append($0); return answer },
            open: { calls.opened.append($0); return nil },
            terminal: { command, _ in calls.terminal.append(command); return nil },
            progress: { _ in })
    }

    private func command(_ text: String, folder: String = "", timeout: Int = 0) -> TaskStep {
        TaskStep(kind: .command, text: text, folder: folder, timeout: timeout)
    }

    private func run(_ steps: [TaskStep], askFirst: Bool = false, _ calls: Calls = Calls(), answer: Bool = true) async -> TaskRunner.Outcome {
        await TaskRunner.run(SavedTask(name: "Start", steps: steps), askFirst: askFirst, actions: actions(calls, answer: answer))
    }

    @Test func stepsRunInOrderAndTheLastLineIsKept() async {
        let calls = Calls()
        var server = command("npm run dev")
        server.keepRunning = true
        let outcome = await run([command("echo one > \"$TMPDIR/glide-order\""), server, TaskStep(kind: .open, text: "Notes"),
                                 command("cat \"$TMPDIR/glide-order\"; rm \"$TMPDIR/glide-order\"")], calls)
        #expect(outcome == .done("one"))
        #expect(calls.terminal == ["npm run dev"])
        #expect(calls.opened == ["Notes"])
        #expect(calls.asked.isEmpty)
    }

    @Test func aFailedStepStopsTheTaskAndSaysWhy() async {
        let calls = Calls()
        let outcome = await run([command("echo no such thing >&2; exit 3"), TaskStep(kind: .open, text: "Notes")], calls)
        #expect(outcome == .failed("“Start” stopped at step 1. no such thing"))
        #expect(calls.opened.isEmpty)
        #expect(await run([command("true", folder: "/no/such/folder")]) == .failed("“Start” stopped at step 1. There is no folder /no/such/folder"))
    }

    @Test func aSlowCommandIsEnded() async {
        let began = Date()
        #expect(await run([command("sleep 30", timeout: 1)]) == .failed("“Start” stopped at step 1. It took longer than 1 seconds"))
        #expect(Date().timeIntervalSince(began) < 10)
    }

    /// Stop must end what the command started too, not only the shell.
    @Test func stopEndsTheCommandAndItsChildren() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("glide-pid-\(UUID().uuidString)")
        let task = Task { await run([command("sleep 60 & echo $! > '\(pidFile.path)'; wait")]) }
        var pid: pid_t = 0
        for _ in 0..<100 where pid == 0 {
            try await Task.sleep(nanoseconds: 100_000_000)
            pid = pid_t((try? String(contentsOf: pidFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
        }
        try #require(pid > 0)
        task.cancel()
        #expect(await task.value == .stopped)
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(kill(pid, 0) != 0)
        try? FileManager.default.removeItem(at: pidFile)
    }

    @Test func aServerLeftBehindDoesNotHoldUpTheTask() async {
        let began = Date()
        #expect(await run([command("sleep 5 & echo started")]) == .done("started"))
        #expect(Date().timeIntervalSince(began) < 4)
    }

    @Test func muchOutputDoesNotHang() async {
        #expect(await run([command("yes | head -c 5000000; echo; echo end")]) == .done("end"))
    }

    @Test func riskyAndMarkedStepsAskAndNoMeansNothingRuns() async {
        let calls = Calls()
        #expect(await run([command("sudo true")], calls, answer: false) == .stopped)
        var marked = TaskStep(kind: .open, text: "Notes")
        marked.asksFirst = true
        #expect(await run([marked], calls, answer: false) == .stopped)
        #expect(await run([command("echo hi")], askFirst: true, calls, answer: false) == .stopped)
        #expect(calls.asked.count == 3)
        #expect(calls.opened.isEmpty)
    }

    @Test func theFolderStaysOneWordInTerminal() {
        #expect(TaskRunner.terminalLine("ls", in: "/tmp/it's here") == #"cd '/tmp/it'\''s here' && ls"#)
    }
}
