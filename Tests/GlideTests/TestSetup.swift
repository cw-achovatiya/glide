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

    /// Seconds of work `body` takes. Time spent waiting for a turn on a busy machine is not the code's fault.
    static func work(_ body: () -> Void) -> Double {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        body()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
    }

    /// Empty preferences kept in memory only. A suite with a name of its own leaves a file in ~/Library/Preferences.
    static func defaults() -> UserDefaults { MemoryDefaults() }

    /// A private folder for an Agent's files, so tests never write the installed app's `~/.glide`.
    static func workdir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glide-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Puts a shell script at `path`, to be run as a command. macOS checks each new program file for about a second,
    /// one at a time, so with many tests at once a script of its own could start after ten. All share one file that
    /// was checked already, and it reads the script lying beside the link it was started by.
    static func command(at path: String, _ script: String) throws {
        try script.write(toFile: path + ".body", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: try launcher.get())
    }

    /// Kept between runs, so it is checked once.
    private static let launcher = Result {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("glide-test-launcher.sh").path
        if !FileManager.default.isExecutableFile(atPath: path) {
            try "#!/bin/sh\n. \"$0.body\"\n".write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        return path
    }
}

/// The typed getters and setters all go through these three.
private final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
}
