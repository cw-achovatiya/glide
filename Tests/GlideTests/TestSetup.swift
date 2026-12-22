import Foundation

/// The app ignores SIGPIPE in main.swift; tests that write into a fake child that quit need the same, set once.
enum TestSetup {
    private static let pipesIgnored: Void = { signal(SIGPIPE, SIG_IGN) }()
    static func ignoreBrokenPipes() { _ = pipesIgnored }

    /// Waits without holding the thread. Tests share a few threads with the code under test, so one that blocks
    /// stalls it on a small machine such as the CI runner.
    static func signalled(_ semaphore: DispatchSemaphore, within seconds: Double) async -> Bool {
        await until(seconds) { semaphore.wait(timeout: .now()) == .success }
    }

    static func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return true
    }

    /// A private folder for an Agent's files, so tests never write the installed app's `~/.glide`.
    static func workdir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glide-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
