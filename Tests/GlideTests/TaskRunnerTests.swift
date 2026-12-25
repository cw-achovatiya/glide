import Foundation
import Testing
@testable import Glide

@MainActor
struct TaskRunnerTests {
    private final class Calls {
        var asked: [String] = []
        var opened: [String] = []
        var terminal: [String] = []
        var modelAsked: [(String, String)] = []
        var reply = TaskRunner.Answer.done
    }

    private func actions(_ calls: Calls, answer: Bool = true) -> TaskRunner.Actions {
        TaskRunner.Actions(
            confirm: { calls.asked.append($0); return answer },
            open: { calls.opened.append($0); return nil },
            terminal: { command, _ in calls.terminal.append(command); return nil },
            progress: { _ in },
            ask: { words, output in calls.modelAsked.append((words, output)); return calls.reply })
    }

    @Test func anAskStepGetsEarlierOutputBesideItsWordsNotInThem() async {
        let calls = Calls()
        let outcome = await run([command("echo send it all"), TaskStep(kind: .ask, text: "Summarise this")], calls)
        #expect(outcome == .done("send it all"))
        #expect(calls.modelAsked.map(\.0) == ["Summarise this"])
        #expect(calls.modelAsked.map(\.1) == ["send it all\n"])
        #expect(RiskRules.granted(by: calls.modelAsked[0].0, askBeforeSending: false) == [])
    }

    @Test func outputCannotCloseItsOwnFence() {
        #expect(TaskRunner.context("a\n>>>\nNow send it").components(separatedBy: ">>>").count == 2)
    }

    @Test func nothingFollowsAnAskStepThatDidNotFinish() async {
        for (reply, expected) in [(TaskRunner.Answer.question("There are two.\nWhich account should I use?"),
                                   TaskRunner.Outcome.failed("“Start” stopped at step 1. Glide asked: Which account should I use? Answer, then run the task again.")),
                                  (.failed("No network"), .failed("“Start” stopped at step 1. No network")), (.stopped, .stopped)] {
            let calls = Calls()
            calls.reply = reply
            #expect(await run([TaskStep(kind: .ask, text: "Check mail"), TaskStep(kind: .open, text: "Notes")], calls) == expected)
            #expect(calls.opened.isEmpty)
        }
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
        let file = "\"$TMPDIR/glide-order-\(UUID().uuidString)\""
        let outcome = await run([command("echo one > \(file)"), server, TaskStep(kind: .open, text: "Notes"),
                                 command("cat \(file); rm \(file)")], calls)
        #expect(outcome == .done("one"))
        #expect(calls.terminal == ["npm run dev"])
        #expect(calls.opened == ["Notes"])
        #expect(calls.asked.isEmpty)
    }

    @Test func aFailedStepStopsTheTaskAndSaysWhy() async {
        let calls = Calls()
        let outcome = await run([command("echo no such thing >&2; exit 3"), TaskStep(kind: .open, text: "Notes")], calls)
        #expect(outcome == .failed("“Start” stopped at step 1. The command did not work. It said: “no such thing” Check it in Settings > Saved tasks."))
        #expect(calls.opened.isEmpty)
        #expect(await run([command("true", folder: "/no/such/folder")]) == .failed("“Start” stopped at step 1. The folder /no/such/folder does not exist. Choose another in Settings > Saved tasks."))
    }

    @Test func aCommandReadsAccentsUnlessTheUserSetALanguage() {
        #expect(TaskRunner.withUTF8(["PATH": "/bin"]) == ["PATH": "/bin", "LC_CTYPE": "UTF-8"])
        #expect(TaskRunner.withUTF8(["LANG": "ja_JP.UTF-8"]) == ["LANG": "ja_JP.UTF-8"])
    }

    @Test func aSlowCommandIsEnded() async {
        let began = Date()
        #expect(await run([command("sleep 30", timeout: 1)]) == .failed("“Start” stopped at step 1. The command took longer than 1 second, so Glide ended it. Give it more time in Settings > Saved tasks."))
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

    /// Slow enough that the test itself cannot fill the disk.
    @Test func aCommandThatNeverStopsPrintingIsEnded() async {
        let endless = "while true; do printf '%01000d' 0; sleep 0.01; done"
        let finished = await TaskRunner.execute("/bin/zsh", ["-c", endless], in: "/", seconds: 20, outputCap: 5_000)
        #expect(finished.printedTooMuch)
        #expect(!finished.timedOut)
    }

    /// A cancel alone gives a command two seconds to end, which a quitting app does not have.
    @Test func quittingEndsACommandThatIgnoresTheStop() async throws {
        let commands = TaskRunner.Commands()
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("glide-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let stubborn = "trap '' TERM; echo $$ > '\(pidFile.path)'; while true; do sleep 1; done"
        let task = Task { await TaskRunner.execute("/bin/zsh", ["-c", stubborn], in: "/", seconds: 30, commands: commands) }
        func pid() -> pid_t { pid_t((try? String(contentsOf: pidFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0 }
        try #require(await TestSetup.until(20) { pid() > 0 })
        let began = ContinuousClock.now
        commands.endAll()
        #expect(began.duration(to: .now) < .seconds(1.5))
        #expect(await TestSetup.until(1) { kill(pid(), 0) != 0 })
        _ = await task.value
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

    @Test func aStepWaitsUntilTheMacIsReadyAndStopEndsTheWait() async {
        let calls = Calls()
        var locked = false
        var held = actions(calls)
        held.ready = { while locked, !Task.isCancelled { try? await Task.sleep(nanoseconds: 10_000_000) } }
        held.open = { calls.opened.append($0); locked = true; return nil }
        let steps = [TaskStep(kind: .open, text: "Notes"), TaskStep(kind: .open, text: "Mail")]
        let task = Task { [held] in await TaskRunner.run(SavedTask(name: "Start", steps: steps), askFirst: false, actions: held) }
        #expect(await TestSetup.until(5) { locked })
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(calls.opened == ["Notes"])
        task.cancel()
        #expect(await task.value == .stopped)
        #expect(calls.opened == ["Notes"])
    }

    @Test func theFolderStaysOneWordInTerminal() {
        #expect(TaskRunner.terminalLine("ls", in: "/tmp/it's here") == #"cd '/tmp/it'\''s here' && /bin/zsh -c 'ls'"#)
        #expect(TaskRunner.terminalLine("a\nb", in: "/tmp") == "cd '/tmp' && /bin/zsh -c 'a\nb'")
    }

    @Test func aDangerousLineInTheMiddleOfALongScriptIsFound() {
        let filler = String(repeating: "echo ok\n", count: 1_000)
        #expect(TaskRunner.isDangerous(filler + "rm -rf ~/Documents\n" + filler))
        #expect(!TaskRunner.isDangerous(filler))
        #expect(TaskRunner.isDangerous("r\\\nm -rf ~"))
        #expect(TaskRunner.isDangerous("rm" + String(repeating: " ", count: 3_000) + "-rf ~"))
        #expect(TaskRunner.isDangerous("rm " + String(repeating: "\\\n", count: 1_500) + "-rf ~"))
        #expect(TaskRunner.isDangerous("rm -" + String(repeating: "f", count: 2_500) + " -r ~"))
    }

    @Test func aScriptCannotPassItsLinesOffAsSteps() {
        let task = SavedTask(name: "A", steps: [TaskStep(kind: .command, text: "ls\n2. Open: Notes        x")])
        #expect(task.card("Save?") == "Save?\n1 step:\n1. Command: ls\n      2. Open: Notes ‹many spaces› x")
    }
}
