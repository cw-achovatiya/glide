import Foundation
import Testing
@testable import Glide

struct ActivityTests {
    private func delta(_ body: [String: Any]) -> [String: Any] {
        ["type": "stream_event", "event": ["type": "content_block_delta", "index": 0, "delta": body]]
    }

    @Test func onlyThinkingAndTextDeltasAreRead() {
        #expect(Activity.delta(delta(["type": "thinking_delta", "thinking": "Check the tab"])) == .thinking("Check the tab"))
        #expect(Activity.delta(delta(["type": "text_delta", "text": "Done"])) == .text("Done"))
        #expect(Activity.delta(delta(["type": "input_json_delta", "partial_json": "{\"text\": \"hunter2\""])) == nil)
        #expect(Activity.delta(delta(["type": "text_delta", "text": ""])) == nil)
        #expect(Activity.delta(["type": "stream_event", "event": ["type": "content_block_start", "index": 0]]) == nil)
        #expect(Activity.delta(Activity.streamEvent(.text("hi"))) == .text("hi"))
    }

    @Test func aLineCutOffMidwayWaitsForTheRest() throws {
        func text(_ lines: [Data]) -> [String] { lines.map { String(decoding: $0, as: UTF8.self) } }
        var buffer = Data("{\"a\":1}\n{\"b\":".utf8)
        let first = Activity.lines(in: &buffer)
        let none = Activity.lines(in: &buffer)
        buffer.append(Data("2}\n\n".utf8))
        let rest = Activity.lines(in: &buffer)
        #expect(text(first) == ["{\"a\":1}"])
        #expect(none.isEmpty)
        #expect(text(rest) == ["{\"b\":2}"])
        #expect(buffer.isEmpty)
    }

    @Test func deltasAreSentInBatchesAndATakeEmptiesTheBatch() throws {
        var batch = LiveBatch()
        let schedules = [batch.add(.text("Hel")), batch.add(.text("lo")), batch.add(.thinking("hmm"))]
        #expect(schedules == [true, false, false])
        let taken = batch.take()
        #expect(taken?.text == "Hello")
        #expect(taken?.thinking == "hmm")
        let empty = batch.take()
        #expect(empty == nil)
        let again = batch.add(.text("again"))
        #expect(again)
        batch.dropText()
        let dropped = batch.take()
        #expect(dropped == nil)
    }

    @Test func commandOutputKeepsOnlyItsEnd() throws {
        #expect(Activity.output("  \n") == nil)
        #expect(Activity.output([["type": "text", "text": "a"], ["type": "image"], ["type": "text", "text": "b"]]) == "a\nb")
        let long = String(repeating: "é", count: 5000) + "last line"
        let tail = try #require(Activity.output(long))
        #expect(tail.hasPrefix("…"))
        #expect(tail.hasSuffix("last line"))
        #expect(tail.utf8.count <= Activity.outputLimit + "…".utf8.count)
        #expect(!tail.contains("\u{FFFD}"))
    }

    @Test func retriesReadAsPlainWords() {
        #expect(Activity.retryLine(["attempt": 2, "max_retries": 10, "retry_delay_ms": 4200, "error": "overloaded"])
            == "Claude is busy. Trying again soon (try 2 of 10)")
        #expect(Activity.retryLine(["error": "server_error"]) == "Claude did not answer. Trying again soon")
    }
}

@MainActor
struct ChatActivityTests {
    @Test func anEndThatArrivesBeforeItsStartStillMarksTheStep() {
        let log = ChatLog()
        log.asked("open mail")
        log.toolEnded(id: "t1", failed: true, output: nil)
        log.toolStarted(id: "t1", what: "Opening Mail", command: nil)
        #expect(log.turns[0].steps.last?.state == .failed)
        log.toolEnded(id: "t1", failed: false, output: nil)
        #expect(log.turns[0].steps.last?.state == .failed)
    }

    @Test func stoppingEndsRunningStepsAndClearsTheLiveText() {
        let log = ChatLog()
        log.asked("find leads")
        log.toolStarted(id: "t1", what: "Scrolling", command: nil)
        log.streamed(thinking: "next page", text: "Found 3")
        log.stopRequested()
        #expect(log.live.stopping)
        log.ended(.replied("Stopped."))
        #expect(log.turns[0].steps[0].state == .stopped)
        #expect(log.live == ChatLog.Live())
        log.streamed(thinking: "late", text: "late")
        #expect(log.live == ChatLog.Live())
    }

    @Test func aSaidStepReplacesTheTextStreamedForIt() {
        let log = ChatLog()
        log.asked("summarise")
        log.streamed(thinking: "", text: "12 of 25")
        log.step("12 of 25 found.", said: true)
        #expect(log.live.text.isEmpty)
        // A dropped attempt's half reply does not stay above the steps of the attempt that replaced it.
        log.streamed(thinking: "", text: "I will open")
        log.toolStarted(id: "t1", what: "Opening Mail", command: nil)
        #expect(log.live.text.isEmpty)
    }

    @Test func commandsAndStreamedTextAreNeverSaved() throws {
        let log = ChatLog()
        log.asked("tidy up")
        log.toolStarted(id: "t1", what: "Running a command", command: "echo s3cret-pass")
        log.toolEnded(id: "t1", failed: false, output: "s3cret-pass")
        log.streamed(thinking: "the s3cret-pass", text: "s3cret-pass")
        #expect(log.shell["t1"] == ChatLog.Shell(command: "echo s3cret-pass", output: "s3cret-pass"))
        let saved = String(decoding: try JSONEncoder().encode(log.turns), as: UTF8.self)
        #expect(!saved.contains("s3cret"))
        #expect(log.turns[0].steps[0].state == .done)
    }

    @Test func aTurnKeepsAtMostItsCapOfStepsAndThinking() {
        let log = ChatLog()
        log.asked("long job")
        for i in 0..<(ChatLog.stepsPerTurn + 5) { log.toolStarted(id: "t\(i)", what: "Step \(i)", command: nil) }
        #expect(log.turns[0].steps.count == ChatLog.stepsPerTurn)
        #expect(log.turns[0].steps.last?.text == "Step \(ChatLog.stepsPerTurn + 4)")
        log.streamed(thinking: String(repeating: "x", count: ChatLog.thinkingLimit + 10), text: "")
        #expect(log.live.thinking.count == ChatLog.thinkingLimit)
    }
}
