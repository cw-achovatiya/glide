import Foundation
import Testing
@testable import Glide

struct UtterancePauseTests {
    @Test(arguments: [
        ("open my calendar", 0.8), ("Scroll down.", 0.55), ("stop", 1.1), ("Stop, don't send that", 1.1),
        ("Now I want you to ask about something", 2.6), ("Can you properly refine the message, so it seems like?", 3.0),
        ("open the folder and", 2.6), ("Chrome kholo aur", 2.6),
        ("download it as HTML and send it to Keval bhai", 3.0), ("tell Neha the build is done", 3.0),
    ])
    func waitsLongerForUnfinishedSpeechAndForSends(text: String, seconds: Double) {
        #expect(Listener.pause(after: text) == seconds)
    }
}

@MainActor
struct AheadTests {
    @Test func aResultStartedEarlyIsUsedOnlyForTheSameKey() async {
        let ahead = Ahead<String, Int>()
        ahead.start("open chrome") { 1 }
        #expect(ahead.take("open chrome and search") == nil)
        ahead.start("open chrome") { 2 }
        #expect(await ahead.take("open chrome")?.value == 2)
        #expect(ahead.take("open chrome") == nil)
    }
}

struct UsageTests {
    @Test func totalsAddUpPerSourceAndRespectTheStartDate() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("glide-usage-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date()
        Usage.record("task", Tokens(input: 1, output: 2, cacheWrite: 3, cacheRead: 4), to: url, at: now)
        Usage.record("task", Tokens(output: 5), to: url, at: now)
        Usage.record("hands-free", Tokens(input: 7), to: url, at: now - 3 * 86400)
        #expect(Usage.totals(in: url) == ["task": Tokens(input: 1, output: 7, cacheWrite: 3, cacheRead: 4), "hands-free": Tokens(input: 7)])
        #expect(Usage.totals(since: now - 86400, in: url).keys.sorted() == ["task"])
    }
}

struct TokenFileTests {
    @Test func onlyFilesOfProcessesThatAreGoneAreRemoved() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("glide-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let names = ["mcp-111.json", "mcp-222.json", "mcp-notes.json", "journal.jsonl"]
        for name in names { try Data().write(to: dir.appendingPathComponent(name)) }
        Agent.removeStaleTokenFiles(in: dir) { $0 == 222 }
        #expect(try fm.contentsOfDirectory(atPath: dir.path).sorted() == ["journal.jsonl", "mcp-222.json", "mcp-notes.json"])
    }
}
