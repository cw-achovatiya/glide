import Testing
@testable import Glide

struct HoldTests {
    @Test func waitReturnsOnceReleased() async throws {
        let hold = Hold()
        #expect(hold.take())
        #expect(!hold.take())
        Task { try await Task.sleep(nanoseconds: 300_000_000); hold.release() }
        try await hold.wait()
        #expect(!hold.on)
    }

    @Test func waitGivesUpAfterItsLimit() async {
        let hold = Hold(limit: 0.4)
        _ = hold.take()
        await #expect(throws: GlideError.self) { try await hold.wait() }
    }
}
