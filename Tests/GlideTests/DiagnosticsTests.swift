import Foundation
import Testing
@testable import Glide

/// A thread that answers a ping only when told to.
private final class FrozenThread: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [() -> Void] = []
    private var count = 0
    var freezes: Int { lock.withLock { count } }
    func ping(_ block: @escaping () -> Void) { lock.withLock { waiting.append(block) } }
    func froze() { lock.withLock { count += 1 } }
    func answer() {
        let blocks = lock.withLock { () -> [() -> Void] in
            defer { waiting = [] }
            return waiting
        }
        blocks.forEach { $0() }
    }
}

@Test func watchdogReportsEachFreezeOnce() async throws {
    let thread = FrozenThread()
    Watchdog(seconds: 0.1, ping: thread.ping, onFreeze: thread.froze).start()
    #expect(await TestSetup.until(5) { thread.freezes == 1 })
    try await Task.sleep(nanoseconds: 500_000_000)
    // Once per freeze, not once per missed beat.
    #expect(thread.freezes == 1)
    thread.answer()
    #expect(await TestSetup.until(10) { thread.freezes == 2 }, "it notices the next freeze after the thread came back")
}

@Test func aReportToolThatHangsIsKilled() {
    let t0 = Date()
    Diagnostics.run("/bin/sleep", ["30"], within: 0.5)
    #expect(Date().timeIntervalSince(t0) < 5)
}

@Test func aReportSaysHowBusyGlideIs() {
    let load = Diagnostics.load()
    #expect(load.megabytes > 1)
    #expect(load.threads > 0)
    #expect(load.seconds > 0 && load.seconds < 86_400)
    #expect(load.cpu >= 0)
}

@Test func aReportNamesThePermissionsAndTakenKeys() {
    Diagnostics.takenKeys.withLock { $0 = ["test key"] }
    defer { Diagnostics.takenKeys.withLock { $0 = [] } }
    let lines = Diagnostics.machine().split(separator: "\n")
    #expect(lines.contains { $0.hasPrefix("Accessibility: ") })
    #expect(lines.contains("Keys taken by another app: test key"))
    #expect(!Diagnostics.machine().contains("unknown"))
}

@Test func reportedLogsAreShortAndHoldNoKeys() throws {
    let folder = TestSetup.workdir()
    defer { try? FileManager.default.removeItem(at: folder) }
    let lines = (1...300).map { "line \($0)" } + ["ANTHROPIC_API_KEY=sk-ant-abcdefghijklmnop1234", "in \(NSHomeDirectory())/Documents"]
    try lines.joined(separator: "\n").write(to: folder.appendingPathComponent("agent.log"), atomically: true, encoding: .utf8)
    try "x".write(to: folder.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
    let tails = Diagnostics.logTails(in: folder)
    #expect(tails.keys.sorted() == ["agent.log"])
    let tail = try #require(tails["agent.log"])
    #expect(tail.split(separator: "\n").count == 100)
    #expect(!tail.contains("abcdefghijklmnop"))
    #expect(tail.contains("in ~/Documents"))
}

@Test func onlyTheNewestReportsAreKept() throws {
    let folder = TestSetup.workdir(), files = FileManager.default, now = Date()
    defer { try? files.removeItem(at: folder) }
    func put(_ name: String, daysAgo: Double, isFolder: Bool = false) throws {
        let url = folder.appendingPathComponent(name)
        if isFolder { try files.createDirectory(at: url, withIntermediateDirectories: true) } else { try Data().write(to: url) }
        try files.setAttributes([.modificationDate: now.addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: url.path)
    }
    for day in 0..<4 { try put("freeze-\(day).zip", daysAgo: Double(day)) }
    try put("crash-cut-short", daysAgo: 2, isFolder: true)
    try put("report-being-made", daysAgo: 0, isFolder: true)
    try put("my notes.zip", daysAgo: 90)
    Diagnostics.prune(folder, keeping: 2, now: now)
    #expect(try files.contentsOfDirectory(atPath: folder.path).sorted() == ["freeze-0.zip", "freeze-1.zip", "my notes.zip", "report-being-made"])
}

@Test func reportHoldsAStackSample() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let zip = try #require(Diagnostics.save("test", in: folder))
    let listing = Process(), out = Pipe()
    listing.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
    listing.arguments = ["-1", zip.path]
    listing.standardOutput = out
    try listing.run()
    let names = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    #expect(names.contains("sample.txt"))
}
