import Foundation

/// Keeps Glide's hands off the Mac while the user is using it. A held task waits; it is not stopped.
final class Hold: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private let limit: TimeInterval

    /// Under the ten minutes a tool call is allowed to take.
    init(limit: TimeInterval = 540) {
        self.limit = limit
    }

    var on: Bool { lock.withLock { held } }

    /// False if it was already held.
    func take() -> Bool {
        lock.withLock {
            guard !held else { return false }
            held = true
            return true
        }
    }

    func release() { lock.withLock { held = false } }

    func wait() async throws {
        let began = Date()
        while on {
            guard Date().timeIntervalSince(began) < limit else {
                throw GlideError("The user is still using the Mac, so Glide is paused. Call look to keep waiting for them. Do nothing else.")
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}
