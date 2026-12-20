import Foundation

/// The app ignores SIGPIPE in main.swift; tests that write into a fake child that quit need the same, set once.
enum TestSetup {
    private static let pipesIgnored: Void = { signal(SIGPIPE, SIG_IGN) }()
    static func ignoreBrokenPipes() { _ = pipesIgnored }

    /// A private folder for an Agent's files, so tests never write the installed app's `~/.glide`.
    static func workdir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glide-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
