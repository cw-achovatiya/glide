import Foundation
import Testing
@testable import Glide

struct MetricsTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func rowHoldsTimingsCountsAndTokens() {
        var b = MetricsBuilder(began: t0, lane: "model")
        b.turn(id: "m1", promptTokens: 1000)
        b.toolUse("mcp__glide__look", at: t0.addingTimeInterval(1))
        b.toolUse("mcp__glide__act", at: t0.addingTimeInterval(2.5))
        b.turn(id: "m1", promptTokens: 1010)
        b.turn(id: "m2", promptTokens: 1800)
        b.toolUse("mcp__glide__act", at: t0.addingTimeInterval(4))
        let row = b.row(journalOutcome: "finished", tokens: Tokens(input: 5, output: 70, cacheWrite: 9, cacheRead: 3000), now: t0.addingTimeInterval(6))
        #expect(row.firstActionSeconds == 2.5)
        #expect(row.doneSeconds == 6)
        #expect(row.turns == 2)
        #expect(row.acts == 2)
        #expect(row.inputPerTurn == [1010, 1800])
        #expect(row.cacheRead == 3000 && row.output == 70 && row.input == 5 && row.cacheWrite == 9)
        #expect(row.lane == "model" && row.outcome == "finished")
    }

    @Test func noActMeansNoFirstActionAndStopsCountAsCancelled() {
        let b = MetricsBuilder(began: t0, lane: "fast")
        #expect(b.row(journalOutcome: "interrupted", tokens: Tokens(), now: t0).firstActionSeconds == nil)
        #expect(b.row(journalOutcome: "stopped by the user", tokens: Tokens(), now: t0).outcome == "cancelled")
        #expect(b.row(journalOutcome: "failed", tokens: Tokens(), now: t0).outcome == "failed")
    }

    @Test func perTurnListIsCapped() {
        var b = MetricsBuilder(began: t0, lane: "model")
        for i in 0..<200 { b.turn(id: "m\(i)", promptTokens: i) }
        let row = b.row(journalOutcome: "finished", tokens: Tokens(), now: t0)
        #expect(row.turns == 200)
        #expect(row.inputPerTurn.count == MetricsBuilder.maxTurnsKept)
    }

    @Test func logKeepsOnlyNewestRowsAndNoWords() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("metrics-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        for i in 0..<5 {
            MetricsLog.append(MetricsBuilder.local(lane: "native", began: t0, now: t0.addingTimeInterval(Double(i)), ok: true), to: url)
        }
        MetricsLog.trim(url, keep: 2)
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        let row = try JSONDecoder().decode(TaskMetrics.self, from: Data(lines[1].utf8))
        #expect(row.doneSeconds == 4 && row.lane == "native" && row.turns == 0)
    }
}
