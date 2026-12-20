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

    init(id: String = "", title: String = "", _ status: HealthStatus, _ detail: String,
         fix: String? = nil, actionTitle: String = "Open Settings", action: (() -> Void)? = nil) {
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
    /// Oldest Claude Code known to work with Glide.
    nonisolated static let minimumClaude = "2.0.0"

    private nonisolated static let timeout = 4.0

    nonisolated init() {}

    func run() async {
        guard !running else { return }
        running = true
        defer { running = false }
        items = []
        let checks: [(String, String, () async -> HealthItem)] = [
            ("system", "This Mac", { Self.system() }),
            ("claude", "Claude Code", { await Self.limited { await Self.claude() } }),
            ("microphone", "Microphone", { await Self.microphone() }),
            ("speech", "Speech recognition", { Self.speech() }),
            ("models", "Speech models", { Self.models() }),
            ("speaker", "Speaker", { Self.speaker() }),
            ("accessibility", "Accessibility and keys", { Self.accessibility() }),
            ("screen", "Screen Recording", { await Self.screen() }),
            ("shortcuts", "Shortcuts", { Self.shortcuts() }),
            ("keyboard", "Keyboard layout", { Self.keyboard() }),
        ]
        for (id, title, check) in checks {
            items.append(HealthItem(id: id, title: title, .running, "Checking…"))
            var result = await check()
            result.id = id
            result.title = title
            items[items.count - 1] = result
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

    private nonisolated static let privacy = "x-apple.systempreferences:com.apple.preference.security?"
    private nonisolated static let soundPane = "x-apple.systempreferences:com.apple.Sound-Settings.extension"
    private nonisolated static let keyboardPane = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"

    /// Stops waiting after `timeout` seconds; the work itself may keep going in the background.
    private static func limited(_ work: @escaping @Sendable () async -> HealthItem) async -> HealthItem {
        let slow = HealthItem(.warn, "This check took more than \(Int(timeout)) seconds and was stopped.",
                              fix: "Run the health check again. If it keeps happening, copy the report and send it to whoever is helping you.")
        return await withCheckedContinuation { c in
            let once = Once()
            Task.detached { let r = await work(); once.run { c.resume(returning: r) } }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                once.run { c.resume(returning: slow) }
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

    private nonisolated static func output(_ path: String, _ arguments: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.environment = Providers.environment(for: path)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil, let data = Providers.output(of: p, out, within: Self.timeout) else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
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
            return HealthItem(.warn, detail + " Glide is running through Rosetta, which makes speech models slow.",
                              fix: "Install the Apple chip version of Glide.")
        }
        return HealthItem(.ok, detail)
    }

    /// Codex (beta): found, a checked version, and signed in with ChatGPT. Uses none of the plan.
    nonisolated static func codex() -> HealthItem {
        guard let path = Providers.find("codex") else {
            return HealthItem(.fail, "Codex is not installed, so Glide cannot use your ChatGPT plan.",
                              fix: "Click Install Codex to open its page. Then sign in with ChatGPT, or pick another AI in Settings > AI.",
                              actionTitle: "Install Codex", action: CodexTerminal.openInstallPage)
        }
        let version = Codex.run(path, ["--version"])?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard Codex.checkedVersions.contains(where: version.hasPrefix) else {
            return HealthItem(.fail, "Codex \(version.isEmpty ? "did not answer" : "is \(version)"), which Glide is not checked with (0.172 and 0.179).",
                              fix: "Update Glide, or install a checked Codex.")
        }
        switch Codex.signIn(path: path) {
        case .chatgpt: return HealthItem(.ok, "Installed and signed in with ChatGPT, \(version). Beta.")
        case .apiKey:
            return HealthItem(.fail, "Codex is signed in with an API key, which is charged per use.",
                              fix: "Click Sign in. A Terminal window opens; choose ChatGPT there.",
                              actionTitle: "Sign in", action: CodexTerminal.signIn)
        case .signedOut:
            return HealthItem(.fail, "Codex is not signed in.",
                              fix: "Click Sign in. A Terminal window opens; choose ChatGPT there.",
                              actionTitle: "Sign in", action: CodexTerminal.signIn)
        case .unknown: return HealthItem(.warn, "Glide could not tell if Codex is signed in.", fix: "Run `codex login status` in Terminal.")
        }
    }

    private nonisolated static func claude() async -> HealthItem {
        // Its commands can take 20 seconds: on a dispatch thread, so they never hold one of the few async threads.
        if Prefs.provider == Provider.codex.rawValue { return await offMain { codex() } }
        if Prefs.provider == Provider.antigravity.rawValue {
            return HealthItem(.skipped, "Glide is set to use Antigravity in Settings > AI, so Claude Code is not needed.")
        }
        guard let path = Providers.find("claude") else {
            return HealthItem(.fail, "Claude Code is not installed, so Glide cannot think.",
                              fix: "Install Claude Code from claude.com/claude-code, then sign in.",
                              actionTitle: "Open download page", action: ClaudeTerminal.openDownloadPage)
        }
        async let status = ClaudeStatus.check()
        async let versionText = offMain { output(path, ["--version"]) ?? "" }
        let version = await versionText
        switch await status {
        case .signedOut:
            return HealthItem(.fail, "Claude Code is installed but not signed in.",
                              fix: "Click Sign in. A Terminal window opens; follow the steps there.",
                              actionTitle: "Sign in", action: { ClaudeTerminal.run([]) })
        case .ready:
            break
        case .outdated:
            return HealthItem(.fail, "Claude Code is too old for Glide.", fix: "Click Update now. A Terminal window opens and updates it.",
                              actionTitle: "Update now", action: { ClaudeTerminal.run(["update"]) })
        default:
            return HealthItem(.warn, "Claude Code is installed, but Glide could not tell if it is signed in.",
                              fix: "Open the Terminal app, type claude, and check that it starts.")
        }
        let shown = version.isEmpty ? "unknown version" : "version \(version.split(separator: " ").first ?? "")"
        if versionAtLeast(version, minimumClaude) == false {
            return HealthItem(.fail, "Claude Code is signed in but too old (\(shown)). Glide needs \(minimumClaude) or newer.",
                              fix: "Click Update now. A Terminal window opens and updates it.",
                              actionTitle: "Update now", action: { ClaudeTerminal.run(["update"]) })
        }
        return HealthItem(.ok, "Installed and signed in, \(shown).")
    }

    private static func microphone() async -> HealthItem {
        let pane = open(privacy + "Privacy_Microphone")
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            return HealthItem(.warn, "Glide has not asked to use the microphone yet.",
                              fix: "Press Allow next to Microphone below.", actionTitle: "Allow") {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
            }
        default:
            return HealthItem(.fail, "Glide is not allowed to use the microphone, so it cannot hear you.",
                              fix: "Turn on Glide in System Settings > Privacy & Security > Microphone.", action: pane)
        }
        let device = AVCaptureDevice.default(for: .audio)?.localizedName ?? "Unknown microphone"
        return await limited {
            let r = await offMain { captureOneSecond() }
            let about = "\(device), \(Int(r.rate / 1000)) kHz"
            if let error = r.error {
                return HealthItem(.fail, "\(about). The microphone could not start: \(error).",
                                  fix: "Pick another input in System Settings > Sound > Input, or unplug and replug the microphone.",
                                  action: open(soundPane))
            }
            if r.buffers == 0 {
                return HealthItem(.fail, "\(about). The microphone sent nothing in one second.",
                                  fix: "Pick another input in System Settings > Sound > Input, then restart Glide.", action: open(soundPane))
            }
            if r.peak == 0 {
                return HealthItem(.fail, "\(about). Your microphone sends no sound: it is muted, blocked or the input volume is at zero.",
                                  fix: "Raise the input volume in System Settings > Sound > Input, and check any mute switch on the microphone.",
                                  action: open(soundPane))
            }
            if r.peak < 0.001 {
                return HealthItem(.warn, "\(about). The microphone sends almost no sound.",
                                  fix: "Raise the input volume in System Settings > Sound > Input, or move closer to the microphone.",
                                  action: open(soundPane))
            }
            return HealthItem(.ok, "\(about). Heard sound in a 1-second test (\(r.buffers) buffers).")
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
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard let channel = buffer.floatChannelData?[0] else { return }
            var peak: Float = 0
            for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(channel[i])) }
            level.lock.withLock {
                level.buffers += 1
                level.peak = max(level.peak, peak)
            }
        }
        defer {
            engine.stop()
            input.removeTap(onBus: 0)
        }
        do { try engine.start() } catch { return (0, 0, format.sampleRate, error.localizedDescription) }
        Thread.sleep(forTimeInterval: 1)
        return level.lock.withLock { (level.buffers, level.peak, format.sampleRate, nil) }
    }

    private static func speech() -> HealthItem {
        let pane = open(privacy + "Privacy_SpeechRecognition")
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: break
        case .notDetermined:
            return HealthItem(.warn, "Glide has not asked to use Speech Recognition yet.",
                              fix: "Press Allow next to Speech Recognition below.", actionTitle: "Allow") {
                SFSpeechRecognizer.requestAuthorization { _ in }
            }
        default:
            return HealthItem(.fail, "Glide is not allowed to use Speech Recognition, so your voice cannot become text.",
                              fix: "Turn on Glide in System Settings > Privacy & Security > Speech Recognition.", action: pane)
        }
        let language = Prefs.language
        let name = Locale.current.localizedString(forIdentifier: language) ?? language
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)) else {
            return HealthItem(.fail, "macOS cannot recognise \(name).", fix: "Pick another language in Settings > Voice.")
        }
        let place = recognizer.supportsOnDeviceRecognition ? "runs on this Mac" : "is sent to Apple to be recognised"
        let detail = "\(name) \(place)."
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
                              fix: "Download the model again in Settings > Voice.")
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
        return HealthItem(.ok, "Allowed. Glide can click, type and notice keys.")
    }

    private static func screen() async -> HealthItem {
        let pane = open(privacy + "Privacy_ScreenCapture")
        guard CGPreflightScreenCaptureAccess() else {
            return HealthItem(.fail, "Glide is not allowed to record the screen, so it cannot see what you see.",
                              fix: "Turn on Glide in System Settings > Privacy & Security > Screen Recording, then restart Glide.",
                              action: pane)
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
                return HealthItem(.fail, "Screen Recording is on, but a test picture failed: \(error.localizedDescription)",
                                  fix: "In System Settings > Privacy & Security > Screen Recording, turn Glide off and on again, then restart Glide.",
                                  action: pane)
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
                              fix: "Pick a different key in Settings > General > Keys.")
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

/// The Health check section at the top of Settings > Permissions.
/// Setup for Codex the way `ClaudeTerminal` does it for Claude: a page to install from, and a Terminal window that signs in.
enum CodexTerminal {
    static func openInstallPage() {
        if let page = URL(string: "https://github.com/openai/codex") { NSWorkspace.shared.open(page) }
    }

    /// A .command file opens in Terminal without Apple Events permission. Written off the main thread.
    static func signIn() {
        DispatchQueue.global(qos: .userInitiated).async {
            let codex = Providers.find("codex") ?? "codex"
            let line = ["'" + codex.replacingOccurrences(of: "'", with: "'\\''") + "'", "login"].joined(separator: " ")
            let file = Journal.home.appendingPathComponent("sign-in-codex.command")
            do {
                try FileManager.default.createDirectory(at: Journal.home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try "#!/bin/sh\nclear\n\(line)\n".write(to: file, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            } catch {
                VoiceLog.add("Could not write \(file.lastPathComponent): \(error.localizedDescription)")
                return
            }
            DispatchQueue.main.async { NSWorkspace.shared.open(file) }
        }
    }
}

struct HealthCheckSection: View {
    @ObservedObject var health: HealthCheck

    var body: some View {
        Section {
            ForEach(health.items) { row($0) }
            HStack {
                Button(health.running ? "Checking…" : "Check everything") { Task { await health.run() } }
                    .disabled(health.running)
                Spacer()
                Button("Copy report") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(health.report(), forType: .string)
                    let alert = NSAlert()
                    alert.messageText = "Report copied"
                    alert.informativeText = "Paste it into a message to whoever is helping you. It lists what works on this Mac, not anything you said or asked."
                    alert.runModal()
                }
                .disabled(health.items.isEmpty || health.running)
            }
        } header: {
            Text("Health check")
        } footer: {
            Text(health.items.isEmpty || health.running
                 ? "Tests every part of Glide on this Mac and says how to fix what doesn't work."
                 : health.summary)
                .foregroundStyle(.secondary)
        }
        .task {
            // Before setup is done it would list problems the user has not had a chance to fix.
            guard !Prefs.healthChecked, Prefs.guideDone else { return }
            Prefs.healthChecked = true
            await health.run()
        }
    }

    private func row(_ item: HealthItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            symbol(item.status).frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                Text(item.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if let fix = item.fix, item.status != .ok {
                    Text(fix).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            if let action = item.action, item.status != .ok {
                Button(item.actionTitle, action: action)
            }
        }
    }

    /// The symbol stays in place while a check runs (hidden under the spinner), so the result swaps in and bounces once.
    private func symbol(_ status: HealthStatus) -> some View {
        let glyph: (name: String, tint: Color) = switch status {
        case .running: ("circle", .clear)
        case .ok: ("checkmark.circle.fill", Theme.on)
        case .warn: ("exclamationmark.triangle.fill", .orange)
        case .fail: ("xmark.circle.fill", .red)
        case .skipped: ("minus.circle.fill", .secondary)
        }
        return ZStack {
            StateSymbol(name: glyph.name, key: status).foregroundStyle(glyph.tint)
            if status == .running { ProgressView().controlSize(.small) }
        }
    }
}
