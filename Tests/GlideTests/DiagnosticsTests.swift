import Foundation
import Testing
@testable import Glide

@Test func watchdogReportsAThreadThatStopsAnswering() async throws {
    final class Count: @unchecked Sendable { var value = 0 }
    let freezes = Count()
    Watchdog(seconds: 0.1, ping: { _ in }, onFreeze: { freezes.value += 1 }).start()
    try await Task.sleep(nanoseconds: 500_000_000)
    // Once per freeze, not once per missed beat.
    #expect(freezes.value == 1)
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
