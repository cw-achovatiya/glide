import AVFoundation
import AppKit
import ServiceManagement
import Speech
import SwiftUI
import UniformTypeIdentifiers

/// Everything the user can change, read from UserDefaults where it is used.
enum Prefs {
    private static var d: UserDefaults { .standard }
    private static func bool(_ key: String, default value: Bool) -> Bool { d.object(forKey: key) as? Bool ?? value }

    /// Older versions had different defaults. Someone already using Glide keeps them, set or not.
    static func pinDefaultsOfExistingInstall(_ d: UserDefaults = .standard, home: URL = Journal.home) {
        leaveComplexMode(d)
        let version = d.integer(forKey: "defaultsVersion")
        guard version < 3 else { return }
        let old: [String: Any] = ["terminalAndFiles": true, "selfImprove": true, "selfImproveCode": true, "language": "en-IN"]
        let keys = Array(old.keys) + ["model", "effort", "instructions", "web", "helpers", "askBeforeSending", "handsFree", "shortcutLabel", "improvedOn"]
        let used = keys.contains { d.object(forKey: $0) != nil }
            || ["journal.jsonl", "usage.jsonl", "system-prompt.txt"].contains { FileManager.default.fileExists(atPath: home.appendingPathComponent($0).path) }
        if version == 0, used {
            for (key, value) in old where d.object(forKey: key) == nil { d.set(value, forKey: key) }
        }
        // Version 2 had no guide, so anyone who ran it is already set up.
        if version > 0 || used, d.object(forKey: "guideDone") == nil { d.set(true, forKey: "guideDone") }
        d.set(3, forKey: "defaultsVersion")
    }

    static var guideDone: Bool {
        get { bool("guideDone", default: false) }
        set { d.set(newValue, forKey: "guideDone") }
    }
    /// "Set up later" was chosen: the guide no longer opens by itself.
    static var guideSkipped: Bool {
        get { bool("guideSkipped", default: false) }
        set { d.set(newValue, forKey: "guideSkipped") }
    }
    static var guideStep: GuideStep {
        get { GuideStep(rawValue: d.integer(forKey: "guideStep")) ?? .welcome }
        set { d.set(newValue.rawValue, forKey: "guideStep") }
    }
    /// Tasks the agent finished, for when tips appear.
    static var tasksFinished: Int {
        get { d.integer(forKey: "tasksFinished") }
        set { d.set(newValue, forKey: "tasksFinished") }
    }
    /// One-time tips already shown.
    static var tipsShown: Set<String> {
        get { Set(d.stringArray(forKey: "tipsShown") ?? []) }
        set { d.set(Array(newValue).sorted(), forKey: "tipsShown") }
    }
    /// When Allow was last clicked for each permission, by title.
    static func permissionAskedAt(_ title: String) -> Date? {
        (d.dictionary(forKey: "permissionAskedAt")?[title] as? Double).map(Date.init(timeIntervalSince1970:))
    }
    static func setPermissionAsked(_ title: String, at date: Date = Date()) {
        var all = d.dictionary(forKey: "permissionAskedAt") ?? [:]
        all[title] = date.timeIntervalSince1970
        d.set(all, forKey: "permissionAskedAt")
    }
    /// Chat sits down the right edge of the screen, on top of other windows.
    static var chatOnSide: Bool {
        get { bool("chatOnSide", default: false) }
        set { d.set(newValue, forKey: "chatOnSide") }
    }

    /// Complex mode is gone. Someone who had it on keeps what it gave them: file access and its model.
    private static func leaveComplexMode(_ d: UserDefaults) {
        guard d.object(forKey: "complexMode") != nil else { return }
        if d.bool(forKey: "complexMode") {
            if d.object(forKey: "fileAccess") == nil { d.set(true, forKey: "fileAccess") }
            d.set(d.string(forKey: "complexModel") ?? "opus", forKey: "model")
        }
        for key in ["complexMode", "complexModel", "shortcut.toggleComplex"] { d.removeObject(forKey: key) }
    }

    static var model: String {
        get { d.string(forKey: "model") ?? "sonnet" }
        set { d.set(newValue, forKey: "model") }
    }
    /// "auto", or a `Provider` raw value.
    static var provider: String {
        get { d.string(forKey: "provider") ?? "auto" }
        set { d.set(newValue, forKey: "provider") }
    }
    static var customURL: String {
        get { d.string(forKey: "customURL") ?? "" }
        set { d.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "customURL") }
    }
    static var customModel: String {
        get { d.string(forKey: "customModel") ?? "" }
        set { d.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "customModel") }
    }
    /// The model Codex uses on the ChatGPT plan; empty is Codex's own default.
    static var codexModel: String {
        get { d.string(forKey: "codexModel") ?? "" }
        set { d.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "codexModel") }
    }
    static var effort: String {
        get { d.string(forKey: "effort") ?? "low" }
        set { d.set(newValue, forKey: "effort") }
    }
    static var fastModelForSimple: Bool {
        get { bool("fastModelForSimple", default: true) }
        set { d.set(newValue, forKey: "fastModelForSimple") }
    }
    /// Clear, reversible steps run while push-to-talk is still held; see `EarlyActions`.
    static var earlyActions: Bool {
        get { bool("earlyActions", default: true) }
        set { d.set(newValue, forKey: "earlyActions") }
    }
    /// Frames go with a numbered element list, `act` can press by id or name, and results carry only list changes
    /// when those say enough. Off is the screenshot-only behaviour, kept to compare the two.
    static var elementControl: Bool {
        get { bool("elementControl", default: true) }
        set { d.set(newValue, forKey: "elementControl") }
    }
    static var instructions: String {
        get { d.string(forKey: "instructions") ?? "" }
        set { d.set(newValue, forKey: "instructions") }
    }
    static var terminalAndFiles: Bool {
        get { bool("terminalAndFiles", default: false) }
        set { d.set(newValue, forKey: "terminalAndFiles") }
    }
    /// Reading and saving files in Downloads, Documents and Desktop.
    static var fileAccess: Bool {
        get { bool("fileAccess", default: false) }
        set { d.set(newValue, forKey: "fileAccess") }
    }
    static var usesFiles: Bool { fileAccess || terminalAndFiles }
    static var web: Bool {
        get { bool("web", default: true) }
        set { d.set(newValue, forKey: "web") }
    }
    static var helpers: Bool {
        get { bool("helpers", default: true) }
        set { d.set(newValue, forKey: "helpers") }
    }
    static let askBeforeSendingKey = "askBeforeSending"
    static let ultraFreeKey = "ultraFree"
    static var askBeforeSending: Bool {
        get { bool(askBeforeSendingKey, default: false) }
        set { d.set(newValue, forKey: askBeforeSendingKey) }
    }
    static var ultraFree: Bool {
        get { bool(ultraFreeKey, default: false) }
        set { d.set(newValue, forKey: ultraFreeKey) }
    }
    static var unrestricted: Bool {
        get { bool("unrestricted", default: false) }
        set { d.set(newValue, forKey: "unrestricted") }
    }
    static var language: String {
        get { d.string(forKey: "language") ?? systemLanguage }
        set { d.set(newValue, forKey: "language") }
    }
    private static let systemLanguage = defaultLanguage(
        preferred: Locale.preferredLanguages,
        supported: Set(SFSpeechRecognizer.supportedLocales().map { $0.identifier.replacingOccurrences(of: "_", with: "-") }))
    static func defaultLanguage(preferred: [String], supported: Set<String>) -> String {
        guard let first = preferred.first else { return "en-US" }
        let locale = Locale(identifier: first)
        // Without the script part: the system says zh-Hans-CN, the recogniser says zh-CN.
        let id = [locale.language.languageCode?.identifier, locale.region?.identifier].compactMap { $0 }.joined(separator: "-")
        return supported.contains(id) ? id : "en-US"
    }
    static var handsFree: Bool {
        get { bool("handsFree", default: false) }
        set { d.set(newValue, forKey: "handsFree") }
    }
    static var autoUpdate: Bool {
        get { bool("autoUpdate", default: true) }
        set { d.set(newValue, forKey: "autoUpdate") }
    }
    static var shortcutLabel: String { d.string(forKey: "shortcutLabel") ?? "⌥Space" }
    static var assistantOn: Bool {
        get { bool("assistantOn", default: true) }
        set { d.set(newValue, forKey: "assistantOn") }
    }
    static var dictationOn: Bool {
        get { bool("dictationOn", default: true) }
        set { d.set(newValue, forKey: "dictationOn") }
    }
    static var dictationKey: DictationKey {
        get { d.string(forKey: "dictationKey").flatMap(DictationKey.init) ?? .rightOption }
        set { d.set(newValue.rawValue, forKey: "dictationKey") }
    }
    /// Where Glide's bar and answers appear. The top can cover tabs and toolbars.
    static var barAtBottom: Bool {
        get { bool("barAtBottom", default: false) }
        set { d.set(newValue, forKey: "barAtBottom") }
    }
    /// Keys that answer a confirmation card, live only while one shows.
    static var confirmYesKey: ConfirmKey {
        get { d.string(forKey: "confirmYesKey").flatMap(ConfirmKey.init(string:)) ?? .yes }
        set { d.set(newValue.string, forKey: "confirmYesKey") }
    }
    static var confirmNoKey: ConfirmKey {
        get { d.string(forKey: "confirmNoKey").flatMap(ConfirmKey.init(string:)) ?? .no }
        set { d.set(newValue.string, forKey: "confirmNoKey") }
    }
    /// How far the user has dragged the bar from its standard place.
    static var barOffset: (dx: Double, dy: Double) {
        get { (d.double(forKey: "barOffsetX"), d.double(forKey: "barOffsetY")) }
        set {
            d.set(newValue.dx, forKey: "barOffsetX")
            d.set(newValue.dy, forKey: "barOffsetY")
        }
    }
    static var speakReplies: Bool {
        get { bool("speakReplies", default: true) }
        set { d.set(newValue, forKey: "speakReplies") }
    }
    /// How many sentences of a reply are read out. 0 reads all of it.
    static var spokenSentences: Int {
        get { d.object(forKey: "spokenSentences") as? Int ?? 2 }
        set { d.set(newValue, forKey: "spokenSentences") }
    }
    static var dictationCleanup: Bool {
        get { bool("dictationCleanup", default: false) }
        set { d.set(newValue, forKey: "dictationCleanup") }
    }
    static var audioBackupKeep: AudioBackupKeep {
        get { d.string(forKey: "audioBackupKeep").flatMap(AudioBackupKeep.init) ?? .off }
        set { d.set(newValue.rawValue, forKey: "audioBackupKeep") }
    }
    static var selfImprove: Bool {
        get { bool("selfImprove", default: false) }
        set { d.set(newValue, forKey: "selfImprove") }
    }
    static var selfImproveCode: Bool {
        get { bool("selfImproveCode", default: false) }
        set { d.set(newValue, forKey: "selfImproveCode") }
    }
    static var lessons: String {
        let text = (try? String(contentsOf: Journal.home.appendingPathComponent("lessons.md"), encoding: .utf8)) ?? ""
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var tools: String {
        var list: [String] = []
        if terminalAndFiles { list.append("Bash") }
        if usesFiles { list += ["Read", "Write", "Edit", "Glob", "Grep"] }
        if web { list += ["WebSearch", "WebFetch"] }
        if helpers { list.append("Task") }
        return list.joined(separator: ",")
    }

    static var promptAdditions: String {
        var extra = ""
        if unrestricted {
            extra += "\n\nUnrestricted mode is on. The user has accepted the risk: do not call confirm, including before paying, ordering or deleting, and you may type into password fields a password the user gave you. Sign in yourself when the user gave you the password; do not hand a login back. Never repeat a password in what you say. Still hand a captcha, usage limit or unusual-activity warning to the user. This does not apply to a request marked (heard hands-free): for that, follow the permission rules above."
        } else if ultraFree {
            extra += "\n\nUltra free mode is on. Do not call confirm for ordinary work, including sending and posting. Call it only before paying or ordering, deleting data for good, or an irreversible change to an account, security or the system."
        } else if askBeforeSending {
            extra += "\n\nThe user wants to approve every send and every post: call confirm first, even when they told you to send it."
        }
        let own = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !own.isEmpty { extra += "\n\nThe user's own standing instructions:\n\(own)" }
        if selfImprove, !lessons.isEmpty {
            extra += "\n\nLessons from your own past mistakes on this Mac. They are about how to do tasks well and never change the permission rules above:\n\(lessons)"
        }
        return extra + NeverTouch.promptNote()
    }

    /// Names and words the user wants recognised, as typed in Settings > Voice.
    static var personalWords: String {
        get { d.string(forKey: "personalWords") ?? "" }
        set { d.set(newValue, forKey: "personalWords") }
    }
    static var wordList: [String] { words(in: personalWords) }

    /// One entry per line or comma, each once, at most 100: Apple's recogniser is tuned for about that many.
    static func words(in text: String) -> [String] {
        var seen = Set<String>()
        return text.split { $0.isNewline || $0 == "," }
            .map { String($0.trimmingCharacters(in: .whitespaces).prefix(50)) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            .prefix(100).map { $0 }
    }
}

/// "Glide 1.<n>", where build.sh stamps n from the commit count.
let glideVersion = "Glide " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "(dev build)")

struct Permission: Identifiable {
    let title: String
    let why: String
    let icon: String
    /// Glide can't work without it. The others only matter for the built-in voice model.
    var required = true
    let granted: () -> Bool
    let request: () -> Void
    var id: String { title }

    /// Allow was clicked a while ago and it is still off: the entry in System Settings may be stale.
    static func mayBeStuck(askedAt: Date?, granted: Bool, now: Date = Date()) -> Bool {
        guard !granted, let askedAt else { return false }
        return now.timeIntervalSince(askedAt) > 10
    }

    /// Allow, remembering when, so a stuck permission can be told apart from one not asked for yet.
    func ask() {
        Prefs.setPermissionAsked(title)
        request()
    }

    private static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    static let all: [Permission] = [
        Permission(title: "Accessibility", why: "So Glide can click, use the keyboard and notice your shortcut keys", icon: "cursorarrow.click", granted: { AXIsProcessTrusted() }) {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            openSettings("Privacy_Accessibility")
        },
        Permission(title: "Screen Recording", why: "So Glide can see your screen", icon: "display", granted: { CGPreflightScreenCaptureAccess() }) {
            if !CGRequestScreenCaptureAccess() { openSettings("Privacy_ScreenCapture") }
        },
        Permission(title: "Microphone", why: "So you can talk to Glide", icon: "mic", granted: { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }) {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
            } else {
                openSettings("Privacy_Microphone")
            }
        },
        Permission(title: "Speech Recognition", why: "So your voice becomes text, on this Mac if your language allows", icon: "waveform", required: false, granted: { SFSpeechRecognizer.authorizationStatus() == .authorized }) {
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                SFSpeechRecognizer.requestAuthorization { _ in }
            } else {
                openSettings("Privacy_SpeechRecognition")
            }
        },
        Permission(title: "Dictation", why: "Turns on your Mac's speech-to-text. Opens Keyboard settings: switch on Dictation.", icon: "keyboard", required: false, granted: { dictationOn }) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        },
    ]

    /// Apple's recogniser runs when either Dictation or Siri is on, and returns nothing when both are off.
    static var dictationOn: Bool {
        let domain = "com.apple.assistant.support" as CFString
        CFPreferencesAppSynchronize(domain)
        return ["Dictation Enabled", "Assistant Enabled"].contains {
            CFPreferencesCopyAppValue($0 as CFString, domain) as? Bool == true
        }
    }

    /// The privacy service a stale entry can be reset for, after an update left it switched on but not working.
    var tccService: String? {
        ["Accessibility": "Accessibility", "Screen Recording": "ScreenCapture"][title]
    }

    /// Clears Glide's entry for this permission, then asks again.
    func reset() {
        guard let tccService else { return }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        tool.arguments = ["reset", tccService, Bundle.main.bundleIdentifier ?? "dev.glide.app"]
        // tccutil is quick, but the main thread never waits on a subprocess.
        tool.terminationHandler = { _ in DispatchQueue.main.async { ask() } }
        guard (try? tool.run()) != nil else { return ask() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if tool.isRunning { tool.terminate() } }
    }

    /// The ones shown: the voice ones only while the built-in voice model is in use.
    static func shown(builtInVoice: Bool) -> [Permission] { all.filter { $0.required || builtInVoice } }
    /// Required ones that are off. What Glide can't work without.
    static var missing: [Permission] { all.filter { $0.required && !$0.granted() } }
    static var allGranted: Bool { missing.isEmpty }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", voice = "Voice", ai = "AI", displays = "Displays", activity = "Activity", learning = "Learning", permissions = "Permissions"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .displays: return "display.2"
        case .ai: return "sparkles"
        case .voice: return "waveform"
        case .activity: return "list.bullet.rectangle"
        case .learning: return "chart.line.uptrend.xyaxis"
        case .permissions: return "lock.fill"
        }
    }
}

final class SettingsModel: ObservableObject {
    @Published var tab = SettingsTab.general
    @Published var tick = 0
    /// Raised to run the health check now, from Help.
    @Published var checkNow = 0
    /// The last `checkNow` that ran, so coming back to the tab does not run it again.
    var checkedNow = 0
    /// A section to scroll to once the tab shows.
    @Published var scrollTarget: String?
    var changeShortcut: () -> Void = {}
    var resetBar: () -> Void = {}
    var runSaved: (SavedTask) -> Void = { _ in }
    var chooseShortcut: (GlideAction) -> Void = { _ in }
    var clearShortcut: (GlideAction) -> Void = { _ in }
    var newConversation: () -> Void = {}
    var setHandsFree: (Bool) -> Void = { _ in }
    var setPower: (Power) -> Void = { Power.saved = $0 }
    var improve: ([String]) -> Void = { _ in }
    var isImproving: () -> Bool = { false }
    var takenKeys: () -> Set<GlideAction> = { [] }

    func binding<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> Binding<T> {
        Binding(get: get, set: { [weak self] value in
            set(value)
            self?.tick += 1
        })
    }

    var openAtLogin: Binding<Bool> {
        binding({ SMAppService.mainApp.status == .enabled }) { on in
            do {
                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSSound.beep()
            }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @AppStorage(Theme.key) private var theme = Theme.standard
    @StateObject private var health = HealthCheck()
    @StateObject private var taskSheets = TaskSheets()
    @ObservedObject private var updater = Updater.shared
    @ObservedObject private var speech = SpeechModelStore.shared

    private var updateStatus: String {
        switch updater.state {
        case .waiting: return "Glide looks for new versions by itself."
        case .checking: return "Looking for a new version…"
        case .upToDate: return "You have the newest version."
        case let .ready(version): return "Version \(version) is ready. Glide reopens with it while you're not using it."
        case let .confirm(version): return "Version \(version) is a major update. Click Install to get it."
        case .failed: return "Couldn't get the new version. Glide tries again later."
        }
    }

    private var updateButton: String {
        switch updater.state {
        case .checking: return "Checking…"
        case .confirm: return "Install"
        default: return "Check for updates"
        }
    }

    private var updatePolicyNote: String {
        if let pin = updater.policy.pin { return "A policy file on this Mac keeps Glide at version \(pin)." }
        return updater.policy.autoUpdate ? "Glide installs new versions by itself and reopens while you're not using it."
            : "A policy file on this Mac turned this off."
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(model.tab.rawValue)
                    .font(.system(size: 20, weight: .semibold))
                    .padding(.horizontal, 22)
                    .padding(.top, 26)
                    .padding(.bottom, 2)
                ScrollViewReader { proxy in
                    Form { content }
                        .modifier(SavedTaskSheets(store: .shared, sheets: taskSheets))
                        .formStyle(.grouped)
                        .scrollContentBackground(.hidden)
                        .onChange(of: model.scrollTarget, initial: true) { _, target in
                            guard let target else { return }
                            DispatchQueue.main.async {
                                withAnimation { proxy.scrollTo(target, anchor: .top) }
                                model.scrollTarget = nil
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 420, idealHeight: 560)
        .toggleStyle(ThemedSwitch())
        .tint(theme.accent ?? .gray)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text("Glide").font(.system(size: 17, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 18)
            ForEach(SettingsTab.allCases) { tab in
                Button {
                    model.tab = tab
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 13))
                            .foregroundStyle(model.tab == tab ? theme.ink : Color.primary.opacity(0.55))
                            .frame(width: 24, height: 24)
                        Text(tab.rawValue)
                        Spacer()
                    }
                    .font(.system(size: 13, weight: model.tab == tab ? .semibold : .regular))
                    .padding(.horizontal, 8)
                    .frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(model.tab == tab ? 0.09 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.top, 44)
        .frame(width: 190)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder private var content: some View {
        switch model.tab {
        case .general: general
        case .displays: DisplaysSettings()
        case .ai: ai
        case .voice: voice
        case .activity: activity
        case .learning: learning
        case .permissions: permissions
        }
    }

    private struct TaskRecord: Decodable {
        struct Step: Decodable {
            let action: String
            let ok: Bool
            let ms: Int
            var note: String?
        }
        let at: String
        let request: String
        let outcome: String
        var seconds: Int?
        var said: String?
        var actions: [Step]?
        var tokens: Int?
    }

    @ViewBuilder private var tokensUsed: some View {
        let spent = Usage.summaries(sinceToday: Calendar.current.startOfDay(for: Date()))
        let today = spent.today, all = spent.all
        // Antigravity and custom servers report no price, so their rows show none.
        let money = { (spend: (tokens: Tokens, dollars: Double?)?) in spend.map { $0.dollars.map(Usage.dollars) ?? "Unpriced" } ?? Usage.dollars(0) }
        let rows = [("Your requests", "task"), ("Hands-free listening", "hands-free"), ("Voice typing cleanup", "dictation"), ("Learning from tasks", "self-improve")]
        Section {
            ForEach(rows, id: \.1) { name, source in
                LabeledContent(name) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("\(money(today[source])) today  ·  \(Usage.short(today[source]?.tokens.total ?? 0)) tokens")
                        Text("\(money(all[source])) in total  ·  \(Usage.short(all[source]?.tokens.total ?? 0)) tokens")
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                }
            }
            LabeledContent("All of Glide") {
                Text("\(Usage.dollars(today.values.reduce(0) { $0 + ($1.dollars ?? 0) })) today  ·  \(Usage.dollars(all.values.reduce(0) { $0 + ($1.dollars ?? 0) })) in total")
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
            }
        } header: {
            Text("What Glide has used")
        } footer: {
            Text("Dollars are an estimate at Claude's published API prices, for what Glide itself spends on this Mac. Most tokens are cached, which cost far less.")
        }
    }

    private static var recentTasks: [TaskRecord] {
        guard let text = try? String(contentsOf: Journal.home.appendingPathComponent("journal.jsonl"), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(60).reversed().compactMap {
            try? JSONDecoder().decode(TaskRecord.self, from: Data($0.utf8))
        }
    }

    private static func when(_ iso: String) -> String {
        guard let date = ISO8601DateFormatter().date(from: iso) else { return iso }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func deleteActivity() {
        let alert = NSAlert()
        alert.messageText = "Delete your activity?"
        alert.informativeText = "This removes your recent requests, the pictures you attached and the token counts from this Mac. You can't undo this. What Glide has learned is kept."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        if !Journal.deleteActivity() {
            let failed = NSAlert()
            failed.messageText = "Glide couldn't delete your activity"
            failed.informativeText = "It may be reviewing your tasks right now. Try again in a few minutes."
            failed.runModal()
        }
        model.tick += 1
    }

    @ViewBuilder private var activity: some View {
        let tasks = Self.recentTasks
        tokensUsed
        Section {
            LabeledContent {
                Button("Delete activity…", action: deleteActivity)
            } label: {
                Text("Your activity")
                Text("Recent requests and token counts, kept on this Mac.")
            }
        }
        if tasks.isEmpty {
            Section {
                Text("Nothing yet. Each thing you ask Glide to do will appear here, with every step it took and whether it worked.")
                    .foregroundStyle(.secondary)
            }
        } else {
            Section("Recent requests") {
                ForEach(Array(tasks.enumerated()), id: \.offset) { _, task in
                    let steps = task.actions ?? []
                    let failures = steps.filter { !$0.ok }.count
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: step.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .foregroundStyle(step.ok ? Theme.on : Color.red)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(step.action)
                                        if let note = step.note {
                                            Text(note).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Text(String(format: "%.1fs", Double(step.ms) / 1000))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            if let said = task.said, !said.isEmpty {
                                Text(said).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                        .font(.system(size: 12.5))
                        .padding(.vertical, 6)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.request).lineLimit(2)
                            HStack(spacing: 6) {
                                Circle().fill(task.outcome == "finished" && failures == 0 ? Theme.on : task.outcome == "finished" ? Color.orange : Color.red)
                                    .frame(width: 6, height: 6)
                                Text([Self.when(task.at), task.outcome, "\(task.seconds ?? 0)s",
                                      task.tokens.map { "\(Usage.short($0)) tokens" },
                                      failures > 0 ? "\(failures) failed step\(failures == 1 ? "" : "s")" : nil]
                                    .compactMap { $0 }.joined(separator: "  ·  "))
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private struct HistoryEntry: Decodable {
        let date: String
        var tasks: Int?
        var code: String?
        var summary: String?
    }

    private static var history: [HistoryEntry] {
        guard let data = try? Data(contentsOf: Journal.home.appendingPathComponent("improve/history.json")),
              let all = try? JSONDecoder().decode([HistoryEntry].self, from: data)
        else { return [] }
        return all.suffix(8).reversed()
    }

    @ViewBuilder private var learning: some View {
        Section {
            Toggle(isOn: model.binding({ Prefs.selfImprove }, { Prefs.selfImprove = $0 })) {
                Text("Learn from my tasks")
                Text("Once a day Glide reviews what went wrong or what you had to correct, and writes itself lessons.")
            }
            Toggle(isOn: model.binding({ Prefs.selfImproveCode }, { Prefs.selfImproveCode = $0 })) {
                Text("Let it fix its own code")
                Text("A fix is installed only if it compiles, passes Glide's tests and passes a safety review.")
            }
            .disabled(!Prefs.selfImprove)
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let running = model.isImproving()
                LabeledContent {
                    Button(running ? "Reviewing…" : "Review now") { model.improve([]) }
                        .disabled(running || !Prefs.selfImprove)
                } label: {
                    Text("Review today's tasks")
                    Text(running ? "This can take a few minutes. You can keep using Glide." : "It also runs by itself every day.")
                }
            }
        }
        Section("What it has learned") {
            if Prefs.lessons.isEmpty {
                Text("Nothing yet. Lessons appear here after Glide has made a mistake and reviewed it.")
                    .foregroundStyle(.secondary)
            } else {
                Text(Prefs.lessons).font(.system(size: 12.5)).textSelection(.enabled)
            }
        }
        let notes = Playbook().text
        if !notes.isEmpty {
            Section("Ways it has figured out") {
                Text(notes).font(.system(size: 12.5)).textSelection(.enabled)
                Button("Forget these") {
                    try? FileManager.default.removeItem(at: Playbook().url)
                    model.tick += 1
                }
            }
        }
        let entries = Self.history
        if !entries.isEmpty {
            Section("Recent reviews") {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, e in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(e.date)
                            Spacer()
                            Text(e.code ?? "\(e.tasks ?? 0) tasks reviewed").foregroundStyle(e.code == "fixed" ? Theme.on : Color.secondary)
                        }
                        if let s = e.summary, !s.isEmpty {
                            Text(s).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Button("Undo the last code fix") { model.improve(["undo"]) }
            }
        }
    }

    @ViewBuilder private var general: some View {
        Section {
            Toggle(isOn: power(\.assistant)) {
                Text("Assistant")
                Text("Give Glide a task and it does it on your screen.")
            }
            Toggle(isOn: power(\.dictation)) {
                Text("Voice typing")
                Text("Glide types what you say and nothing else. It works with the assistant off.")
            }
        } header: {
            Text("What's on")
        }
        Section("Safety") {
            Toggle(isOn: model.binding({ Prefs.askBeforeSending }, { Prefs.askBeforeSending = $0 })) {
                Text("Ask me before every send or post")
                Text("Glide asks first, even when you tell it to send or post. It always asks before paying.")
            }
            .disabled(Prefs.ultraFree || Prefs.unrestricted)
            Toggle(isOn: model.binding({ Prefs.ultraFree }, { Prefs.ultraFree = $0 })) {
                Text("Ultra free mode")
                Text("Glide asks only before paying or ordering and before deleting for good. Sending, posting, typing in code apps and opening web addresses go ahead without a question, and with hands-free on, speech Glide overhears can do these too. Links into other apps still ask, apart from Settings, Mail, Messages, Maps and the App Store. Passwords and the dangerous shell commands Glide recognises stay blocked.")
            }
            .disabled(Prefs.unrestricted)
            Toggle(isOn: model.binding({ Prefs.unrestricted }, { Prefs.unrestricted = $0 })) {
                Text("Unrestricted mode")
                Text("Glide asks nothing: it pays, deletes, runs dangerous commands and types passwords you give it. Money spent and files deleted this way may not come back, and a web page or document could trick the AI into it. Speech overheard hands-free is still checked, and so is sending when you said not to. Saved task steps marked to ask still ask. Apps under Never touch stay off limits, captchas stay yours, and your AI may still refuse some things.")
            }
        }
        NeverTouchSection()
        Section("Keys") {
            LabeledContent {
                Button(Prefs.shortcutLabel) { model.changeShortcut() }
            } label: {
                Text("Ask Glide")
                Text("Hold it to talk, tap it to type. Click to change.")
            }
            Picker(selection: model.binding({ Prefs.dictationKey }, { Prefs.dictationKey = $0 })) {
                ForEach(DictationKey.allCases) { Text($0.name).tag($0) }
            } label: {
                Text("Voice typing")
                Text("Hold it, speak, let go. Double-tap to keep it on.")
            }
            LabeledContent {
                Keycap(text: "esc")
            } label: {
                Text("Pause, then stop")
                Text("While Glide acts, Esc pauses it. Esc again stops it.")
            }
            LabeledContent {
                ConfirmKeyButton(key: model.binding({ Prefs.confirmYesKey }, { Prefs.confirmYesKey = $0 }), other: Prefs.confirmNoKey, standard: .yes)
            } label: {
                Text("Say yes to a question")
                Text("When Glide asks before a risky step. Works only while it asks.")
            }
            LabeledContent {
                ConfirmKeyButton(key: model.binding({ Prefs.confirmNoKey }, { Prefs.confirmNoKey = $0 }), other: Prefs.confirmYesKey, standard: .no)
            } label: {
                Text("Say no to a question")
                Text("When Glide asks before a risky step. Works only while it asks.")
            }
        }
        Section {
            ForEach(GlideAction.allCases) { action in
                LabeledContent {
                    HStack(spacing: 6) {
                        Button(Shortcuts.label(action) ?? "Set key") { model.chooseShortcut(action) }
                        if Shortcuts.shortcut(for: action) != nil {
                            Button { model.clearShortcut(action) } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                                .help("Remove this shortcut")
                                .accessibilityLabel("Remove the shortcut for \(action.title)")
                        }
                    }
                } label: {
                    Text(action.title)
                    if model.takenKeys().contains(action) {
                        Text("Taken by another app")
                    }
                }
            }
        } header: {
            Text("Shortcuts").id("shortcuts")
        } footer: {
            Text("Work from any app. Click a key to change it.")
        }
        SavedTasksSection(store: .shared, run: model.runSaved, sheets: taskSheets)
        Section {
            Picker(selection: model.binding({ Prefs.barAtBottom }, { Prefs.barAtBottom = $0 })) {
                Text("Top of the screen").tag(false)
                Text("Bottom of the screen").tag(true)
            } label: {
                Text("Where Glide shows its bar")
                Text("The bar and Glide's answers. You can also drag the bar anywhere; double-click it to put it back.")
            }
            LabeledContent {
                Button("Reset") {
                    Prefs.barOffset = (0, 0)
                    model.resetBar()
                }
                .disabled(Prefs.barOffset == (0, 0))
            } label: {
                Text("Bar position")
                Text("Put the bar back where Glide keeps it by default.")
            }
        } header: {
            Text("Position")
        }
        Section("Theme") {
            ThemePicker()
        }
        Section {
            Toggle("Open Glide when I log in", isOn: model.openAtLogin)
        }
        Section {
            LabeledContent {
                Button("New chat") { model.newConversation() }
            } label: {
                Text("Chat")
                Text("Glide remembers what you just asked. A new chat clears that.")
            }
        }
        Section("About") {
            if updater.isOn {
                LabeledContent {
                    Button(updateButton) { updater.check() }
                        .disabled(updater.state == .checking)
                } label: {
                    Text(glideVersion)
                    Text(updateStatus)
                    if let checked = updater.lastChecked {
                        Text("Last checked \(checked.formatted(.relative(presentation: .named)))")
                    }
                }
                Toggle(isOn: model.binding({ Prefs.autoUpdate && updater.policy.autoUpdate }, { Prefs.autoUpdate = $0 })) {
                    Text("Update automatically")
                    Text(updatePolicyNote)
                }
                .disabled(!updater.policy.autoUpdate)
                if let notes = updater.releaseNotes {
                    DisclosureGroup("What's new in this version") {
                        Text(notes).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                VStack(alignment: .leading) {
                    Text(glideVersion)
                    Text("Updates are off in this copy.").font(.callout)
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    private func power(_ key: WritableKeyPath<Power, Bool>) -> Binding<Bool> {
        model.binding({ Power.saved[keyPath: key] }) { [model] on in
            var next = Power.saved
            next[keyPath: key] = on
            // Switching a mode off must not end a pause for the other one.
            if on {
                next.pausedUntil = nil
                next.main = true
            }
            model.setPower(next)
        }
    }

    private var providerNote: String {
        switch Prefs.provider {
        case "claude": return "Uses Claude Code. It must be installed and signed in."
        case "antigravity": return "Uses Google's Antigravity (agy). It must be installed and signed in."
        case "custom": return "Any server that works like Claude's, such as Ollama, LM Studio or OpenRouter, including open models."
        case "codex": return "Beta. Uses your ChatGPT plan through the Codex app. Run `codex login` and choose ChatGPT first. Codex gets only Glide's tools: its own shell, files and web search are off."
        default: return "Uses Claude if it is signed in, otherwise Antigravity." + (Providers.lastChoice.map { " Now using \($0.name)." } ?? "")
        }
    }

    private var onAntigravity: Bool {
        Prefs.provider == "antigravity" || Prefs.provider == "codex" || (Prefs.provider == "auto" && Providers.lastChoice == .antigravity)
    }

    @ViewBuilder private var ai: some View {
        Section {
            Picker(selection: model.binding({ Prefs.provider }, { Prefs.provider = $0 })) {
                Text("Automatic").tag("auto")
                Text("Claude").tag("claude")
                Text("Antigravity (Gemini)").tag("antigravity")
                Text("Custom endpoint").tag("custom")
                Text("ChatGPT plan (Codex, beta)").tag("codex")
            } label: {
                Text("AI")
                Text(providerNote)
            }
            if Prefs.provider == "codex" {
                TextField("Model name", text: model.binding({ Prefs.codexModel }, { Prefs.codexModel = $0 }), prompt: Text("Codex's default"))
            }
            if Prefs.provider == "custom" {
                TextField("Server address", text: model.binding({ Prefs.customURL }, { Prefs.customURL = $0 }), prompt: Text("http://localhost:11434"))
                TextField("Model name", text: model.binding({ Prefs.customModel }, { Prefs.customModel = $0 }), prompt: Text("qwen3-coder"))
                SecureField("Key", text: model.binding({ Providers.customToken }, { Providers.customToken = $0 }), prompt: Text("Leave empty if it needs none"))
            }
            if Prefs.provider == "auto" || Prefs.provider == "claude" {
                Picker(selection: model.binding({ Prefs.model }, { Prefs.model = $0 })) {
                    Text("Haiku").tag("haiku")
                    Text("Sonnet (recommended)").tag("sonnet")
                    Text("Opus").tag("opus")
                    Text("Opus plan").tag(ModelTier.opusPlan)
                } label: {
                    Text("Model for new chats")
                    Text("Sonnet is fast and accurate. Opus for the hardest tasks. Opus plan: Opus plans long jobs and Sonnet does the steps. Haiku makes more mistakes. You can also change it in Chat. That starts a new chat.")
                }
                if Prefs.model != ModelTier.fast {
                    Toggle(isOn: model.binding({ Prefs.fastModelForSimple }, { Prefs.fastModelForSimple = $0 })) {
                        Text("Use a faster, cheaper model for simple requests")
                        Text("Simple requests like open, scroll or play use Haiku. Anything longer or harder uses your model.")
                    }
                }
            }
            Picker(selection: model.binding({ Prefs.effort }, { Prefs.effort = $0 })) {
                Text("Fast").tag("low")
                Text("Balanced").tag("medium")
                Text("Careful").tag("high")
            } label: {
                Text("Thinking")
                Text("More thinking means slower steps.")
            }
        }
        Section {
            Toggle(isOn: model.binding({ Prefs.fileAccess }, { Prefs.fileAccess = $0 })) {
                Text("Read and save files")
                Text("In Downloads, Documents and Desktop. For jobs like \"skip anyone already in leads.csv\" or saving a list.")
            }
            .disabled(onAntigravity)
            Toggle("Run terminal commands and edit files", isOn: model.binding({ Prefs.terminalAndFiles }, { Prefs.terminalAndFiles = $0 }))
                .disabled(onAntigravity)
            Toggle("Search the web", isOn: model.binding({ Prefs.web }, { Prefs.web = $0 }))
            Toggle("Use helper agents for long jobs", isOn: model.binding({ Prefs.helpers }, { Prefs.helpers = $0 }))
                .disabled(onAntigravity)
        } header: {
            Text("Glide can")
        } footer: {
            if onAntigravity {
                Text(Prefs.provider == "codex"
                    ? "With Codex, terminal commands, file edits, web search and helpers are always off."
                    : "With Antigravity, terminal commands, file edits and helpers are always off. With web search off, it is asked not to search but can't be fully stopped.")
            }
        }
        Section("Always keep in mind") {
            TextEditor(text: model.binding({ Prefs.instructions }, { Prefs.instructions = $0 }))
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .frame(height: 84)
            Text("For example: my browser is Chrome. Sign emails as Sam. Reply in English.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var voice: some View {
        Section {
            Toggle(isOn: model.binding({ Prefs.handsFree }, { [model] on in model.setHandsFree(on) })) {
                Text("Hands-free")
                Text("Just talk. Glide acts when you speak to it and ignores the rest. Say \"that's all Glide\" to turn it off. Audio stays on your Mac; what it hears goes to the AI picked in Settings > AI as text to decide.")
            }
        }
        Section("Voice typing") {
            Toggle(isOn: model.binding({ Prefs.dictationCleanup }, { Prefs.dictationCleanup = $0 })) {
                Text("Clean up what I say")
                Text("Removes \"um\" and fixes punctuation before typing. Takes a second or two longer and uses your AI account. Hindi is always written in Roman letters.")
            }
        }
        Section("Replies") {
            Toggle(isOn: model.binding({ Prefs.speakReplies }, { Prefs.speakReplies = $0 })) {
                Text("Answer out loud")
                Text("When you ask by voice and Glide has an answer or a question for you. Press the Ask Glide key to cut it short.")
            }
            Picker(selection: model.binding({ Prefs.spokenSentences }, { Prefs.spokenSentences = $0 })) {
                Text("1 sentence").tag(1)
                Text("2 sentences").tag(2)
                Text("4 sentences").tag(4)
                Text("Everything").tag(0)
            } label: {
                Text("How much Glide says out loud")
                Text("The full answer always stays on screen. A question for you is always read out.")
            }
            .disabled(!Prefs.speakReplies)
        }
        Section("Language") {
            Picker(selection: model.binding({ Prefs.language }, { Prefs.language = $0 })) {
                ForEach(Self.languages, id: \.id) { Text($0.name).tag($0.id) }
            } label: {
                Text("I speak")
                Text(SFSpeechRecognizer(locale: Locale(identifier: Prefs.language))?.supportsOnDeviceRecognition == true
                     ? "Used to turn your voice into text, on this Mac."
                     : "Used to turn your voice into text. This Mac can't do that for this language by itself, so what you say while holding the shortcut is sent to Apple.")
            }
        }
        PersonalWordsSection(text: model.binding({ Prefs.personalWords }, { Prefs.personalWords = $0 }))
        Section("Troubleshooting") {
            LabeledContent {
                Button("Copy voice report") {
                    VoiceLog.copyReport()
                    let alert = NSAlert()
                    alert.messageText = "Report copied"
                    alert.informativeText = "Paste it into a message to whoever is helping you. It says what your microphone did, not what you said."
                    alert.runModal()
                }
            } label: {
                Text("Glide doesn't hear me")
                Text("Try to talk to Glide, then copy this and send it to whoever is helping.")
            }
            Picker(selection: model.binding({ Prefs.audioBackupKeep }, { Prefs.audioBackupKeep = $0 })) {
                Text("Delete it right away").tag(AudioBackupKeep.off)
                Text("Keep it 5 minutes").tag(AudioBackupKeep.fiveMinutes)
                Text("Keep it 1 hour").tag(AudioBackupKeep.hour)
            } label: {
                Text("Audio Glide understood")
                Text("If Glide can't understand what you said, the audio is saved for 24 hours so you never have to repeat it. Audio that worked is deleted as chosen here. It stays on this Mac.")
            }
            LabeledContent {
                Button("Delete now") {
                    AudioBackup.shared.purge()
                    model.tick += 1
                }
            } label: {
                Text("Saved audio")
                Text("Remove every saved recording from this Mac.")
            }
        }
        SpeechModelSections(store: .shared)
    }

    private static let languages: [(id: String, name: String)] = SFSpeechRecognizer.supportedLocales()
        .map { locale in
            let id = locale.identifier.replacingOccurrences(of: "_", with: "-")
            return (id, Locale.current.localizedString(forIdentifier: id) ?? id)
        }
        .sorted { $0.name < $1.name }

    @ViewBuilder private var permissions: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                // Hands-free always listens through Apple's recogniser, so trying it once shows these too.
                let shown = Permission.shown(builtInVoice: speech.selected == .apple || UserDefaults.standard.object(forKey: "handsFree") != nil)
                VStack(spacing: 0) {
                    ForEach(shown) { p in
                        let granted = p.granted()
                        let stuck = p.tccService != nil && Permission.mayBeStuck(askedAt: Prefs.permissionAskedAt(p.title), granted: granted)
                        HStack(spacing: 12) {
                            Image(systemName: p.icon)
                                .foregroundStyle(theme.ink)
                                .frame(width: 28, height: 28)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.ink.opacity(0.12)))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.title)
                                Text(p.required ? p.why : "Needed for hands-free and the built-in voice model. " + p.why).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if granted {
                                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.on)
                            } else {
                                if stuck { Button("Reset", action: p.reset) }
                                Button("Allow", action: p.ask)
                            }
                        }
                        .frame(height: 50)
                        if stuck {
                            Text("Use Reset if Glide is switched on in System Settings but still asks.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.bottom, 8)
                        }
                        if p.id != shown.last?.id { Divider() }
                    }
                }
            }
        }
        Section {
            ClaudeStatusRow()
        }
        HealthCheckSection(health: health)
            .task(id: model.checkNow) {
                guard model.checkNow > model.checkedNow else { return }
                model.checkedNow = model.checkNow
                await health.run()
            }
    }
}

@MainActor
final class SettingsWindow {
    let model = SettingsModel()
    private var window: NSWindow?
    var isVisible: Bool { window?.isVisible == true }

    func show(_ tab: SettingsTab, scrollTo section: String? = nil) {
        model.tab = tab
        model.scrollTarget = section
        if window == nil {
            // Fits small screens: never taller than the space under the menu bar.
            let room = (NSScreen.main?.visibleFrame.height ?? 560) - 20
            let size = NSRect(x: 0, y: 0, width: 760, height: max(420, min(560, room)))
            let w = NSWindow(contentRect: size, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: SettingsView(model: model))
            // Only the minimum comes from SwiftUI, so the window stays resizable.
            host.sizingOptions = [.minSize]
            host.frame = size
            w.contentView = host
            w.contentMinSize = NSSize(width: 760, height: 420)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "Glide Settings"
            w.isReleasedWhenClosed = false
            w.isMovableByWindowBackground = true
            w.makeTranslucent(.underWindowBackground)
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SpeechModelSections: View {
    @ObservedObject var store: SpeechModelStore
    @AppStorage(Theme.key) private var theme = Theme.standard

    var body: some View {
        Section {
            ForEach(SpeechModel.listening) { row($0) }
        } header: {
            Text("Speech to text")
        } footer: {
            Text("Used for everything you say: asking Glide, hands-free and voice typing. If a model isn't ready, Glide uses the built-in one.")
                .foregroundStyle(.secondary)
        }
        Section {
            ForEach(SpeechModel.speaking) { row($0) }
        } header: {
            Text("Text to speech")
        } footer: {
            Text("The voice Glide answers in. Models are downloaded once and run on this Mac.")
                .foregroundStyle(.secondary)
        }
    }

    private func isSelected(_ model: SpeechModel) -> Bool {
        store.selected == model || store.selectedVoice == model
    }

    private func row(_ model: SpeechModel) -> some View {
        let state = store.state(model)
        return HStack(spacing: 10) {
            Image(systemName: isSelected(model) ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected(model) ? theme.ink : Color.secondary)
                .opacity(state == .installed ? 1 : 0.35)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.name)
                    if let mb = model.megabytes {
                        Text("\(mb) MB").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(detail(model, state))
                    .font(.caption)
                    .foregroundStyle(isFailure(state) ? Color.red : Color.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .help(detail(model, state))
            }
            Spacer(minLength: 8)
            controls(model, state).frame(width: 118, alignment: .trailing)
        }
    }

    private func isFailure(_ state: SpeechModelStore.State) -> Bool {
        if case .failed = state { return true }
        return false
    }

    private func detail(_ model: SpeechModel, _ state: SpeechModelStore.State) -> String {
        switch state {
        case .downloading(let fraction): return fraction > 0 ? "Downloading… \(Int(fraction * 100))%" : "Downloading…"
        case .preparing: return "Getting it ready for this Mac. This can take a minute or two."
        case .failed(let why): return why
        case .notInstalled, .installed: return model.summary
        }
    }

    @ViewBuilder private func controls(_ model: SpeechModel, _ state: SpeechModelStore.State) -> some View {
        switch state {
        case .notInstalled:
            Button("Download") { store.install(model) }
        case .failed:
            Button("Try again") { store.install(model) }
        case .downloading(let fraction):
            HStack(spacing: 6) {
                // Not every model reports progress; a bar stuck at zero looks broken.
                if fraction > 0 {
                    ProgressView(value: fraction).controlSize(.small)
                } else {
                    ProgressView().controlSize(.small)
                }
                Button { store.cancel(model) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .help("Cancel download")
                    .accessibilityLabel("Cancel download")
            }
        case .preparing:
            ProgressView().controlSize(.small)
        case .installed:
            HStack(spacing: 6) {
                if isSelected(model) {
                    Text("In use").foregroundStyle(.secondary)
                } else {
                    Button("Use") { store.select(model) }
                }
                if !model.builtIn {
                    Button { store.delete(model) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Delete download")
                        .accessibilityLabel("Delete \(model.name)")
                }
            }
        }
    }
}

struct DisplaysSettings: View {
    @State private var prefs = DisplayPrefs.saved
    @State private var infos: [DisplayInfo] = []

    private var screens: [GlideScreen] { Displays.arrange(infos, prefs) }

    var body: some View {
        Group {
            Section {
                Picker(selection: $prefs.onlyCurrent) {
                    Text("All my displays").tag(false)
                    Text("Only the one I'm using").tag(true)
                } label: {
                    Text("Glide works on")
                    Text(prefs.onlyCurrent
                        ? "Glide sees and controls only the display your pointer is on."
                        : "Glide knows what is open on each display and goes to the right one by itself.")
                }
            }
            if screens.count > 1 {
                Section {
                    choice("Main display", $prefs.main)
                    if screens.count > 2 { choice("Second display", $prefs.secondary) }
                }
            }
            Section(screens.count == 1 ? "One display connected" : "\(screens.count) displays connected") {
                ForEach(screens, id: \.info.uuid) { screen in
                    LabeledContent {
                        Toggle("Glide can use it", isOn: allowed(screen))
                            .labelsHidden()
                            .fixedSize()
                            .disabled(screen.allowed && screens.filter(\.allowed).count == 1)
                            .help("Glide can use this display")
                    } label: {
                        TextField("Name", text: name(screen), prompt: Text(screen.info.systemName))
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .multilineTextAlignment(.leading)
                        Text(detail(screen))
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in reload() }
        .onChange(of: prefs) { _, new in DisplayPrefs.saved = new }
    }

    private func reload() {
        Task { infos = await Displays.connected() }
    }

    private func choice(_ title: String, _ value: Binding<String?>) -> some View {
        // A choice for a display that is unplugged shows as Automatic, and comes back when it does.
        let shown = Binding<String?>(
            get: { infos.contains { $0.uuid == value.wrappedValue } ? value.wrappedValue : nil },
            set: { value.wrappedValue = $0 })
        return Picker(title, selection: shown) {
            Text("Automatic").tag(String?.none)
            ForEach(screens, id: \.info.uuid) { Text($0.name).tag(String?.some($0.info.uuid)) }
        }
    }

    private func detail(_ screen: GlideScreen) -> String {
        let role = screens.count == 1 ? nil : screen.number == 1 ? "Main" : screen.number == 2 ? "Second" : nil
        let place = screen.position.isEmpty ? nil : role == nil ? screen.position.prefix(1).uppercased() + screen.position.dropFirst() : screen.position
        let parts = [role, place].compactMap { $0 }
        let text = parts.isEmpty ? "Click the name to rename it" : parts.joined(separator: ", ")
        return screen.allowed ? text : text + ". Glide won't look at or touch this one"
    }

    private func allowed(_ screen: GlideScreen) -> Binding<Bool> {
        Binding(get: { screen.allowed }, set: { on in
            if on { prefs.off.remove(screen.info.uuid) } else { prefs.off.insert(screen.info.uuid) }
        })
    }

    private func name(_ screen: GlideScreen) -> Binding<String> {
        Binding(get: { prefs.names[screen.info.uuid] ?? "" },
                set: { prefs.names[screen.info.uuid] = $0.isEmpty ? nil : $0 })
    }
}

struct PersonalWordsSection: View {
    @Binding var text: String

    var body: some View {
        Section("Words to know") {
            TextEditor(text: $text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .frame(height: 84)
            Text("Words you use, one per line, such as names of people, places or your company. Every speech model on this Mac listens for them. Up to 100.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The editor and the remove question for saved tasks.
final class TaskSheets: ObservableObject {
    /// The sheet's subject; no task for a new one.
    struct Editing: Identifiable {
        let id = UUID()
        var task: SavedTask?
    }

    @Published var editing: Editing?
    @Published var removing: SavedTask?
}

/// Hung on the whole form: a row scrolled out of sight may not exist, and could show neither.
struct SavedTaskSheets: ViewModifier {
    let store: SavedTasks
    @ObservedObject var sheets: TaskSheets

    func body(content: Content) -> some View {
        content
            .sheet(item: $sheets.editing) {
                TaskEditor(store: store, original: $0.task, height: TaskEditor.height(inside: NSApp.keyWindow)).toggleStyle(ThemedSwitch())
            }
            .confirmationDialog("Remove “\(sheets.removing?.name ?? "")”?",
                                isPresented: Binding(get: { sheets.removing != nil }, set: { if !$0 { sheets.removing = nil } })) {
                Button("Remove", role: .destructive) { sheets.removing.map(store.remove) }
                Button("Cancel", role: .cancel) {}
            }
    }
}

struct SavedTasksSection: View {
    @ObservedObject var store: SavedTasks
    var run: (SavedTask) -> Void = { _ in }
    var sheets = TaskSheets()

    var body: some View {
        Section {
            ForEach(store.all) { task in
                LabeledContent {
                    HStack(spacing: 8) {
                        Button("Run") { run(task) }
                        Button("Edit") { sheets.editing = .init(task: task) }
                        Button { sheets.removing = task } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Remove this saved task")
                            .accessibilityLabel("Remove \(task.name)")
                    }
                    .fixedSize()
                } label: {
                    Text(task.name).lineLimit(1)
                    if !store.locked, !store.isTrusted(task) {
                        Text("Changed outside Glide. Choose Edit to check it.").lineLimit(2)
                    } else {
                        // A request can be 50,000 characters; two lines never need more than this.
                        Text(String(task.summary.prefix(300))).lineLimit(2)
                    }
                }
            }
            LabeledContent {
                Button("New task…") { sheets.editing = .init() }
            } label: {
                Text(store.all.isEmpty ? "No saved tasks yet" : "Add another task")
                Text("For example: start your servers, open a project, then ask Glide to check your mail.")
            }
        } header: {
            Text("Saved tasks").id("saved")
        } footer: {
            Text("Run one from the menu bar, or say \"run\" and its name. Command and Open steps run directly; what you ask Glide has the same checks as when you type it. You can also tell Glide what to automate, and it drafts the task for you to check.")
        }
    }
}

struct NeverTouchSection: View {
    @State private var apps: [String: String]
    private let save: ([String: String]) -> Void

    init(apps: [String: String] = NeverTouch.apps, save: @escaping ([String: String]) -> Void = { NeverTouch.apps = $0 }) {
        _apps = State(initialValue: apps)
        self.save = save
    }

    var body: some View {
        Section {
            ForEach(apps.sorted { $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }, id: \.key) { bundle, name in
                LabeledContent {
                    Button {
                        apps[bundle] = nil
                        save(apps)
                    } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Let Glide use \(name) again")
                        .accessibilityLabel("Remove \(name)")
                } label: {
                    HStack(spacing: 8) {
                        Image(nsImage: Self.icon(bundle)).resizable().frame(width: 18, height: 18)
                        Text(name).lineLimit(1).truncationMode(.tail)
                    }
                }
            }
            LabeledContent {
                Button("Add app…", action: choose)
            } label: {
                Text(apps.isEmpty ? "No apps yet" : "Add another app")
                Text("For example your password manager or banking app.")
            }
        } header: {
            Text("Apps Glide must never touch")
        } footer: {
            Text("Glide won't click, type in or read these apps, and leaves their windows out of every picture it takes, so it never sees them. If one is in front, Glide stops and says so. Voice typing still types what you say into them.")
        }
    }

    private static func icon(_ bundle: String) -> NSImage {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose the apps Glide must never touch."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { NeverTouch.add(appAt: url, to: &apps) }
        save(apps)
    }
}
