import Foundation

/// Notices when the main thread stops answering. A frozen app can't be asked what it is doing, so this
/// looks from another thread.
final class Watchdog {
    private let seconds: Double
    private let ping: (@escaping () -> Void) -> Void
    private let onFreeze: () -> Void

    /// `ping` runs a block on the watched thread. The default also reaches it inside menus and alerts.
    init(seconds: Double = 5,
         ping: @escaping (@escaping () -> Void) -> Void = { block in
             CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, block)
             CFRunLoopWakeUp(CFRunLoopGetMain())
         },
         onFreeze: @escaping () -> Void) {
        self.seconds = seconds
        self.ping = ping
        self.onFreeze = onFreeze
    }

    func start() {
        Thread.detachNewThread { [seconds, ping, onFreeze] in
            while true {
                let answered = DispatchSemaphore(value: 0)
                ping { answered.signal() }
                // This clock stops while the Mac sleeps, so waking up is not taken for a freeze.
                if answered.wait(timeout: .now() + seconds) == .timedOut {
                    onFreeze()
                    answered.wait()
                }
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }
}

/// Problem reports for freezes and crashes on Macs we can't see. They stay on the Mac until the user
/// sends one, and never hold what was said or what was on the screen.
enum Diagnostics {
    private static let glide = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".glide")
    static let folder = glide.appendingPathComponent("reports")

    /// Zips what is known right now and returns the zip. Takes some seconds, and works while the main thread is stuck.
    @discardableResult
    static func save(_ reason: String, in folder: URL = Diagnostics.folder) -> URL? {
        let files = FileManager.default
        let stamp = Date().formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                                               timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let dir = folder.appendingPathComponent("\(reason)-\(stamp)")
        do {
            try files.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return nil
        }
        defer { try? files.removeItem(at: dir) }
        // The sample comes first: a frozen app is usually force quit within seconds.
        run("/usr/bin/sample", ["\(getpid())", "3", "-file", dir.appendingPathComponent("sample.txt").path])
        // Names only, never a key.
        let signIn = Providers.userSignIn()
        let fromSettings = signIn.env.keys.sorted() + (signIn.arguments.isEmpty ? [] : ["key helper"])
        let info = "Reason: \(reason)\n\(glideVersion)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)\nHands-free: \(Prefs.handsFree)\nAI: \(Prefs.provider)\nSign-in from Claude settings: \(fromSettings.joined(separator: ", "))\n"
        try? info.write(to: dir.appendingPathComponent("info.txt"), atomically: true, encoding: .utf8)
        try? files.copyItem(at: glide.appendingPathComponent("voice.log"), to: dir.appendingPathComponent("voice.log"))
        for crash in crashes(since: Date().addingTimeInterval(-7 * 86_400)) {
            try? files.copyItem(at: crash, to: dir.appendingPathComponent(crash.lastPathComponent))
        }
        let zip = folder.appendingPathComponent("\(dir.lastPathComponent).zip")
        func pack() { run("/usr/bin/ditto", ["-c", "-k", "--keepParent", dir.path, zip.path]) }
        // Packed once without the device list, which is slow, in case the app is killed while it is read.
        pack()
        run("/usr/sbin/system_profiler", ["SPAudioDataType", "SPDisplaysDataType"], to: dir.appendingPathComponent("devices.txt"))
        pack()
        return files.fileExists(atPath: zip.path) ? zip : nil
    }

    /// The crash reports macOS wrote for Glide after `date`.
    static func crashes(since date: Date,
                        in folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")) -> [URL] {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return found.filter {
            $0.lastPathComponent.hasPrefix("Glide-") && $0.pathExtension == "ips"
                && ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > date
        }
    }

    /// Whether Glide crashed or froze since the last launch. A crash gets its report here.
    static func troubleSinceLastLaunch() -> Bool {
        let key = "diagnosticsSeen"
        let seen = UserDefaults.standard.object(forKey: key) as? Date ?? Date().addingTimeInterval(-86_400)
        UserDefaults.standard.set(Date(), forKey: key)
        if !crashes(since: seen).isEmpty { return save("crash") != nil }
        let reports = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return reports.contains {
            $0.lastPathComponent.hasPrefix("freeze-")
                && ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > seen
        }
    }

    private static func run(_ tool: String, _ arguments: [String], to output: URL? = nil) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        if let output, FileManager.default.createFile(atPath: output.path, contents: nil),
           let handle = try? FileHandle(forWritingTo: output) {
            p.standardOutput = handle
        }
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        p.waitUntilExit()
    }
}
