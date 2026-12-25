import AVFoundation
import Carbon.HIToolbox
import Foundation
import os
import Speech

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
        // Names only, never a key. Only what is already known: this can run during a freeze, so it starts no command.
        let signIn = Providers.userSignIn(Providers.knownEnvironment)
        let fromSettings = signIn.env.keys.sorted() + (signIn.arguments.isEmpty ? [] : ["key helper"])
        let info = "Reason: \(reason)\n\(glideVersion)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)\nHands-free: \(Prefs.handsFree)\nAI: \(Prefs.provider)\nSign-in from Claude settings: \(fromSettings.joined(separator: ", "))\n\(tools())\(machine())\(usage())"
        try? info.write(to: dir.appendingPathComponent("info.txt"), atomically: true, encoding: .utf8)
        try? files.copyItem(at: glide.appendingPathComponent("voice.log"), to: dir.appendingPathComponent("voice.log"))
        for (name, text) in logTails() {
            try? text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        for crash in crashes(since: Date().addingTimeInterval(-7 * 86_400)) {
            try? files.copyItem(at: crash, to: dir.appendingPathComponent(crash.lastPathComponent))
        }
        let zip = folder.appendingPathComponent("\(dir.lastPathComponent).zip")
        func pack() { run("/usr/bin/ditto", ["-c", "-k", "--keepParent", dir.path, zip.path]) }
        // Packed once without the device list, which is slow, in case the app is killed while it is read.
        pack()
        run("/usr/sbin/system_profiler", ["SPAudioDataType", "SPDisplaysDataType"], to: dir.appendingPathComponent("devices.txt"))
        pack()
        prune(folder)
        return files.fileExists(atPath: zip.path) ? zip : nil
    }

    /// Keeps the newest reports, and removes the folder of one that never finished because Glide was closed meanwhile.
    static func prune(_ folder: URL, keeping count: Int = 10, now: Date = Date()) {
        let files = FileManager.default
        let mine = ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { report in ["freeze-", "crash-", "report-"].contains { report.lastPathComponent.hasPrefix($0) } }
            .map { (url: $0, date: (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        let zips = mine.filter { $0.url.pathExtension == "zip" }.sorted { $0.date > $1.date }
        let unfinished = mine.filter { $0.url.pathExtension.isEmpty && now.timeIntervalSince($0.date) > 86_400 }
        for old in Array(zips.dropFirst(count)) + unfinished { try? files.removeItem(at: old.url) }
    }

    /// The last check of each AI, and whether the login shell could be read.
    private static func tools() -> String {
        let shell = Providers.loginShell.failed ? "failed" : Providers.loginShell.known.isEmpty ? "not read" : "read"
        let found = [Provider.claude, .antigravity, .custom, .codex].compactMap(Providers.lastDetection).map {
            "\($0.provider.rawValue): \($0.problem?.rawValue ?? "ready"), \($0.account ?? "no account name")\n\($0.details)"
        }
        return (["Login shell: \(shell)"] + found).joined(separator: "\n") + "\n"
    }

    /// The last 100 lines each AI's command wrote about its own errors, without keys or the user's name.
    static func logTails(in folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Glide")) -> [String: String] {
        let logs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var tails: [String: String] = [:]
        for log in logs where log.pathExtension == "log" {
            guard let handle = try? FileHandle(forReadingFrom: log), let end = try? handle.seekToEnd() else { continue }
            defer { try? handle.close() }
            // The files grow to 1 MB, and the end is enough.
            try? handle.seek(toOffset: end > 65_536 ? end - 65_536 : 0)
            guard var data = try? handle.readToEnd() else { continue }
            // A line cut in half could start inside a key, which no rule would know.
            if end > 65_536 { data = Data(data.drop { $0 != 0x0A }) }
            let text = Redact.clean(String(decoding: data, as: UTF8.self)).replacingOccurrences(of: NSHomeDirectory(), with: "~")
            tails[log.lastPathComponent] = text.split(separator: "\n", omittingEmptySubsequences: false).suffix(100).joined(separator: "\n")
        }
        return tails
    }

    /// The keys another app holds, copied here by the main thread: a report made during a freeze can't ask it.
    static let takenKeys = OSAllocatedUnfairLock(initialState: Set<String>())

    /// The Mac, what Glide is allowed to do on it, and its keys. Nothing here waits for the main thread.
    static func machine() -> String {
        let microphone: String
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphone = "allowed"
        case .denied: microphone = "denied"
        case .restricted: microphone = "restricted"
        default: microphone = "not asked"
        }
        let speech: String
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: speech = "allowed"
        case .denied: speech = "denied"
        case .restricted: speech = "restricted"
        default: speech = "not asked"
        }
        let taken = takenKeys.withLock { $0.sorted() }
        return [
            "Mac: \(system("hw.model")), \(system("machdep.cpu.brand_string"))",
            "Accessibility: \(AXIsProcessTrusted() ? "allowed" : "off")",
            "Screen Recording: \(CGPreflightScreenCaptureAccess() ? "allowed" : "off")",
            "Microphone: \(microphone)",
            "Speech Recognition: \(speech)",
            "Ask key: \(Prefs.shortcutLabel), voice typing key: \(Prefs.dictationKey.short)",
            "Keys taken by another app: \(taken.isEmpty ? "none" : taken.joined(separator: ", "))",
            "Secure input: \(IsSecureEventInputEnabled() ? "on" : "off")",
        ].joined(separator: "\n") + "\n"
    }

    private static func system(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return "unknown" }
        return String(cString: value)
    }

    struct Load {
        var megabytes = 0.0
        var threads = 0
        /// Of one core, so several busy threads can be over 100.
        var cpu = 0.0
        var seconds = 0.0
    }

    /// Glide's own memory, threads, CPU use and age, asked from the kernel, which answers at once.
    static func load() -> Load {
        var load = Load()
        var memory = task_vm_info_data_t()
        var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let read = withUnsafeMutablePointer(to: &memory) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size) }
        }
        if read == KERN_SUCCESS { load.megabytes = Double(memory.phys_footprint) / 1_048_576 }

        var threads: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        if task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads {
            load.threads = Int(count)
            for i in 0..<Int(count) {
                var info = thread_basic_info()
                var size = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
                let read = withUnsafeMutablePointer(to: &info) {
                    $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { thread_info(threads[i], thread_flavor_t(THREAD_BASIC_INFO), $0, &size) }
                }
                if read == KERN_SUCCESS, info.flags & TH_FLAGS_IDLE == 0 { load.cpu += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100 }
                mach_port_deallocate(mach_task_self_, threads[i])
            }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        }

        var process = proc_bsdinfo()
        let length = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &process, length) == length {
            load.seconds = Date().timeIntervalSince1970 - Double(process.pbi_start_tvsec)
        }
        return load
    }

    private static func usage() -> String {
        let load = load()
        return String(format: "Memory: %.0f MB\nThreads: %d\nCPU: %.0f%%\nOpen for: %.0f minutes\n", load.megabytes, load.threads, load.cpu, load.seconds / 60)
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

    /// A tool that hangs is killed after `seconds`: the report goes on without it, and the watchdog can see the next freeze.
    static func run(_ tool: String, _ arguments: [String], to output: URL? = nil, within seconds: Double = 20) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        if let output, FileManager.default.createFile(atPath: output.path, contents: nil),
           let handle = try? FileHandle(forWritingTo: output) {
            p.standardOutput = handle
        }
        p.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        guard (try? p.run()) != nil else { return }
        if exited.wait(timeout: .now() + seconds) == .timedOut { kill(p.processIdentifier, SIGKILL) }
    }
}
