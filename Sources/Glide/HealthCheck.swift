import AVFoundation
import AppKit
import Carbon.HIToolbox
import CoreAudio
import ScreenCaptureKit
import Speech
import SwiftUI

enum HealthStatus {
    case ok, warn, fail, running, skipped

    /// Problems first in the report.
    var rank: Int {
        switch self {
        case .fail: return 0
        case .warn: return 1
        case .running: return 2
        case .ok: return 3
        case .skipped: return 4
        }
    }

    var label: String {
        switch self {
        case .ok: return "OK"
        case .warn: return "CHECK"
        case .fail: return "BROKEN"
        case .running: return "RUNNING"
        case .skipped: return "SKIPPED"
        }
    }
}

struct HealthItem: Identifiable, @unchecked Sendable {
    var id = ""
    var title = ""
    var status: HealthStatus
    var detail: String
    var fix: String?
    var actionTitle = "Open Settings"
    var action: (() -> Void)?
    /// What macOS said or where the check looked, only for the copied report.
    var technical: String?

    init(id: String = "", title: String = "", _ status: HealthStatus, _ detail: String,
         fix: String? = nil, technical: String? = nil, actionTitle: String = "Open Settings", action: (() -> Void)? = nil) {
        self.technical = technical
        self.id = id
        self.title = title
        self.status = status
        self.detail = detail
        self.fix = fix
        self.actionTitle = actionTitle
        self.action = action
    }
}

extension Prefs {
    /// Set once the health check has run by itself, so it only does that after a fresh install.
    static var healthChecked: Bool {
        get { UserDefaults.standard.bool(forKey: "healthChecked") }
        set { UserDefaults.standard.set(newValue, forKey: "healthChecked") }
    }
}

/// Checks every part of Glide on this Mac and says, in plain words, what does not work and how to fix it.
@MainActor
final class HealthCheck: ObservableObject {
    @Published private(set) var items: [HealthItem] = []
    @Published private(set) var running = false

    /// Keys App.swift could not register because another app has them: GlideAction raw values, or `askKeyID`.
    nonisolated(unsafe) static var bindFailures: Set<String> = []
    static let askKeyID = "askGlide"
    /// Set by App.swift: shows Settings > AI. Called on the main thread.
    nonisolated(unsafe) static var openAISettings: (() -> Void)?
    /// Set by App.swift: shows one page of Glide's Settings. Called on the main thread.
    nonisolated(unsafe) static var openSettings: ((SettingsTab) -> Void)?
    /// The first Claude Code with `--permission-prompts`, the newest flag Glide passes.
    nonisolated static let minimumClaude = "2.1.259"

    private nonisolated static let timeout = 4.0

    nonisolated init() {}

    private var checks: [(String, String, () async -> HealthItem)] {
        // macOS answers on a thread of its own.
        func again(_ id: String) -> @Sendable () -> Void {
            { [weak self] in Task { @MainActor in await self?.recheck(id) } }
        }
        return [
            ("system", "This Mac", { Self.system() }),
            // A slow shell profile alone may take 15 seconds, and each command after it 10 or 20.
            ("ai", "AI connection", {await Self.limited(45, "Something that runs each time Terminal opens may be slow.") { await Self.ai() } }),
            ("microphone", "Microphone", { await Self.microphone(again: again("microphone")) }),
            ("speech", "Speech recognition", { Self.speech(again: again("speech")) }),
            ("models", "Speech models", { Self.models() }),
            ("speaker", "Speaker", { Self.speaker() }),
            ("accessibility", "Accessibility and keys", { Self.accessibility() }),
            ("screen", "Screen Recording", { await Self.screen() }),
            ("shortcuts", "Shortcuts", { Self.shortcuts() }),
            ("keyboard", "Keyboard layout", { Self.keyboard() }),
        ]
    }

    /// One row again, in its place, after the user answered macOS's question.
    private func recheck(_ id: String) async {
        guard !running, let i = items.firstIndex(where: { $0.id == id }), let (_, title, check) = checks.first(where: { $0.0 == id }) else { return }
        running = true
        defer { running = false }
        items[i] = HealthItem(id: id, title: title, .running, "Checking…")
        var result = await check()
        result.id = id
        result.title = title
        items[i] = result
    }

    func run() async {
        guard !running else { return }
        running = true
        defer { running = false }
        let checks = checks
        // Every row is there from the start, so none is pushed down while they fill in.
        items = checks.map { HealthItem(id: $0.0, title: $0.1, .running, "Checking…") }
        for (i, (id, title, check)) in checks.enumerated() {
            var result = await check()
            result.id = id
            result.title = title
            items[i] = result
        }
    }

    var summary: String { Self.summary(items) }
    func report() -> String { Self.render(items) }

    // MARK: Pure parts

    nonisolated static func summary(_ items: [HealthItem]) -> String {
        let problems = items.filter { $0.status == .fail || $0.status == .warn }.count
        switch problems {
        case 0: return "Everything works"
        case 1: return "1 thing needs attention"
        default: return "\(problems) things need attention"
        }
    }

    nonisolated static func ordered(_ items: [HealthItem]) -> [HealthItem] {
        items.enumerated()
            .sorted { ($0.element.status.rank, $0.offset) < ($1.element.status.rank, $1.offset) }
            .map(\.element)
    }

    /// Plain text to paste to whoever is helping. Holds device names and settings, never what the user said or asked.
    nonisolated static func render(_ items: [HealthItem]) -> String {
        var lines = ["Glide health check", summary(items), ""]
        for item in ordered(items) {
            lines.append("[\(item.status.label)] \(item.title): \(item.detail)")
            if let fix = item.fix, item.status != .ok { lines.append("    Fix: \(fix)") }
            if let technical = item.technical { lines.append("    Details: \(technical)") }
        }
        return lines.joined(separator: "\n")
    }

    /// 2.1.3 >= 2.0.0. Nil when the text has no version number.
    nonisolated static func versionAtLeast(_ text: String, _ minimum: String) -> Bool? {
        func numbers(_ s: String) -> [Int]? {
            guard let word = s.split(separator: " ").first(where: { $0.first?.isNumber == true }) else { return nil }
            let parts = word.split(separator: ".").compactMap { part in Int(part.prefix { $0.isNumber }) }
            return parts.isEmpty ? nil : parts
        }
        guard let have = numbers(text), let need = numbers(minimum) else { return nil }
        for i in 0..<max(have.count, need.count) {
            let a = i < have.count ? have[i] : 0, b = i < need.count ? need[i] : 0
            if a != b { return a > b }
        }
        return true
    }

    // MARK: Helpers

    private nonisolated static func open(_ url: String) -> () -> Void {
        { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
    }

    private nonisolated static func settings(_ tab: SettingsTab) -> (() -> Void)? {
        openSettings.map { open in { open(tab) } }
    }

    /// The page's name in System Settings, which newer versions of macOS changed.
    private nonisolated static var screenPane: String {
        if #available(macOS 15, *) { return "Screen & System Audio Recording" }
        return "Screen Recording"
    }

    private nonisolated static let privacy = "x-apple.systempreferences:com.apple.preference.security?"
    private nonisolated static let soundPane = "x-apple.systempreferences:com.apple.Sound-Settings.extension"
    private nonisolated static let keyboardPane = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"

    /// Stops waiting after `seconds`; the work is cancelled, but may keep going in the background.
    private static func limited(_ seconds: Double = timeout, _ cause: String = "", _ work: @escaping @Sendable () async -> HealthItem) async -> HealthItem {
        let slow = HealthItem(.warn, "This check took more than \(Int(seconds)) seconds and was stopped.\(cause.isEmpty ? "" : " \(cause)")",
                              fix: "Run the health check again. If it keeps happening, copy the report and send it to whoever is helping you.")
        return await withCheckedContinuation { c in
            let once = Once()
            let running = Task.detached { let r = await work(); once.run { c.resume(returning: r) } }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                once.run { c.resume(returning: slow) }
                running.cancel()
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func run(_ f: () -> Void) {
            let first = lock.withLock { () -> Bool in
                defer { done = true }
                return !done
            }
            if first { f() }
        }
    }

    private nonisolated static func offMain<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: work()) } }
    }

    // MARK: Checks

    private static func system() -> HealthItem {
        var arm: Int32 = 0, translated: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let isArm = sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0) == 0 && arm == 1
        size = MemoryLayout<Int32>.size
        let rosetta = sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0) == 0 && translated == 1
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "dev") (\(info?["CFBundleVersion"] as? String ?? "-"))"
        let screens = NSScreen.screens.count
        let detail = "Glide \(version), \(ProcessInfo.processInfo.operatingSystemVersionString), "
            + "\(isArm ? "Apple chip" : "Intel chip"), \(screens) display\(screens == 1 ? "" : "s")."
        guard !rosetta else {
            return HealthItem(.warn, detail + " This copy of Glide was made for Intel Macs, so turning speech into text is slow.",
                              fix: "Install Glide again to get the version for Apple chips.", technical: "running through Rosetta")
        }
        return HealthItem(.ok, detail)
    }

    /// The connection chosen in Settings > AI, or for Automatic the first AI that is ready. Uses none of the plan.
    private nonisolated static func ai() async -> HealthItem {
        func checked(_ provider: Provider) async -> (ready: Bool, item: HealthItem) {
            let found = await Providers.detect(provider, refresh: provider != .antigravity || Prefs.provider != "auto")
            var item = item(found, on: ConnectionMemory.shared.connection(provider))
            item.technical = found.details.replacingOccurrences(of: "\n", with: "\n    ")
            return (found.ready, item)
        }
        if let chosen = Provider(rawValue: Prefs.provider) { return await checked(chosen).item }
        let claude = await checked(.claude)
        if !claude.ready, case let antigravity = await checked(.antigravity), antigravity.ready { return antigravity.item }
        return claude.item
    }

    /// What a check of an AI found, with the button that fixes it.
    nonisolated static func item(_ found: Detection, on connection: Connection) -> HealthItem {
        // A sentence about a key does not say whose key it is.
        let name = found.reason == nil ? "" : "\(connection.name): "
        guard let problem = found.problem else {
            return HealthItem(.ok, name + found.message + (found.path.map { " Found at \(($0 as NSString).abbreviatingWithTildeInPath)." } ?? ""))
        }
        let signIn = "Click Sign in. A window with text opens. Follow the steps there, then come back."
        switch (problem, found.provider) {
        // A key, a server or an AWS account of the user's own is put right where it was filled in.
        case (.notSetUp, _) where found.trouble == .awsSignedOut:
            return HealthItem(.fail, name + found.message, fix: signIn, actionTitle: "Sign in",
                              action: { Task { @MainActor in Connections.shared.fix(connection) } })
        case (.notSetUp, _):
            return HealthItem(.fail, name + found.message, fix: "Correct it in Settings > AI.", actionTitle: "Open AI settings", action: openAISettings)
        case (.noServer, .custom):
            return HealthItem(.fail, name + found.message, fix: "Check that the server is running and that its address in Settings > AI is right.",
                              actionTitle: "Open AI settings", action: openAISettings)
        case (.noServer, _) where FriendlyError.usesUnsupportedProxy():
            return HealthItem(.fail, name + "This Mac uses an automatic or SOCKS proxy, which the AI can't use.",
                              fix: "Ask your network administrator for a secure web proxy (HTTPS) and add it in System Settings > Network. Then check the internet connection again here.",
                              actionTitle: "Open Network settings", action: open("x-apple.systempreferences:com.apple.Network-Settings.extension"))
        case (.noServer, _):
            return HealthItem(.fail, name + found.message, fix: "Check your internet connection, then run the health check again.")
        case (.missing, .codex):
            return HealthItem(.fail, found.message, fix: "Click Install Codex to open its page. Then sign in with ChatGPT, or pick another AI in Settings > AI.",
                              actionTitle: "Install Codex", action: CodexTerminal.openInstallPage)
        case (.missing, .antigravity):
            return HealthItem(.fail, found.message, fix: "Click Install Antigravity to open its page. Then sign in, or pick another AI in Settings > AI.",
                              actionTitle: "Install Antigravity", action: ClaudeTerminal.openAntigravityPage)
        case (.missing, _):
            return HealthItem(.fail, found.message, fix: "Install Claude Code from claude.com/claude-code, then sign in.",
                              actionTitle: "Open download page", action: ClaudeTerminal.openDownloadPage)
        case (.outdated, _):
            return HealthItem(.fail, found.message, fix: "Click Update now. A window with text opens and updates it. Come back when it says it is done.",
                              actionTitle: "Update now", action: { ClaudeTerminal.run(["update"]) })
        case (.signedOut, .codex), (.paidKey, _):
            return HealthItem(.fail, found.message, fix: "Click Sign in. A window with text opens. Choose ChatGPT there, then come back.",
                              actionTitle: "Sign in", action: CodexTerminal.signIn)
        case (.signedOut, .antigravity):
            return HealthItem(.fail, found.message, fix: signIn, actionTitle: "Sign in",
                              action: { ClaudeTerminal.open("agy", ["login"], file: "sign-in-antigravity.command") })
        case (.signedOut, _):
            return HealthItem(.fail, found.message, fix: signIn, actionTitle: "Sign in", action: { ClaudeTerminal.run([]) })
        case (.noQuota, _):
            return HealthItem(.fail, found.message, fix: "Wait until it resets, or pick another AI in Settings > AI.")
        case (.noAnswer, _), (.stopped, _):
            return HealthItem(.warn, found.message, fix: "Open the Terminal app, type \(found.provider.command), and check that it starts.")
        }
    }

    private static func microphone(again: @escaping @Sendable () -> Void) async -> HealthItem {
        let pane = open(privacy + "Privacy_Microphone")
        guard let device = AVCaptureDevice.default(for: .audio)?.localizedName else {
            return HealthItem(.warn, "This Mac has no microphone, so you can only type to Glide.",
                              fix: "To talk to Glide, plug in a microphone or connect a headset, then check again.")
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            return HealthItem(.warn, "Glide has not asked to use the microphone yet.",
                              fix: "Press Allow.", actionTitle: "Allow") {
                AVCaptureDevice.requestAccess(for: .audio) { @Sendable _ in again() }
            }
        default:
            return HealthItem(.fail, "Glide is not allowed to use the microphone, so it cannot hear you.",
                              fix: "Turn on Glide in System Settings > Privacy & Security > Microphone.", action: pane)
        }
        return await limited {
            let r = await offMain { captureOneSecond() }
            let technical = "\(Int(r.rate / 1000)) kHz, \(r.buffers) buffers\(r.error.map { ", \($0)" } ?? "")"
            if r.error != nil {
                return HealthItem(.fail, "\(device). The microphone could not start.",
                                  fix: "Pick another input in System Settings > Sound > Input, or unplug and replug the microphone.",
                                  technical: technical, action: open(soundPane))
            }
            if r.buffers == 0 {
                return HealthItem(.fail, "\(device). The microphone sent nothing in one second.",
                                  fix: "Pick another input in System Settings > Sound > Input, then restart Glide.",
                                  technical: technical, action: open(soundPane))
            }
            if r.peak == 0 {
                return HealthItem(.fail, "\(device). Your microphone sends no sound: it is muted, blocked or the input volume is at zero.",
                                  fix: "Raise the input volume in System Settings > Sound > Input, and check any mute switch on the microphone.",
                                  technical: technical, action: open(soundPane))
            }
            if r.peak < 0.001 {
                return HealthItem(.warn, "\(device). The microphone sends almost no sound.",
                                  fix: "Raise the input volume in System Settings > Sound > Input, or move closer to the microphone.",
                                  technical: technical, action: open(soundPane))
            }
            return HealthItem(.ok, "\(device). Heard sound in a one-second test.", technical: technical)
        }
    }

    private final class Level: @unchecked Sendable {
        let lock = NSLock()
        var buffers = 0
        var peak: Float = 0
    }

    /// Listens for one second with its own engine, so it never touches the one Glide listens with.
    private nonisolated static func captureOneSecond() -> (buffers: Int, peak: Float, rate: Double, error: String?) {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return (0, 0, 0, "no input device") }
        let level = Level()
        defer {
            engine.stop()
            input.removeTap(onBus: 0)
        }
        do {
            // A microphone that changes at this moment makes these raise instead of throw.
            try catching {
                input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                    guard let channel = buffer.floatChannelData?[0] else { return }
                    var peak: Float = 0
                    for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(channel[i])) }
                    level.lock.withLock {
                        level.buffers += 1
                        level.peak = max(level.peak, peak)
                    }
                }
                try engine.start()
            }
        } catch { return (0, 0, format.sampleRate, error.localizedDescription) }
        Thread.sleep(forTimeInterval: 1)
        return level.lock.withLock { (level.buffers, level.peak, format.sampleRate, nil) }
    }

    private static func speech(again: @escaping @Sendable () -> Void) -> HealthItem {
        let pane = open(privacy + "Privacy_SpeechRecognition")
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: break
        case .notDetermined:
            return HealthItem(.warn, "Glide has not asked to use Speech Recognition yet.",
                              fix: "Press Allow.", actionTitle: "Allow") {
                SFSpeechRecognizer.requestAuthorization { @Sendable _ in again() }
            }
        default:
            return HealthItem(.fail, "Glide is not allowed to use Speech Recognition, so your voice cannot become text.",
                              fix: "Turn on Glide in System Settings > Privacy & Security > Speech Recognition.", action: pane)
        }
        let language = Prefs.language
        let name = Locale.current.localizedString(forIdentifier: language) ?? language
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)) else {
            return HealthItem(.fail, "macOS can't turn \(name) into text.", fix: "Pick another language in Settings > Voice.",
                              actionTitle: "Open Voice settings", action: settings(.voice))
        }
        let detail = recognizer.supportsOnDeviceRecognition ? "\(name) is turned into text on this Mac." : "\(name) is sent to Apple to be turned into text."
        if !Permission.dictationOn {
            // Apple's recogniser returns nothing when both Dictation and Siri are off.
            let builtIn = SpeechModelStore.shared.selected == .apple
            return HealthItem(builtIn ? .fail : .warn, detail + " Dictation is off, so Apple's recogniser hears nothing.",
                              fix: "Turn on Dictation in System Settings > Keyboard.", action: open(keyboardPane))
        }
        if !recognizer.isAvailable {
            return HealthItem(.fail, detail + " Apple's recogniser is not available right now.",
                              fix: recognizer.supportsOnDeviceRecognition
                                  ? "Restart your Mac, then run the health check again."
                                  : "Check your internet connection: this language needs it.")
        }
        return HealthItem(.ok, detail + " Dictation is on.")
    }

    private static func models() -> HealthItem {
        let store = SpeechModelStore.shared
        let listening = store.selected, voice = store.selectedVoice
        let fm = FileManager.default
        let folder = fm.fileExists(atPath: store.root.path) ? store.root : store.root.deletingLastPathComponent()
        let writable = fm.isWritableFile(atPath: folder.path)
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let freeMB = values?.volumeAvailableCapacityForImportantUsage.map { Int($0 / 1_000_000) }
        var detail = "Listening with \(listening.name), speaking with \(voice.name)."
        if let freeMB { detail += " \(freeMB >= 1000 ? "\(freeMB / 1000) GB" : "\(freeMB) MB") free." }
        if store.state(listening) != .installed || store.state(voice) != .installed {
            return HealthItem(.warn, detail + " The chosen model is not ready, so Glide uses the built-in one.",
                              fix: "Download the model again in Settings > Voice.", actionTitle: "Open Voice settings", action: settings(.voice))
        }
        if !writable {
            return HealthItem(.fail, detail + " Glide cannot save models on this Mac.",
                              fix: "Check that your user account can write to its Application Support folder.")
        }
        if let freeMB, freeMB < 500 {
            return HealthItem(.warn, detail + " Less than 500 MB is free, so downloads may fail.",
                              fix: "Free up some disk space.")
        }
        return HealthItem(.ok, detail)
    }

    private static func speaker() -> HealthItem {
        let voices = AVSpeechSynthesisVoice.speechVoices().count
        let spoken = Prefs.speakReplies ? "" : " Spoken replies are off in Settings > Voice."
        guard let out = outputDevice() else {
            return HealthItem(.fail, "No speaker or headphones are connected, so Glide cannot talk.",
                              fix: "Connect a speaker or pick an output in System Settings > Sound.", action: open(soundPane))
        }
        let volume = out.volume.map { ", volume \(Int($0 * 100))%" } ?? ""
        let detail = "\(out.name)\(volume). \(voices) Mac voices installed.\(spoken)"
        if out.muted == true {
            return HealthItem(.fail, detail + " Your Mac's sound is muted.",
                              fix: "Press the volume-up key, or unmute in System Settings > Sound.", action: open(soundPane))
        }
        if let v = out.volume, v < 0.05 {
            return HealthItem(.warn, detail + " The volume is almost off.", fix: "Press the volume-up key.", action: open(soundPane))
        }
        if voices == 0 {
            return HealthItem(.fail, detail + " This Mac has no voices to speak with.",
                              fix: "Add a voice in System Settings > Accessibility > Spoken Content > System Voice.")
        }
        return HealthItem(.ok, detail)
    }

    private nonisolated static func outputDevice() -> (name: String, muted: Bool?, volume: Float?)? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }

        var name: Unmanaged<CFString>?
        address.mSelector = kAudioObjectPropertyName
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let label = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr
            ? (name?.takeRetainedValue() as String?) ?? "Speaker" : "Speaker"

        // Some devices only have per-channel controls, or none at all (HDMI).
        func read<T>(_ selector: AudioObjectPropertySelector, _ zero: T) -> T? {
            for element in [kAudioObjectPropertyElementMain, 1] {
                var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
                guard AudioObjectHasProperty(device, &a) else { continue }
                var value = zero
                var s = UInt32(MemoryLayout<T>.size)
                if AudioObjectGetPropertyData(device, &a, 0, nil, &s, &value) == noErr { return value }
            }
            return nil
        }
        let muted = read(kAudioDevicePropertyMute, UInt32(0)).map { $0 != 0 }
        let volume = read(kAudioDevicePropertyVolumeScalar, Float32(0))
        return (label, muted, volume)
    }

    private static func accessibility() -> HealthItem {
        guard AXIsProcessTrusted() else {
            return HealthItem(.fail, "Glide is not allowed to use Accessibility, so it cannot click, type or notice your voice typing key.",
                              fix: "Turn on Glide in System Settings > Privacy & Security > Accessibility.",
                              action: Permission.all.first { $0.title == "Accessibility" }?.request)
        }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
                                          userInfo: nil) else {
            return HealthItem(.fail, "Accessibility is on, but macOS still blocks Glide from noticing keys.",
                              fix: "In System Settings > Privacy & Security > Accessibility, remove Glide with the minus button, add it again, then restart Glide.",
                              action: open(privacy + "Privacy_Accessibility"))
        }
        CFMachPortInvalidate(tap)
        // macOS keeps keys from every other app while this is on, and no call Glide makes fails.
        if IsSecureEventInputEnabled() {
            return HealthItem(.warn, "Another app is hiding your typing from Glide, so its shortcut and answer keys may not work.",
                              fix: "Leave any password field, lock your password manager, or turn off Secure Keyboard Entry in Terminal's menu. Then check again.")
        }
        return HealthItem(.ok, "Allowed. Glide can click, type and notice keys.")
    }

    private static func screen() async -> HealthItem {
        let pane = open(privacy + "Privacy_ScreenCapture")
        guard CGPreflightScreenCaptureAccess() else {
            return HealthItem(.fail, "Glide is not allowed to record the screen, so it cannot see what you see.",
                              fix: "Turn on Glide in System Settings > Privacy & Security > \(screenPane), then restart Glide.",
                              action: Permission.all.first { $0.title == "Screen Recording" }?.ask)
        }
        return await limited {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first else {
                    return HealthItem(.fail, "Screen Recording is on, but macOS lists no display.",
                                      fix: "Restart Glide. If it keeps happening, restart your Mac.")
                }
                let config = SCStreamConfiguration()
                config.width = 320
                config.height = 200
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(display: display, excludingApplications: content.applications.filter { NeverTouch.blocks(bundle: $0.bundleIdentifier) },
                                                   exceptingWindows: []), configuration: config)
                return HealthItem(.ok, "Allowed. Took a small test picture of your screen (\(image.width)×\(image.height)); it was not kept.")
            } catch {
                return HealthItem(.fail, "Screen Recording is on, but Glide couldn't take a test picture of your screen.",
                                  fix: "In System Settings > Privacy & Security > \(screenPane), turn Glide off and on again, then restart Glide.",
                                  technical: error.localizedDescription, action: pane)
            }
        }
    }

    private static func shortcuts() -> HealthItem {
        let keys = [(askKeyID, Prefs.shortcutLabel, "Ask Glide")]
            + GlideAction.allCases.compactMap { a in Shortcuts.shortcut(for: a).map { (a.rawValue, $0.label, a.title) } }
        let failed = keys.filter { bindFailures.contains($0.0) }
        guard failed.isEmpty else {
            let list = failed.map { "\($0.1) (\($0.2))" }.joined(separator: ", ")
            return HealthItem(.fail, "Another app already uses \(list), so \(failed.count == 1 ? "it does" : "they do") nothing in Glide.",
                              fix: "Pick a different key in Settings > Shortcuts.", actionTitle: "Open Shortcuts settings", action: settings(.shortcuts))
        }
        for action in GlideAction.allCases {
            guard let saved = Shortcuts.shortcut(for: action), let why = Shortcuts.refusal(saved) else { continue }
            return HealthItem(.warn, "\(action.title): \(why)", fix: "Pick a different key in Settings > Shortcuts.",
                              actionTitle: "Open Shortcuts settings", action: settings(.shortcuts))
        }
        return HealthItem(.ok, "All \(keys.count) keys work: " + keys.map(\.1).joined(separator: ", ") + ".")
    }

    private static func keyboard() -> HealthItem {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return HealthItem(.ok, "Could not read the keyboard layout.")
        }
        let name = TISGetInputSourceProperty(source, kTISPropertyLocalizedName)
            .map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? "Unknown"
        let ascii = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable)
            .map { CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque($0).takeUnretainedValue()) } ?? true
        return HealthItem(.ok, ascii ? "\(name)." : "\(name). It does not type Latin letters, so shortcuts may need another layout.")
    }
}

/// Setup for Codex the way `ClaudeTerminal` does it for Claude: a page to install from, and a Terminal window that signs in.
enum CodexTerminal {
    static func openInstallPage() {
        if let page = URL(string: "https://github.com/openai/codex") { NSWorkspace.shared.open(page) }
    }

    static func signIn() { ClaudeTerminal.open("codex", ["login"], file: "sign-in-codex.command") }
}

/// The Health check card at the top of Settings > Permissions.
struct HealthCheckSection: View {
    @ObservedObject var health: HealthCheck

    var body: some View {
        SettingsCard("Health check", footer: health.items.isEmpty || health.running
            ? "Tests every part of Glide on this Mac and says how to fix what doesn't work."
            : health.summary) {
            ForEach(health.items) { item in
                row(item)
                CardDivider()
            }
            HStack {
                BusyButton("Check everything", busy: health.running) { Task { await health.run() } }
                    .buttonStyle(.glideSecondary)
                Spacer()
                Button("Copy report") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(health.report(), forType: .string)
                    let alert = NSAlert()
                    alert.messageText = "Report copied"
                    alert.informativeText = "Paste it into a message to whoever is helping you. It lists what works on this Mac, not anything you said or asked."
                    alert.runModal()
                }
                .buttonStyle(.glideSecondary)
                .disabled(health.items.isEmpty || health.running)
            }
            .padding(DS.Space.m)
        }
        .task {
            // Before setup is done it would list problems the user has not had a chance to fix.
            guard !Prefs.healthChecked, Prefs.guideDone else { return }
            Prefs.healthChecked = true
            await health.run()
        }
    }

    private func row(_ item: HealthItem) -> some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            symbol(item.status).frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(item.title).font(DS.Font.body).foregroundStyle(DS.text)
                Group {
                    Text(item.detail)
                    if let fix = item.fix, item.status != .ok { Text(fix) }
                }
                .font(DS.Font.caption).foregroundStyle(DS.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let action = item.action, item.status != .ok {
                Button(item.actionTitle, action: action).buttonStyle(.glideSecondary).fixedSize()
            }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
    }

    /// The symbol stays in place while a check runs (hidden under the spinner), so the result swaps in and bounces once.
    private func symbol(_ status: HealthStatus) -> some View {
        let glyph: (name: String, tint: Color) = switch status {
        case .running: ("circle", .clear)
        case .ok: ("checkmark.circle.fill", Theme.on)
        case .warn: ("exclamationmark.triangle.fill", Theme.warn)
        case .fail: ("xmark.circle.fill", Theme.bad)
        case .skipped: ("minus.circle.fill", DS.secondary)
        }
        return ZStack {
            StateSymbol(name: glyph.name, key: status).foregroundStyle(glyph.tint)
            if status == .running { ProgressView().controlSize(.small) }
        }
    }
}
