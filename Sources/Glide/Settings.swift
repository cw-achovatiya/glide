import AVFoundation
import AppKit
import Carbon.HIToolbox
import ServiceManagement
import Speech
import SwiftUI
import UniformTypeIdentifiers

/// Everything the user can change, read from UserDefaults where it is used.
enum Prefs {
    private static var d: UserDefaults { .standard }
    private static func bool(_ key: String, default value: Bool) -> Bool { d.object(forKey: key) as? Bool ?? value }

    /// Older versions had different defaults. Someone already using Glide keeps them, set or not.
    static func pinDefaultsOfExistingInstall(_ d: UserDefaults = .standard, preferred: [String] = Locale.preferredLanguages,
                                             supported: Set<String> = speechLanguages, optionTypes: () -> Bool = optionKeyIsForTyping) {
        leaveComplexMode(d)
        let version = d.integer(forKey: "defaultsVersion")
        guard version < 4 else { return }
        let old: [String: Any] = ["terminalAndFiles": true, "selfImprove": true, "selfImproveCode": true, "language": "en-IN"]
        let keys = Array(old.keys) + ["model", "effort", "instructions", "web", "helpers", "askBeforeSending", "handsFree", "shortcutLabel", "improvedOn"]
        // Files left in ~/.glide are no proof: after lost preferences they would switch terminal access on unasked.
        let used = version == 0 && keys.contains { d.object(forKey: $0) != nil }
        if used {
            for (key, value) in old where d.object(forKey: key) == nil { d.set(value, forKey: key) }
        }
        // Version 2 had no guide, so anyone who ran it is already set up.
        if used || version == 1 || version == 2, d.object(forKey: "guideDone") == nil { d.set(true, forKey: "guideDone") }
        let new = version == 0 && !used
        if new {
            // Said now, because a finished guide later looks the same as one skipped by an older version.
            d.set(true, forKey: "startedWithConnections")
            // Written once, so the key does not change when the user switches to another layout.
            if optionTypes() { d.set(DictationKey.rightCommand.rawValue, forKey: "dictationKey") }
        } else {
            // What `VoicePrefs` gives new installs by default, which someone who began with version 3 did not get.
            for (key, value) in ["handsFreeNeedsName": false, "hindiInRoman": true] where d.object(forKey: key) == nil { d.set(value, forKey: key) }
            let before = languageBeforeVersion4(preferred: preferred, supported: supported)
            if d.object(forKey: "language") == nil, before != defaultLanguage(preferred: preferred, supported: supported) { d.set(before, forKey: "language") }
        }
        d.set(4, forKey: "defaultsVersion")
    }

    /// Japanese keyboards have no right Option key, and layouts such as German type @ or [ with it.
    static func optionKeyIsForTyping() -> Bool {
        // Text Input Sources must not be read on another thread.
        guard Thread.isMainThread else { return false }
        if KBGetLayoutType(Int16(LMGetKbdType())) == OSType(kKeyboardJIS) { return true }
        guard let layout = KeyboardLayout.current else { return false }
        return "@[]{}".contains { layout.key(for: $0, command: false) == nil }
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
    static let unrestrictedKey = "unrestricted"
    static var unrestricted: Bool {
        get { bool(unrestrictedKey, default: false) }
        set { d.set(newValue, forKey: unrestrictedKey) }
    }
    static var language: String {
        get { d.string(forKey: "language") ?? systemLanguage }
        set { d.set(newValue, forKey: "language") }
    }
    static let speechLanguages = Set(SFSpeechRecognizer.supportedLocales().map { $0.identifier.replacingOccurrences(of: "_", with: "-") })
    private static let systemLanguage = defaultLanguage(preferred: Locale.preferredLanguages, supported: speechLanguages)

    /// The first of the user's languages the recogniser knows, in their region or else in the language's usual one.
    static func defaultLanguage(preferred: [String], supported: Set<String>) -> String {
        for language in preferred {
            let locale = Locale(identifier: language)
            guard let code = locale.language.languageCode?.identifier else { continue }
            let own = locale.region.map { "\(code)-\($0.identifier)" }
            let usual: String
            switch code {
            case "zh": usual = language.contains("Hant") ? "zh-TW" : "zh-CN"
            case "en": usual = "en-US"
            case "es": usual = "es-419"
            case "ar": usual = "ar-SA"
            default: usual = "\(code)-\(code.uppercased())"
            }
            let related = supported.filter { $0.hasPrefix("\(code)-") }.sorted()
            if let found = ([own, usual].compactMap { $0 } + related).first(where: supported.contains) { return found }
        }
        return "en-US"
    }

    /// What versions 1 to 3 picked, kept for the people who use them.
    private static func languageBeforeVersion4(preferred: [String], supported: Set<String>) -> String {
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
            extra += "\n\nRelaxed mode is on.Do not call confirm for ordinary work, including sending and posting. Call it only before paying or ordering, deleting data for good, or an irreversible change to an account, security or the system."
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
    /// Of a "heard => Written" line, only what gets written.
    static func words(in text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: \.isNewline)
            .flatMap { line -> [Substring] in
                guard let arrow = line.range(of: "=>") else { return line.split(separator: ",") }
                let written = line[arrow.upperBound...]
                return written.count > 50 ? [] : [written]
            }
            .map { String($0.trimmingCharacters(in: .whitespaces).prefix(50)) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            .prefix(100).map { $0 }
    }

    /// For Apple's recogniser only. The downloaded models drop speech that merely repeats their word list, so a request
    /// made of app names would be lost there.
    @MainActor static var recogniserWords: [String] {
        recogniserWords(own: wordList, apps: NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName))
    }
    /// The user's words first, so the names of open apps never push one out.
    static func recogniserWords(own: [String], apps: [String]) -> [String] { words(in: (own + apps).joined(separator: "\n")) }
}

/// The three stored safety switches as the one choice they amount to.
enum AskMode: CaseIterable {
    case careful, balanced, relaxed, unrestricted

    /// The ones to pick from. Unrestricted lies on top of one of them, behind a question of its own.
    static let choices: [AskMode] = [.careful, .balanced, .relaxed]

    /// The same order as `Prefs.promptAdditions`: the freest one that is on counts.
    static func of(askBeforeSending: Bool, ultraFree: Bool, unrestricted: Bool) -> AskMode {
        unrestricted ? .unrestricted : ultraFree ? .relaxed : askBeforeSending ? .careful : .balanced
    }

    static func saved(in d: UserDefaults = .standard) -> AskMode {
        func on(_ key: String) -> Bool { d.object(forKey: key) as? Bool ?? false }
        return of(askBeforeSending: on(Prefs.askBeforeSendingKey), ultraFree: on(Prefs.ultraFreeKey), unrestricted: on(Prefs.unrestrictedKey))
    }

    /// Writes nothing when this is already the choice: some saved combinations behave a little differently from what
    /// picking the same mode today would store.
    func use(in d: UserDefaults = .standard) {
        guard self != Self.saved(in: d) else { return }
        // On its own switch only, so turning it off goes back to the mode from before.
        guard self != .unrestricted else { return d.set(true, forKey: Prefs.unrestrictedKey) }
        d.set(self == .careful, forKey: Prefs.askBeforeSendingKey)
        d.set(self == .relaxed, forKey: Prefs.ultraFreeKey)
        d.set(false, forKey: Prefs.unrestrictedKey)
    }

    static func turnOffUnrestricted(in d: UserDefaults = .standard) { d.set(false, forKey: Prefs.unrestrictedKey) }

    var title: String {
        switch self {
        case .careful: return "Careful"
        case .balanced: return "Balanced"
        case .relaxed: return "Relaxed"
        case .unrestricted: return "Unrestricted"
        }
    }

    var detail: String {
        switch self {
        case .careful: return "Asks before every send or post, even when you told it to. Also asks before paying."
        case .balanced: return "Does what you told it to. Asks before paying, and before a send, post or delete you didn't ask for."
        case .relaxed: return "Sends and posts without asking. Still asks before paying, and before a delete you didn't ask for."
        case .unrestricted: return "Pays, deletes, runs any command and types passwords you give it, without asking."
        }
    }

    /// The whole story, behind the info button.
    var more: String {
        switch self {
        case .careful: return "If you tell Glide to delete something, it goes ahead once. Everything else works as in Balanced."
        case .balanced: return "Telling Glide to send, post or delete covers one of each in a task. It asks before another. It also asks before opening a web address you didn't mention, opening a link into another app, running a program, or typing in Terminal and code apps. It never types passwords, and it refuses dangerous commands it recognises."
        case .relaxed: return "Glide also opens web addresses and types simple commands in Terminal and code apps without asking. With hands-free on, speech it overhears can do these things too, and can send and post. It still asks before sending the same thing twice, sending when you said not to, running a program or a longer command, and opening links into other apps, apart from Settings, Mail, Messages, Maps and the App Store. It never types passwords, and it refuses dangerous commands it recognises."
        case .unrestricted: return "Glide pays, deletes, runs dangerous commands and types passwords you give it without asking. It may also answer macOS security questions. You may not get money or files back, and a web page or document could trick the AI into it. Glide still asks before sending something you told it not to send, and before saved task steps marked to ask. Speech it overhears hands-free follows the choice you had before this one. Apps it must never touch stay off limits. It never presses the keys that lock your Mac, log you out or force apps to quit. Captchas stay yours, and your AI may still refuse some things."
        }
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
        Permission(title: "Accessibility", why: "So Glide can click, type and notice your shortcut keys", icon: "cursorarrow.click", granted: { AXIsProcessTrusted() }) {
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
        Permission(title: "Speech Recognition", why: "Turns your voice into text for hands-free and the built-in voice model", icon: "waveform", required: false, granted: { SFSpeechRecognizer.authorizationStatus() == .authorized }) {
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                SFSpeechRecognizer.requestAuthorization { _ in }
            } else {
                openSettings("Privacy_SpeechRecognition")
            }
        },
        Permission(title: "Dictation", why: "Your Mac's own speech-to-text, for hands-free and the built-in voice model", icon: "keyboard", required: false, granted: { dictationOn }) {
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

    /// A switch in Keyboard settings, not something macOS asks about.
    var isDictation: Bool { title == "Dictation" }
    var grantedLabel: String { isDictation ? "On" : "Allowed" }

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

    /// macOS often applies Screen Recording only once the app has started again, so that comes before a reset.
    var worksAfterReopening: Bool { tccService == "ScreenCapture" }

    /// The line under the title while it is off. `asked`: Allow was pressed before.
    func note(asked: Bool, stuck: Bool, isAdmin: Bool = Guide.isAdministrator) -> String {
        if asked, tccService != nil, !isAdmin {
            return "Ask the person who manages this Mac to switch on Glide in System Settings. macOS needs an administrator password."
                + (stuck && worksAfterReopening ? " Already on? Reopen Glide." : "")
        }
        if stuck { return stuckNote }
        return isDictation ? why + ". Switch on Dictation in Keyboard settings." : why
    }

    /// Said in place of `why` while it is stuck.
    var stuckNote: String {
        worksAfterReopening ? "Switched it on? Reopen Glide first. Use Reset only if it still asks."
            : "Use Reset if Glide is switched on in System Settings but still asks. Not in the list? Drag Glide from Finder into it."
    }

    /// Glide in Finder, beside the list it can be dragged into.
    func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        if let tccService { Self.openSettings("Privacy_\(tccService)") }
    }

    /// The ones shown: the voice ones only while the built-in voice model is in use.
    static func shown(builtInVoice: Bool) -> [Permission] { all.filter { $0.required || builtInVoice } }
    /// Required ones that are off. What Glide can't work without.
    static var missing: [Permission] { all.filter { $0.required && !$0.granted() } }
    static var allGranted: Bool { missing.isEmpty }
}

// MARK: - Tabs and search

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", ai = "AI", voice = "Voice"
    case shortcuts = "Shortcuts", tasks = "Saved tasks", safety = "Safety"
    case displays = "Displays", permissions = "Permissions"
    case activity = "Activity", learning = "Learning"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .ai: return "sparkles"
        case .voice: return "waveform"
        case .shortcuts: return "command"
        case .tasks: return "play.square.stack"
        case .safety: return "hand.raised.fill"
        case .displays: return "display"
        case .permissions: return "lock.fill"
        case .activity: return "list.bullet.rectangle"
        case .learning: return "chart.line.uptrend.xyaxis"
        }
    }

    /// Learning runs from Glide's source code, which a released copy does not have.
    static let canLearn = Bundle.main.object(forInfoDictionaryKey: "GlideSource") != nil

    static func shown(canLearn: Bool = canLearn) -> [SettingsTab] { allCases.filter { $0 != .learning || canLearn } }
}

/// A card that search, the menu bar and other windows can open Settings at.
enum SettingsSection: String, CaseIterable {
    case power, login, look, chat, about
    case connection, model, abilities, mind, appNotes
    case handsFree, microphone, typing, replies, language, speechModels, words, troubleshooting
    case keys, shortcuts, saved
    case asking, neverTouch
    case displays, permissions, health
    case usage, requests, learning

    var tab: SettingsTab {
        switch self {
        case .power, .login, .look, .chat, .about: return .general
        case .connection, .model, .abilities, .mind, .appNotes: return .ai
        case .handsFree, .microphone, .typing, .replies, .language, .speechModels, .words, .troubleshooting: return .voice
        case .keys, .shortcuts: return .shortcuts
        case .saved: return .tasks
        case .asking, .neverTouch: return .safety
        case .displays: return .displays
        case .permissions, .health: return .permissions
        case .usage, .requests: return .activity
        case .learning: return .learning
        }
    }
}

enum SettingsSearch {
    struct Entry: Equatable, Identifiable {
        let title: String
        let keywords: String
        let section: SettingsSection
        var id: String { title }
    }

    private static func entry(_ title: String, _ section: SettingsSection, _ keywords: String = "") -> Entry {
        Entry(title: title, keywords: keywords, section: section)
    }

    static let all: [Entry] = [
        entry("Assistant on or off", .power, "turn pause"),
        entry("Voice typing on or off", .power, "dictation turn"),
        entry("Open Glide when I log in", .login, "start startup launch login"),
        entry("Colour", .look, "theme color accent appearance"),
        entry("Where Glide shows its bar", .look, "position top bottom move"),
        entry("Bar position", .look, "reset move drag"),
        entry("New chat", .chat, "clear forget conversation"),
        entry("Updates", .about, "version new about release"),
        entry("Connection", .connection, "ai claude account sign in login detect"),
        entry("API key", .connection, "anthropic token password"),
        entry("Amazon Bedrock", .connection, "aws region profile"),
        entry("Custom server", .connection, "openrouter ollama lm studio endpoint local address"),
        entry("Codex and Antigravity", .connection, "chatgpt openai gemini google"),
        entry("Model", .model, "sonnet opus haiku claude faster cheaper"),
        entry("Thinking", .model, "effort quick fast more most balanced careful speed"),
        entry("Read and save files", .abilities, "folder documents downloads desktop access"),
        entry("Run terminal commands", .abilities, "shell edit files"),
        entry("Search the web", .abilities, "internet browse"),
        entry("Split long jobs into parts", .abilities, "helper agents"),
        entry("Always keep in mind", .mind, "instructions about me preferences"),
        entry("Notes for one app", .appNotes, "instructions mail"),
        entry("Hands-free", .handsFree, "listen microphone talk"),
        entry("Microphone", .microphone, "input airpods headset hear"),
        entry("Mac voice and speed", .replies, "speak faster slower siri reply"),
        entry("Clean up what I say", .typing, "dictation um punctuation"),
        entry("Write Hindi in", .typing, "roman letters hinglish devanagari script"),
        entry("Answer out loud", .replies, "speak voice sound reply sentences"),
        entry("Language", .language, "speak english hindi"),
        entry("Speech to text", .speechModels, "whisper parakeet model download recognise"),
        entry("Text to speech", .speechModels, "voice kokoro download"),
        entry("Words to know", .words, "names vocabulary spelling"),
        entry("Glide doesn't hear me", .troubleshooting, "microphone report problem"),
        entry("Saved audio", .troubleshooting, "recording delete keep privacy"),
        entry("Ask Glide key", .keys, "shortcut push to talk space option"),
        entry("Voice typing key", .keys, "dictation shortcut fn option"),
        entry("Keys for yes and no", .keys, "confirm question escape"),
        entry("Shortcuts", .shortcuts, "keyboard keys hotkey"),
        entry("Saved tasks", .saved, "routine automation run command"),
        entry("When Glide asks first", .asking, "safety confirm send post pay delete careful balanced relaxed standard ultra free mode without asking"),
        entry("Unrestricted", .asking, "safety mode advanced without asking"),
        entry("Apps Glide must never touch", .neverTouch, "block privacy bank password"),
        entry("Displays", .displays, "monitor screen main second"),
        entry("Permissions", .permissions, "accessibility screen recording microphone allow"),
        entry("Health check", .health, "problem broken test report help"),
        entry("What Glide has used", .usage, "cost tokens money dollars"),
        entry("Recent requests", .requests, "history activity delete"),
        entry("Learn from my tasks", .learning, "improve lessons mistakes"),
    ]

    /// Up to 8, titles that hold every typed word before those that only match by a keyword.
    static func results(_ typed: String, canLearn: Bool = SettingsTab.canLearn) -> [Entry] {
        let words = typed.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let shown = all.filter { canLearn || $0.section.tab != .learning }
        let named = shown.filter { entry in words.allSatisfy { entry.title.lowercased().contains($0) } }
        let related = shown.filter { entry in
            !named.contains(entry) && words.allSatisfy { "\(entry.title) \(entry.keywords) \(entry.section.tab.rawValue)".lowercased().contains($0) }
        }
        return Array((named + related).prefix(8))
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
    /// The card a search just opened, ringed for a moment.
    @Published var ringed: SettingsSection?
    var changeShortcut: () -> Void = {}
    var resetBar: () -> Void = {}
    var runSaved: (SavedTask) -> Void = { _ in }
    var chooseShortcut: (GlideAction) -> Void = { _ in }
    var clearShortcut: (GlideAction) -> Void = { _ in }
    var resetShortcut: (GlideAction) -> Void = { _ in }
    /// The activity on disk is gone, so what the app still holds of it goes too.
    var activityDeleted: () -> Void = {}
    /// Asks Codex which models the user's plan has. Nil outside the app, where nothing may start Codex.
    var listCodexModels: (() async -> [KeyCheck.Model]?)?
    /// Once per launch is enough, and it takes Codex a while.
    var askedCodex = false
    var newConversation: () -> Void = {}
    var setHandsFree: (Bool) -> Void = { _ in }
    /// Another microphone was picked, so hands-free can move to it.
    var microphoneChanged: () -> Void = {}
    var setPower: (Power) -> Void = { Power.saved = $0 }
    var improve: ([String]) -> Void = { _ in }
    var isImproving: () -> Bool = { false }
    var takenKeys: () -> Set<GlideAction> = { [] }
    /// The shown name of the model just picked.
    var modelChanged: (String) -> Void = { _ in }
    /// Sends a past request again, through the same path and checks as a typed one. Nil hides its button.
    var askAgain: ((String) -> Void)?
    /// Why `askAgain` can't run now, or nil when it can.
    var askAgainBlocked: () -> String? = { nil }

    func binding<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> Binding<T> {
        Binding(get: get, set: { [weak self] value in
            set(value)
            self?.tick += 1
        })
    }

    /// A switch that shows off while it has no effect, and keeps what the user had chosen for when it does again.
    func binding(_ get: @escaping () -> Bool, _ set: @escaping (Bool) -> Void, while available: Bool) -> Binding<Bool> {
        binding({ available && get() }, { if available { set($0) } })
    }

    /// A section wins over the tab, so a caller that names an old place still lands on the right card.
    func open(_ tab: SettingsTab, section: String? = nil) {
        let wanted = section.flatMap(SettingsSection.init(rawValue:))?.tab ?? tab
        self.tab = wanted == .learning && !SettingsTab.canLearn ? .activity : wanted
        scrollTarget = section
    }

    func open(_ entry: SettingsSearch.Entry) {
        open(entry.section.tab, section: entry.section.rawValue)
        ringed = entry.section
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if self?.ringed == entry.section { self?.ringed = nil }
        }
    }
}

// MARK: - The window's content

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @AppStorage(Theme.key) private var theme = Theme.standard
    @StateObject private var health = HealthCheck()
    @StateObject private var taskSheets = TaskSheets()

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(model: model)
            Rectangle().fill(DS.stroke).frame(width: 1).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                Text(model.tab.rawValue).font(DS.Font.title).foregroundStyle(DS.text)
                    .accessibilityAddTraits(.isHeader)
                    .settingsColumn()
                    .padding(.top, DS.Space.xs)
                    .padding(.bottom, DS.Space.m)
                ScrollViewReader { proxy in
                    ScrollView {
                        content
                            .settingsColumn()
                            .padding(.top, DS.Space.xs)
                            .padding(.bottom, DS.Space.xxl)
                    }
                    .overlayScrollbar()
                    .onChange(of: model.scrollTarget, initial: true) { _, target in
                        guard let target else { return }
                        DispatchQueue.main.async {
                            withAnimation { proxy.scrollTo(target, anchor: .top) }
                            model.scrollTarget = nil
                        }
                    }
                    // A new tab starts at its top, not where the last one was scrolled to.
                    .id(model.tab)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DS.window)
        }
        .modifier(SavedTaskSheets(store: .shared, sheets: taskSheets))
        .frame(minWidth: 760, minHeight: 420, idealHeight: 560)
        .toggleStyle(ThemedSwitch())
        .buttonStyle(.glideSecondary)
        .tint(theme.accent ?? .gray)
    }

    @ViewBuilder private var content: some View {
        switch model.tab {
        case .general: GeneralSettings(model: model)
        case .ai: AISettings(model: model)
        case .voice: VoiceSettings(model: model)
        case .shortcuts: ShortcutSettings(model: model)
        case .tasks: SavedTasksSection(store: .shared, run: model.runSaved, sheets: taskSheets).settingsSection(.saved, model)
        case .safety: SafetySettings(model: model)
        case .displays: DisplaysSettings().settingsSection(.displays, model)
        case .permissions: PermissionSettings(model: model, health: health)
        case .activity: ActivitySettings(model: model, sheets: taskSheets)
        case .learning: LearningSettings(model: model)
        }
    }
}

private struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel
    @State private var typed = ""
    @State private var picked = 0

    var body: some View {
        let found = SettingsSearch.results(typed)
        let searching = !typed.trimmingCharacters(in: .whitespaces).isEmpty
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.xs) {
                GlideField("Search settings", text: $typed, prompt: "Search")
                    .onChange(of: typed) { picked = 0 }
                    .onSubmit { if found.indices.contains(picked) { open(found[picked]) } }
                    .onKeyPress(.downArrow) { move(1, in: found) }
                    .onKeyPress(.upArrow) { move(-1, in: found) }
                    .onExitCommand { typed = "" }
            }
            .padding(.horizontal, DS.Space.s)
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    if searching {
                        ForEach(Array(found.enumerated()), id: \.element.id) { index, entry in
                            SidebarItem(entry.title, icon: entry.section.tab.icon, selected: index == picked) { open(entry) }
                                .help("In \(entry.section.tab.rawValue)")
                                .accessibilityHint("In \(entry.section.tab.rawValue)")
                        }
                        if found.isEmpty {
                            Text("No setting found").font(DS.Font.label).foregroundStyle(DS.secondary)
                                .padding(.horizontal, DS.Space.s).frame(height: DS.Size.sidebarRow)
                        }
                    } else {
                        ForEach(SettingsTab.shown(canLearn: SettingsTab.canLearn || model.tab == .learning)) { tab in
                            SidebarItem(tab.rawValue, icon: tab.icon, selected: model.tab == tab) { model.tab = tab }
                        }
                    }
                }
                .padding(.horizontal, DS.Space.s)
            }
            .overlayScrollbar()
            Text(glideVersion).font(DS.Font.caption).foregroundStyle(DS.secondary).lineLimit(1)
                .padding(.horizontal, DS.Space.l)
                .padding(.bottom, DS.Space.m)
        }
        .padding(.top, DS.Space.m)
        .frame(width: DS.Size.sidebar)
        .frame(maxHeight: .infinity)
        .background(SidebarBackground())
    }

    private func move(_ step: Int, in found: [SettingsSearch.Entry]) -> KeyPress.Result {
        guard !found.isEmpty else { return .ignored }
        picked = min(max(picked + step, 0), found.count - 1)
        return .handled
    }

    private func open(_ entry: SettingsSearch.Entry) {
        typed = ""
        model.open(entry)
    }
}

// MARK: - Shared pieces

/// The cards of one tab, evenly spaced.
struct SettingsPage<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { VStack(alignment: .leading, spacing: DS.Space.xl) { content } }
}

private struct SettingsSectionMark: ViewModifier {
    let section: SettingsSection
    @ObservedObject var model: SettingsModel
    @AppStorage(Theme.key) private var theme = Theme.standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let on = model.ringed == section
        content
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.card + DS.Space.xs, style: .continuous)
                    .strokeBorder(theme.ink, lineWidth: 2)
                    .padding(-DS.Space.s)
                    .opacity(on ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: on)
                    .allowsHitTesting(false)
            }
            .id(section.rawValue)
    }
}

extension View {
    /// Lets search and other windows scroll to this card.
    func settingsSection(_ section: SettingsSection, _ model: SettingsModel) -> some View { modifier(SettingsSectionMark(section: section, model: model)) }

    /// For a `Picker`: the same width whatever its choices are, so menus above each other line up. Before macOS 26 a menu
    /// is only as wide as its longest choice, at the row's end.
    func menuWidth(_ width: CGFloat = 200) -> some View { labelsHidden().fillsItsWidth().frame(width: width, alignment: .trailing) }

    @ViewBuilder private func fillsItsWidth() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { buttonSizing(.flexible) } else { self }
        #else
        self
        #endif
    }

    /// The centred reading column that the title and the cards share.
    fileprivate func settingsColumn() -> some View {
        frame(maxWidth: DS.Size.content, alignment: .leading)
            .padding(.horizontal, DS.Space.xxl)
            .frame(maxWidth: .infinity)
    }
}

/// A row that opens to show more under it.
private struct ExpandingRow<Label: View, Content: View>: View {
    /// Open whatever the user does, for something they must not lose sight of.
    var keepOpen = false
    @ViewBuilder let label: Label
    @ViewBuilder let content: Content
    @State private var opened = false
    private var open: Bool { opened || keepOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { if !keepOpen { opened.toggle() } } label: {
                HStack(spacing: DS.Space.s) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 12)
                    label.frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, DS.Space.m)
                .padding(.vertical, DS.Space.s)
                .frame(minHeight: DS.Size.row)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Open" : "Closed")
            if open {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, DS.Space.m + 12 + DS.Space.s)
                    .padding(.trailing, DS.Space.m)
                    .padding(.bottom, DS.Space.m)
            }
        }
        // Stays open afterwards, so nothing moves under the pointer that just switched it off.
        .onChange(of: keepOpen, initial: true) { if keepOpen { opened = true } }
    }
}

/// Copies something and says so on itself for two seconds.
struct CopyButton: View {
    let title: String
    let text: () -> Void
    @State private var copied = 0

    init(_ title: String, copy: @escaping () -> Void) {
        self.title = title
        text = copy
    }

    var body: some View {
        Button {
            text()
            copied += 1
            let mine = copied
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if copied == mine { copied = 0 } }
        } label: {
            // Both words take part in the width, so the button does not change size.
            ZStack {
                Text(title).opacity(copied > 0 ? 0 : 1)
                Text("Copied").opacity(copied > 0 ? 1 : 0)
            }
        }
        .accessibilityLabel(copied > 0 ? "Copied" : title)
    }
}

/// A small symbol at the end of a row.
struct RowIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    init(_ symbol: String, _ label: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(DS.secondary)
                .frame(width: DS.Size.smallControl, height: DS.Size.control)
                .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// An app with its icon, and its controls on the right.
struct AppRow<Controls: View>: View {
    let bundle: String
    let name: String
    var detail: String?
    @ViewBuilder let controls: Controls

    var body: some View {
        LabeledContent {
            HStack(spacing: DS.Space.s) { controls }
        } label: {
            HStack(spacing: DS.Space.s) {
                Image(nsImage: AppChooser.icon(bundle)).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
                SettingsLabel(name, detail: detail)
            }
        }
    }
}

@MainActor
enum AppChooser {
    static func icon(_ bundle: String) -> NSImage {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    static func choose(_ message: String, several: Bool) -> [URL] {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = several
        panel.prompt = "Add"
        panel.message = message
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// Said for a picked app that `NeverTouch.add` turned down.
    static func couldNotAdd(_ url: URL) {
        let alert = NSAlert()
        alert.messageText = "Glide couldn't add “\(url.deletingPathExtension().lastPathComponent)”"
        alert.informativeText = "It is Glide itself, or macOS doesn't know it as an app. Pick another app."
        alert.runModal()
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var updater = Updater.shared
    // Watched, because the bar can also be dragged or put back while Settings is open.
    @AppStorage("barOffsetX") private var barX = 0.0
    @AppStorage("barOffsetY") private var barY = 0.0
    @State private var login = SMAppService.Status.notRegistered
    @State private var loginProblem: String?

    var body: some View {
        SettingsPage {
            whatsOn.settingsSection(.power, model)
            look.settingsSection(.look, model)
            SettingsCard {
                SettingsRow("Chat", detail: "A new chat starts fresh and keeps the old one in Past chats.") {
                    Button("New chat") { model.newConversation() }
                }
            }
            .settingsSection(.chat, model)
            about.settingsSection(.about, model)
        }
    }

    private var whatsOn: some View {
        SettingsCard("What's on") {
            // Without this the switches below look on while nothing works.
            TimelineView(.periodic(from: .now, by: 5)) { context in
                let power = Power.saved
                if !power.main || power.paused(at: context.date) {
                    VStack(spacing: 0) {
                        SettingsRow(power.main ? "Paused until \((power.pausedUntil ?? context.date).formatted(date: .omitted, time: .shortened))" : "Glide is off",
                                    detail: "What is switched on below works again once Glide is on.") {
                            Button("Turn on") {
                                var next = Power.saved
                                next.main = true
                                next.pausedUntil = nil
                                model.setPower(next)
                                model.tick += 1
                            }
                        }
                        CardDivider()
                    }
                }
            }
            Toggle(isOn: power(\.assistant)) { SettingsLabel("Assistant", detail: "Give Glide a task and it does it on your screen.") }
            CardDivider()
            Toggle(isOn: power(\.dictation)) {
                SettingsLabel("Voice typing", detail: "Glide types what you say and nothing else. It works with the assistant off.")
            }
            CardDivider()
            openAtLogin.settingsSection(.login, model)
        }
    }

    private var openAtLogin: some View {
        VStack(spacing: 0) {
            Toggle(isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: setLogin)) {
                SettingsLabel("Open Glide when I log in", detail: loginProblem ?? (login == .requiresApproval ? "macOS is holding this back. Allow Glide under Login Items." : nil), detailLines: 2)
            }
            if login == .requiresApproval || loginProblem != nil {
                CardDivider()
                SettingsRow("Allow Glide in System Settings", detail: "General > Login Items") {
                    Button("Open System Settings") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
        }
        .onAppear { login = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login = SMAppService.mainApp.status }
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

    private func setLogin(_ on: Bool) {
        loginProblem = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            VoiceLog.add("Could not change opening at login: \(error.localizedDescription)")
            loginProblem = "macOS didn't let Glide change this. Try again, or \(on ? "add Glide" : "remove it") yourself under Login Items."
        }
        login = SMAppService.mainApp.status
    }

    private var look: some View {
        SettingsCard("Look") {
            ThemePicker()
            CardDivider()
            SettingsRow("Where Glide shows its bar", detail: "You can also drag the bar anywhere.",
                        more: "The bar and Glide's answers. You can also drag the bar anywhere; double-click it to put it back.") {
                Picker("Where Glide shows its bar", selection: model.binding({ Prefs.barAtBottom }, { Prefs.barAtBottom = $0 })) {
                    Text("Top of the screen").tag(false)
                    Text("Bottom of the screen").tag(true)
                }
                .menuWidth()
            }
            CardDivider()
            SettingsRow("Bar position", detail: "Put the bar back where Glide keeps it by default.") {
                Button("Reset") {
                    Prefs.barOffset = (0, 0)
                    model.resetBar()
                }
                .disabled(barX == 0 && barY == 0)
            }
        }
    }

    @ViewBuilder private var about: some View {
        SettingsCard("About") {
            if updater.isOn {
                SettingsRow(glideVersion, detail: [updateStatus, updater.lastChecked.map { "Last checked \($0.formatted(.relative(presentation: .named)))." }]
                    .compactMap { $0 }.joined(separator: " "), detailLines: 4) {
                    BusyButton(updateButton, busy: updater.state == .checking) { updater.check() }
                        .buttonStyle(.glideSecondary(minWidth: 136))
                }
                CardDivider()
                Toggle(isOn: model.binding({ Prefs.autoUpdate && updater.policy.autoUpdate }, { Prefs.autoUpdate = $0 })) {
                    SettingsLabel("Update automatically", detail: updatePolicyNote, detailLines: 2)
                }
                .disabled(!updater.policy.autoUpdate)
                if let notes = updater.releaseNotes {
                    CardDivider()
                    ExpandingRow { Text("What's new in this version").font(DS.Font.body).foregroundStyle(DS.text) } content: {
                        Text(notes).font(DS.Font.label).foregroundStyle(DS.text).textSelection(.enabled)
                    }
                }
            } else {
                SettingsRow(glideVersion, detail: UpdatesOff.reason(isDeveloperBuild: SettingsTab.canLearn, location: Bundle.main.bundleURL), detailLines: 3) { EmptyView() }
            }
        }
    }

    private var updateStatus: String {
        switch updater.state {
        case .waiting: return "Glide looks for new versions by itself."
        case .checking: return "Looking for a new version…"
        case .upToDate: return "You have the newest version."
        case let .ready(version): return "Version \(version) is ready. Glide reopens with it while you're not using it."
        case let .confirm(version): return "Version \(version) is a major update. Click Install to get it."
        case .failed: return updater.failure.message + " Glide also tries again by itself."
        }
    }

    private var updateButton: String {
        if case .confirm = updater.state { return "Install" }
        return "Check for updates"
    }

    private var updatePolicyNote: String {
        if let pin = updater.policy.pin { return "Whoever manages this Mac keeps Glide at version \(pin)." }
        return updater.policy.autoUpdate ? "Glide installs new versions by itself and reopens while you're not using it."
            : "Whoever manages this Mac turned this off."
    }
}

enum UpdatesOff {
    /// The same reasons `Updater.key` turns updates off for.
    static func reason(isDeveloperBuild: Bool, location: URL, canWrite: (String) -> Bool = FileManager.default.isWritableFile(atPath:)) -> String {
        if isDeveloperBuild { return "Updates are off in this copy, because it was built on this Mac." }
        let writable = canWrite(location.deletingLastPathComponent().path)
        if location.path.hasPrefix("/Applications/"), !writable {
            return "Updates are off, because your account can't change the Applications folder. Ask an administrator of this Mac to update Glide, or move it to the Applications folder in your home folder."
        }
        if location.path.contains("/AppTranslocation/") || !writable {
            return "Updates are off, because Glide can't replace itself here. Move Glide to your Applications folder, then open it again."
        }
        return "Updates are off in this copy."
    }
}

// MARK: - Shortcuts

private struct ShortcutSettings: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SettingsPage {
            keys.settingsSection(.keys, model)
            SettingsCard("Other shortcuts", footer: "Work from any app. Click a key to change it.") {
                ForEach(GlideAction.allCases) { action in
                    if action != GlideAction.allCases.first { CardDivider() }
                    SettingsRow(action.title, detail: model.takenKeys().contains(action) ? "Taken by another app" : nil) {
                        let label = Shortcuts.label(action)
                        HStack(spacing: DS.Space.xs) {
                            let canReset = Shortcuts.isCustom(action) && action.standard != nil
                            RowIconButton("arrow.counterclockwise", "Use the standard key, \(action.standard?.label ?? "none"), for \(action.title)") { model.resetShortcut(action) }
                                .disabled(!canReset)
                                .opacity(canReset ? 1 : action.standard == nil ? 0 : 0.4)
                                .accessibilityHidden(action.standard == nil)
                            Button(label ?? "Set key") { model.chooseShortcut(action) }.buttonStyle(.glideSecondary(minWidth: 88))
                                .help(label.map { Shortcuts.spelled($0) } ?? "")
                                .accessibilityLabel(label.map { Shortcuts.spelled($0) } ?? "Set key")
                            RowIconButton("xmark.circle.fill", "Remove the shortcut for \(action.title)") { model.clearShortcut(action) }
                                .disabled(label == nil)
                                .opacity(label == nil ? 0.4 : 1)
                        }
                    }
                }
            }
            .settingsSection(.shortcuts, model)
        }
    }

    private var keys: some View {
        SettingsCard("Main keys") {
            SettingsRow("Ask Glide", detail: "Hold it to talk, tap it to type. Click to change.") {
                Button(Prefs.shortcutLabel) { model.changeShortcut() }.buttonStyle(.glideSecondary(minWidth: 88))
                    .help(Shortcuts.spelled(Prefs.shortcutLabel))
                    .accessibilityLabel(Shortcuts.spelled(Prefs.shortcutLabel))
            }
            CardDivider()
            SettingsRow("Voice typing", detail: Prefs.dictationKey != .fn ? "Hold it, speak, let go. Double-tap to keep it on."
                : Self.globeKeyDoesSomething ? "In System Settings > Keyboard, set \"Press Globe key to\" to \"Do Nothing\"."
                : "Many keyboards not made by Apple don't send Fn. If nothing happens, pick another key.",
                        more: "Hold the key, speak, then let go. Double-tap it to keep voice typing on, and press it again to finish. If your keyboard doesn't have the key, or you type with it, pick another one. Many keyboards not made by Apple don't send Fn to the Mac.",
                        detailLines: 2) {
                Picker("Voice typing", selection: model.binding({ Prefs.dictationKey }, { Prefs.dictationKey = $0 })) {
                    ForEach(DictationKey.allCases) { Text($0.name).tag($0) }
                }
                .menuWidth()
            }
            CardDivider()
            SettingsRow("Pause, then stop", detail: "While Glide acts, Esc pauses it. Esc again stops it.") { Keycap(text: "Esc") }
            CardDivider()
            SettingsRow("Say yes to a question", detail: "Works only while Glide asks.", more: "When Glide asks before a risky step. Works only while it asks.") {
                ConfirmKeyButton(key: model.binding({ Prefs.confirmYesKey }, { Prefs.confirmYesKey = $0 }), other: Prefs.confirmNoKey, standard: .yes)
            }
            CardDivider()
            SettingsRow("Say no to a question", detail: "Works only while Glide asks.", more: "When Glide asks before a risky step. Works only while it asks.") {
                ConfirmKeyButton(key: model.binding({ Prefs.confirmNoKey }, { Prefs.confirmNoKey = $0 }), other: Prefs.confirmYesKey, standard: .no)
            }
        }
    }

    /// macOS also acts on the Fn key, such as opening the emoji list, unless it was told not to.
    private static var globeKeyDoesSomething: Bool {
        CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? Int != 0
    }
}

// MARK: - Safety

private struct SafetySettings: View {
    @ObservedObject var model: SettingsModel
    @State private var confirming = false
    @AppStorage(Theme.key) private var theme = Theme.standard
    // Watched, because the menu changes them too while Settings is open.
    @AppStorage(Prefs.askBeforeSendingKey) private var askBeforeSending = false
    @AppStorage(Prefs.ultraFreeKey) private var ultraFree = false
    @AppStorage(Prefs.unrestrictedKey) private var unrestricted = false

    var body: some View {
        SettingsPage {
            SettingsCard("When Glide asks first",
                         footer: Prefs.terminalAndFiles ? "Terminal commands you allow in Settings > AI are checked by Claude Code, not by this choice." : nil) {
                ForEach(AskMode.choices, id: \.self) { mode in
                    row(mode)
                    CardDivider()
                }
                ExpandingRow(keepOpen: unrestricted) { SettingsLabel("Advanced", detail: "Unrestricted: Glide works without asking first.") } content: { unrestrictedRow }
            }
            .settingsSection(.asking, model)
            NeverTouchSection().settingsSection(.neverTouch, model)
        }
        .confirmationDialog("Turn on Unrestricted?", isPresented: $confirming) {
            Button("Turn on", role: .destructive) { AskMode.unrestricted.use() }
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: {
            Text(AskMode.unrestricted.more)
        }
    }

    private var unrestrictedRow: some View {
        HStack(spacing: DS.Space.l) {
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                HStack(spacing: DS.Space.xs) {
                    Text(AskMode.unrestricted.title).font(DS.Font.body).foregroundStyle(DS.text)
                    InfoButton(title: AskMode.unrestricted.title, text: AskMode.unrestricted.more)
                }
                let warning = "Unrestricted is on. Glide doesn't ask before paying or deleting."
                (unrestricted ? Text("\(Image(systemName: "exclamationmark.triangle.fill")) \(warning)") : Text(AskMode.unrestricted.detail))
                    .accessibilityLabel(unrestricted ? warning : AskMode.unrestricted.detail)
                    .font(DS.Font.caption).foregroundStyle(unrestricted ? DS.warn : DS.secondary)
                    .lineLimit(2, reservesSpace: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(unrestricted ? "Turn off" : "Turn on…") {
                if unrestricted { AskMode.turnOffUnrestricted() } else { confirming = true }
            }
            .buttonStyle(.glideSecondary(minWidth: 88))
            .accessibilityLabel(unrestricted ? "Turn off Unrestricted" : "Turn on Unrestricted")
        }
    }

    private func row(_ mode: AskMode) -> some View {
        let on = AskMode.of(askBeforeSending: askBeforeSending, ultraFree: ultraFree, unrestricted: unrestricted) == mode
        // The info button stands beside the row's own button: one inside the other could not be pressed.
        return HStack(spacing: DS.Space.s) {
            Button { mode.use() } label: {
                HStack(spacing: DS.Space.m) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 14))
                        .foregroundStyle(on ? theme.ink : DS.secondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: DS.Space.xxs) {
                        Text(mode == .balanced ? "\(mode.title) (recommended)" : mode.title).font(DS.Font.body).foregroundStyle(DS.text)
                        Text(mode.detail).font(DS.Font.caption).foregroundStyle(DS.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, DS.Space.s)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
            InfoButton(title: mode.title, text: mode.more)
        }
        .padding(.horizontal, DS.Space.m)
        .frame(minHeight: DS.Size.row)
    }
}

struct NeverTouchSection: View {
    @State private var apps: [String: String]
    /// Protected though they are not on this Mac: kept in the list, not shown.
    @State private var absent: Set<String>
    private let save: ([String: String]) -> Void

    init(apps: [String: String] = NeverTouch.apps, save: @escaping ([String: String]) -> Void = { NeverTouch.apps = $0 }) {
        _apps = State(initialValue: apps)
        _absent = State(initialValue: Set(apps.keys.filter { NeverTouch.isAbsent($0) }))
        self.save = save
    }

    var body: some View {
        let shown = apps.filter { !absent.contains($0.key) }
        SettingsCard("Apps Glide must never touch", footer: "Glide won't click, type in or read these apps."
            + (shown.isEmpty ? "" : " Password managers are on this list from the start. Remove one to let Glide use it.")) {
            ForEach(shown.sorted { $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }, id: \.key) { bundle, name in
                AppRow(bundle: bundle, name: name) {
                    RowIconButton("xmark.circle.fill", "Let Glide use \(name) again") {
                        apps[bundle] = nil
                        save(apps)
                    }
                }
                CardDivider()
            }
            SettingsRow(!shown.isEmpty ? "Add another app" : apps.isEmpty ? "No apps yet" : "None of the protected apps are on this Mac", detail: "For example, your banking app.",
                        more: "Glide won't click, type in or read these apps, and leaves their windows out of every picture it takes, so it never sees them. If one is in front, Glide stops and says so. Voice typing still types what you say into them.") {
                Button("Add app…") {
                    let picked = AppChooser.choose("Choose the apps Glide must never touch.", several: true)
                    guard !picked.isEmpty else { return }
                    let refused = picked.filter { !NeverTouch.add(appAt: $0, to: &apps) }
                    save(apps)
                    for url in refused { AppChooser.couldNotAdd(url) }
                }
            }
        }
    }
}

// MARK: - Voice

private struct VoiceSettings: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var connections = Connections.shared
    @State private var words = Prefs.personalWords
    @State private var microphones: [(uid: String, name: String)] = []
    @State private var voices: [Speaker.Voice] = []
    @State private var onDevice = true
    @State private var hasAudio = false
    @State private var deletingAudio = false
    @State private var purgeFailed = false
    @State private var confirming = false

    var body: some View {
        SettingsPage {
            SettingsCard {
                Toggle(isOn: model.binding({ Prefs.handsFree }, { [model] on in model.setHandsFree(on) })) {
                    SettingsLabel("Hands-free", detail: VoicePrefs.handsFreeNeedsName ? "Talk without holding a key. Say \"Glide\", then what you want."
                                    : "Just talk. Glide acts when you speak to it and ignores the rest.",
                                  more: (VoicePrefs.handsFreeNeedsName ? "Say \"Glide\", then what you want." : "Just talk. Glide acts when you speak to it and ignores the rest.")
                                    + " Say \"that's all Glide\" to turn it off. Audio stays on your Mac. What it hears goes as text to the AI picked in Settings > AI, which decides if you meant Glide. With \"Only when I say Glide\" on, what you say without its name is not sent, apart from replies to Glide.")
                }
                CardDivider()
                Toggle(isOn: model.binding({ VoicePrefs.handsFreeNeedsName }, { VoicePrefs.handsFreeNeedsName = $0 }, while: Prefs.handsFree)) {
                    SettingsLabel("Only when I say \"Glide\"", detail: "Hands-free ignores anything without its name. \"Stop\" always works.")
                }
                .disabled(!Prefs.handsFree)
            }
            .settingsSection(.handsFree, model)
            microphone.settingsSection(.microphone, model)
            SettingsCard("Voice typing") {
                Toggle(isOn: model.binding({ Prefs.dictationCleanup }, { Prefs.dictationCleanup = $0 })) {
                    SettingsLabel("Clean up what I say", detail: cleansUp ? "Removes \"um\" and fixes punctuation before typing." : "Works only with Claude or a custom server.",
                                  more: "Removes \"um\" and fixes punctuation before typing. Takes a second or two longer and uses your AI account.")
                }
                CardDivider()
                SettingsRow("Write Hindi in", detail: "For what you say in Hindi while voice typing.",
                            more: "Roman letters: kal milte hain. Hindi script: कल मिलते हैं. Your AI changes Hindi script into Roman letters, which can take a second or two.") {
                    Picker("Write Hindi in", selection: model.binding({ VoicePrefs.hindiInRoman }, { VoicePrefs.hindiInRoman = $0 })) {
                        Text("Roman letters").tag(true)
                        Text("Hindi script").tag(false)
                    }
                    .menuWidth()
                }
            }
            .settingsSection(.typing, model)
            replies.settingsSection(.replies, model)
            SettingsCard("Language") {
                SettingsRow("I speak", detail: onDevice ? "Turned into text on this Mac." : "What you say while holding the shortcut is sent to Apple.",
                            more: languageNote) {
                    Picker("I speak", selection: model.binding({ Prefs.language }, { Prefs.language = $0 })) {
                        ForEach(Self.languages, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .menuWidth()
                }
            }
            .task(id: Prefs.language) { onDevice = SFSpeechRecognizer(locale: Locale(identifier: Prefs.language))?.supportsOnDeviceRecognition == true }
            .settingsSection(.language, model)
            SpeechModelSections(store: .shared).settingsSection(.speechModels, model)
            PersonalWordsSection(text: $words)
                .onChange(of: words) { _, new in Prefs.personalWords = new }
                .settingsSection(.words, model)
            troubleshooting.settingsSection(.troubleshooting, model)
        }
    }

    private var languageNote: String {
        let place = onDevice ? "Used to turn your voice into text, on this Mac."
            : "Used to turn your voice into text. This Mac can't do that for this language by itself, so what you say while holding the shortcut is sent to Apple."
        return place + " Quick commands such as \"scroll down\" work in English and Hindi. In other languages your AI handles them, which takes a little longer."
    }

    /// Codex and Antigravity can't clean up voice typing.
    private var cleansUp: Bool { [.claude, .custom].contains(connections.chosen?.provider ?? .claude) }

    private var microphone: some View {
        SettingsCard {
            SettingsRow("Microphone", detail: "Used for everything you say to Glide.",
                        more: "Automatic uses the microphone your Mac uses. With AirPods or other Bluetooth headphones it uses the Mac's own one, so their sound stays good.") {
                Picker("Microphone", selection: model.binding({ VoicePrefs.microphoneUID }, { [model] uid in
                    VoicePrefs.microphoneUID = uid
                    model.microphoneChanged()
                })) {
                    Text("Automatic").tag("")
                    ForEach(microphones, id: \.uid) { Text($0.name).tag($0.uid) }
                    if !VoicePrefs.microphoneUID.isEmpty, !microphones.contains(where: { $0.uid == VoicePrefs.microphoneUID }) {
                        Text("Not plugged in").tag(VoicePrefs.microphoneUID)
                    }
                }
                .menuWidth()
            }
        }
        // Again after coming back to Glide: one may have been plugged in meanwhile.
        .task { await listMicrophones() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await listMicrophones() } }
    }

    private func listMicrophones() async {
        microphones = await Task.detached { AudioRoute.inputs().map { (uid: $0.uid, name: $0.name) } }.value
    }

    /// The Mac voices for the language the user speaks, without the joke and robot ones.
    static func voices(for language: String, in all: [Speaker.Voice]) -> [Speaker.Voice] {
        func base(_ id: String) -> String { String(id.prefix { $0 != "-" && $0 != "_" }).lowercased() }
        return all.filter { base($0.language) == base(language) && !$0.novelty && !$0.robotic }
            .sorted { ($0.quality, $1.name) > ($1.quality, $0.name) }
    }

    private static func title(_ voice: Speaker.Voice) -> String {
        let region = voice.language.split(separator: "-").last.flatMap { Locale.current.localizedString(forRegionCode: String($0)) }
        return voice.name + (region.map { ", \($0)" } ?? "")
    }

    private var voice: some View {
        let shown = Self.voices(for: Prefs.language, in: voices)
        return Group {
            SettingsRow("Mac voice", detail: "Reads Glide's answers to you.",
                        more: "Used when Text to speech below is set to the Mac voice. Add better ones in System Settings > Accessibility > Read & Speak. A reply in another language uses a voice for that language.") {
                Picker("Mac voice", selection: model.binding({ VoicePrefs.replyVoice }, { VoicePrefs.replyVoice = $0 })) {
                    Text("Automatic").tag("")
                    ForEach(shown, id: \.id) { Text(Self.title($0)).tag($0.id) }
                    if !VoicePrefs.replyVoice.isEmpty, !shown.contains(where: { $0.id == VoicePrefs.replyVoice }) {
                        Text(voices.first { $0.id == VoicePrefs.replyVoice }.map(Self.title) ?? "Not on this Mac").tag(VoicePrefs.replyVoice)
                    }
                }
                .menuWidth()
                .disabled(!Prefs.speakReplies)
            }
            CardDivider()
            SettingsRow("Speed") {
                Picker("Speed", selection: model.binding({ VoicePrefs.replyRate }, { VoicePrefs.replyRate = $0 })) {
                    Text("Slower").tag(0.8)
                    Text("Normal").tag(1.0)
                    Text("Faster").tag(1.2)
                    Text("Fastest").tag(1.4)
                }
                .menuWidth()
                .disabled(!Prefs.speakReplies)
            }
        }
    }

    private var replies: some View {
        SettingsCard("Replies") {
            Toggle(isOn: model.binding({ Prefs.speakReplies }, { Prefs.speakReplies = $0 })) {
                SettingsLabel("Answer out loud", detail: "Press the Ask Glide key to cut it short.",
                              more: "When you ask by voice and Glide has an answer or a question for you. Press the Ask Glide key to cut it short.")
            }
            CardDivider()
            SettingsRow("How much Glide says out loud", detail: "The full answer always stays on screen.",
                        more: "The full answer always stays on screen. A question for you is always read out.") {
                Picker("How much Glide says out loud", selection: model.binding({ Prefs.spokenSentences }, { Prefs.spokenSentences = $0 })) {
                    Text("1 sentence").tag(1)
                    Text("2 sentences").tag(2)
                    Text("4 sentences").tag(4)
                    Text("Everything").tag(0)
                }
                .menuWidth()
                .disabled(!Prefs.speakReplies)
            }
            CardDivider()
            voice
        }
        .task { voices = await Task.detached { Speaker.installedVoices() }.value }
    }

    private var troubleshooting: some View {
        SettingsCard("Troubleshooting") {
            SettingsRow("Glide doesn't hear me", detail: "Try to talk to Glide, then copy this for whoever is helping.",
                        more: "Try to talk to Glide, then copy this and send it to whoever is helping. It says what your microphone did, not what you said.") {
                CopyButton("Copy voice report") { VoiceLog.copyReport() }
            }
            CardDivider()
            SettingsRow("Audio Glide understood", detail: "It stays on this Mac.",
                        more: "If Glide can't understand what you said, the audio is saved for 24 hours so you never have to repeat it. Audio that worked is deleted as chosen here. It stays on this Mac.") {
                Picker("Audio Glide understood", selection: model.binding({ Prefs.audioBackupKeep }, { Prefs.audioBackupKeep = $0 })) {
                    Text("Delete it right away").tag(AudioBackupKeep.off)
                    Text("Keep it 5 minutes").tag(AudioBackupKeep.fiveMinutes)
                    Text("Keep it 1 hour").tag(AudioBackupKeep.hour)
                }
                .menuWidth()
            }
            CardDivider()
            SettingsRow("Saved audio", detail: !hasAudio ? "Nothing is saved right now."
                : purgeFailed ? "Glide couldn't delete it all. Reopen Glide, then try again." : "Remove every saved recording from this Mac.") {
                BusyButton("Delete now", busy: deletingAudio) { confirming = true }
                    .buttonStyle(.glideSecondary(minWidth: 96))
                    .disabled(!hasAudio)
            }
        }
        // Not on the main thread: the store waits for a recording that is being written.
        .task(id: model.tick) { hasAudio = await Task.detached { AudioBackup.shared.latest() != nil }.value }
        .confirmationDialog("Delete every saved recording?", isPresented: $confirming) {
            Button("Delete", role: .destructive) {
                deletingAudio = true
                Task {
                    purgeFailed = await Task.detached {
                        AudioBackup.shared.purge()
                        return AudioBackup.shared.latest() != nil
                    }.value
                    deletingAudio = false
                    model.tick += 1
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Anything Glide couldn't understand can then no longer be tried again.")
        }
    }

    private static let languages: [(id: String, name: String)] = SFSpeechRecognizer.supportedLocales()
        .map { locale in
            let id = locale.identifier.replacingOccurrences(of: "_", with: "-")
            return (id, Locale.current.localizedString(forIdentifier: id) ?? id)
        }
        .sorted { $0.name < $1.name }
}

struct PersonalWordsSection: View {
    @Binding var text: String

    var body: some View {
        SettingsCard("Words to know") {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                GlideTextBox("Words to know", text: $text, height: 76)
                Text("One word or name per line, up to 100.")
                HStack(spacing: DS.Space.xs) {
                    // Verbatim, or the address becomes a link.
                    Text(verbatim: "Type something else for what I say: my mail => sam@example.com")
                    InfoButton(title: "Type something else for what I say",
                               text: "Add a line with what you say, then =>, then what Glide types instead. It works in voice typing.")
                }
            }
            .font(DS.Font.caption).foregroundStyle(DS.secondary)
            .padding(DS.Space.m)
        }
    }
}

struct SpeechModelSections: View {
    @ObservedObject var store: SpeechModelStore
    @State private var deleting: SpeechModel?
    /// Cancel was pressed and the download has not ended yet, which can take a while.
    @State private var cancelling: Set<SpeechModel> = []
    @AppStorage(Theme.key) private var theme = Theme.standard

    var body: some View {
        SettingsPage {
            card("Speech to text", SpeechModel.listening,
                 footer: "Used for everything you say: asking Glide, hands-free and voice typing. If a model isn't ready, Glide uses the built-in one.")
            card("Text to speech", SpeechModel.speaking, footer: "The voice Glide answers in. Models are downloaded once and run on this Mac.")
        }
        .onChange(of: store.states) { _, states in cancelling = cancelling.filter { Self.isBusy(states[$0]) } }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { model in
            Button("Delete\(model.megabytes.map { " (\($0) MB)" } ?? "")", role: .destructive) { store.delete(model) }
            Button("Cancel", role: .cancel) {}
        } message: { model in
            Text("You can download it again later.\(isSelected(model) ? " Glide will use the one built into macOS." : "")")
        }
    }

    private func card(_ title: String, _ models: [SpeechModel], footer: String) -> some View {
        SettingsCard(title, footer: footer) {
            ForEach(models) { model in
                if model != models.first { CardDivider() }
                row(model)
            }
        }
    }

    private static func isBusy(_ state: SpeechModelStore.State?) -> Bool {
        if case .downloading = state { return true }
        return state == .preparing
    }

    private func isSelected(_ model: SpeechModel) -> Bool {
        store.selected == model || store.selectedVoice == model
    }

    private func row(_ model: SpeechModel) -> some View {
        let state = store.state(model)
        return HStack(spacing: DS.Space.m) {
            Image(systemName: isSelected(model) ? "checkmark.circle.fill" : "circle").font(.system(size: 14))
                .foregroundStyle(isSelected(model) ? theme.ink : DS.secondary)
                .opacity(state == .installed ? 1 : 0.35)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                HStack(spacing: DS.Space.s) {
                    Text(model.name).font(DS.Font.body).foregroundStyle(DS.text)
                    if let mb = model.megabytes { Text("\(mb) MB").font(DS.Font.caption).foregroundStyle(DS.secondary) }
                }
                Text(detail(model, state))
                    .font(DS.Font.caption)
                    .foregroundStyle(isFailure(state) ? DS.error : DS.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .help(detail(model, state))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            controls(model, state).frame(width: 128, alignment: .trailing)
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
    }

    private func isFailure(_ state: SpeechModelStore.State) -> Bool {
        if case .failed = state { return true }
        return false
    }

    private func detail(_ model: SpeechModel, _ state: SpeechModelStore.State) -> String {
        if cancelling.contains(model) { return "Cancelling…" }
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
            working(model, fraction: fraction)
        case .preparing:
            working(model, fraction: 0)
        case .installed:
            HStack(spacing: DS.Space.xs) {
                Button(isSelected(model) ? "In use" : "Use") { store.select(model) }.disabled(isSelected(model))
                if !model.builtIn { RowIconButton("trash", "Delete \(model.name)") { deleting = model } }
            }
        }
    }

    private func working(_ model: SpeechModel, fraction: Double) -> some View {
        HStack(spacing: DS.Space.s) {
            // Not every model reports progress; a bar stuck at zero looks broken.
            if fraction > 0 {
                ProgressView(value: fraction).controlSize(.small)
            } else {
                ProgressView().controlSize(.small)
            }
            RowIconButton("xmark.circle.fill", "Cancel \(model.name)") {
                cancelling.insert(model)
                store.cancel(model)
            }
            .disabled(cancelling.contains(model))
        }
    }
}

// MARK: - Displays

struct DisplaysSettings: View {
    @State private var prefs = DisplayPrefs.saved
    @State private var infos = Self.connected()

    private var screens: [GlideScreen] { Displays.arrange(infos, prefs) }

    var body: some View {
        SettingsPage {
            SettingsCard {
                SettingsRow("Glide works on", detail: prefs.onlyCurrent
                    ? "Glide sees and controls only the display your pointer is on."
                    : "Glide knows what is open on each display and goes to the right one by itself.", detailLines: 2) {
                    Picker("Glide works on", selection: $prefs.onlyCurrent) {
                        Text("All my displays").tag(false)
                        Text("Only the one I'm using").tag(true)
                    }
                    .menuWidth()
                }
                if screens.count > 1 {
                    CardDivider()
                    choice("Main display", $prefs.main)
                    if screens.count > 2 {
                        CardDivider()
                        choice("Second display", $prefs.secondary)
                    }
                }
            }
            SettingsCard(screens.count == 1 ? "One display connected" : "\(screens.count) displays connected",
                         footer: "Type in a name to change it. Switch a display off to keep Glide away from it.") {
                ForEach(screens, id: \.info.uuid) { screen in
                    if screen.info.uuid != screens.first?.info.uuid { CardDivider() }
                    LabeledContent {
                        Toggle("Glide can use \(screen.name)", isOn: allowed(screen))
                            .labeledContentStyle(ControlOnly())
                            .disabled(screen.allowed && screens.filter(\.allowed).count == 1)
                            .help("Glide can use this display")
                    } label: {
                        VStack(alignment: .leading, spacing: DS.Space.xs) {
                            GlideField("Name", text: name(screen), prompt: screen.info.systemName, promptIsValue: true).frame(maxWidth: 240)
                            if let detail = detail(screen) {
                                Text(detail).font(DS.Font.caption).foregroundStyle(DS.secondary)
                            }
                        }
                        .padding(.vertical, DS.Space.xs)
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in infos = Self.connected() }
        .onChange(of: prefs) { _, new in DisplayPrefs.saved = new }
    }

    /// A themed switch draws its label beside it; here the row already has one.
    private struct ControlOnly: LabeledContentStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.content }
    }

    /// At once, so the first frame already has every row.
    private static func connected() -> [DisplayInfo] {
        NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { Displays.info($0, name: screen.localizedName) }
        }
    }

    private func choice(_ title: String, _ value: Binding<String?>) -> some View {
        // A choice for a display that is unplugged shows as Automatic, and comes back when it does.
        let shown = Binding<String?>(
            get: { infos.contains { $0.uuid == value.wrappedValue } ? value.wrappedValue : nil },
            set: { value.wrappedValue = $0 })
        return SettingsRow(title) {
            Picker(title, selection: shown) {
                Text("Automatic").tag(String?.none)
                ForEach(screens, id: \.info.uuid) { Text($0.name).tag(String?.some($0.info.uuid)) }
            }
            .menuWidth()
        }
    }

    private func detail(_ screen: GlideScreen) -> String? {
        let role = screens.count == 1 ? nil : screen.number == 1 ? "Main display" : screen.number == 2 ? "Second display" : nil
        let position = screen.position.replacingOccurrences(of: "main", with: "the main one")
        let place = position.isEmpty ? nil : role == nil ? position.prefix(1).uppercased() + position.dropFirst() : position
        let text = [role, place].compactMap { $0 }.joined(separator: ", ")
        if !screen.allowed { return (text.isEmpty ? "" : text + ". ") + "Glide won't look at or touch this one" }
        return text.isEmpty ? nil : text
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

// MARK: - Permissions

private struct PermissionSettings: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var health: HealthCheck
    @ObservedObject private var speech = SpeechModelStore.shared

    var body: some View {
        SettingsPage {
            SettingsCard {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    // Hands-free always listens through Apple's recogniser, so trying it once shows these too.
                    let shown = Permission.shown(builtInVoice: speech.selected == .apple || UserDefaults.standard.object(forKey: "handsFree") != nil)
                    VStack(spacing: 0) {
                        ForEach(shown) { p in
                            row(p)
                            if p.id != shown.last?.id { CardDivider() }
                        }
                    }
                }
            }
            .settingsSection(.permissions, model)
            HealthCheckSection(health: health)
                .task(id: model.checkNow) {
                    guard model.checkNow > model.checkedNow else { return }
                    model.checkedNow = model.checkNow
                    await health.run()
                }
                .settingsSection(.health, model)
        }
    }

    private func row(_ p: Permission) -> some View {
        let granted = p.granted()
        let asked = Prefs.permissionAskedAt(p.title)
        let stuck = p.tccService != nil && Permission.mayBeStuck(askedAt: asked, granted: granted)
        let note = granted ? p.why : p.note(asked: asked != nil, stuck: stuck)
        return HStack(spacing: DS.Space.m) {
            Image(systemName: p.icon).font(.system(size: 14)).foregroundStyle(DS.secondary)
                .frame(width: 20, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(p.title).font(DS.Font.body).foregroundStyle(DS.text)
                Text(note).font(DS.Font.caption).foregroundStyle(DS.secondary)
                    .lineLimit(3)
                    .help(note)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: DS.Space.s) {
                if granted {
                    StatusChip(.ok, p.grantedLabel, width: 88)
                } else {
                    if stuck, p.worksAfterReopening {
                        Button("Reopen Glide") { Updater.reopen(Bundle.main.bundleURL) }
                    } else {
                        Button("Allow", action: p.ask).buttonStyle(GlideButtonStyle(primary: p.required)).accessibilityLabel("Allow \(p.title)")
                    }
                    if stuck { help(p) }
                }
            }
            .frame(width: stuck ? 184 : 92, alignment: .trailing)
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.m)
    }

    private func help(_ p: Permission) -> some View {
        Menu("Help") {
            if p.worksAfterReopening { Button("Allow", action: p.ask) }
            Button("Reset", action: p.reset)
            if Bundle.main.bundleURL.pathExtension == "app" { Button("Show Glide in Finder", action: p.showInFinder) }
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Help with \(p.title)")
    }
}

// MARK: - Activity

/// One line of the journal.
struct TaskRecord: Decodable, Identifiable, Sendable {
    struct Step: Decodable, Sendable {
        let action: String
        let ok: Bool
        let ms: Int
        var note: String?
    }
    /// The journal keeps only this many letters of a request.
    static let kept = 600

    let at: String
    let request: String
    let outcome: String
    var seconds: Int?
    var said: String?
    var actions: [Step]?
    var tokens: Int?
    /// Not its place in the list, which changes with every new task.
    var id: String { "\(at)|\(request)" }

    /// The request without the mark of how it arrived.
    var words: String { spokenText(request, limit: .max) }

    /// What asking again sends, or nil when the journal holds only a part. Overheard speech stays marked, so it gets no more trust.
    var again: String? {
        guard request.count < Self.kept, !words.isEmpty else { return nil }
        return request.hasPrefix("(heard hands-free)") ? request : words
    }

    static func recent(in folder: URL = Journal.home) -> [TaskRecord] {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("journal.jsonl"), encoding: .utf8) else { return [] }
        var seen = Set<String>()
        return text.split(separator: "\n").suffix(60).reversed()
            .compactMap { try? JSONDecoder().decode(TaskRecord.self, from: Data($0.utf8)) }
            .filter { seen.insert($0.id).inserted }
    }
}

struct ActivitySettings: View {
    private struct Loaded: @unchecked Sendable {
        let today: Usage.Summary, all: Usage.Summary
        let tasks: [TaskRecord]
    }

    @ObservedObject var model: SettingsModel
    let sheets: TaskSheets
    /// Nil until the files are read, off the main thread. Kept on screen while they are read again.
    @State private var loaded: Loaded?

    var body: some View {
        SettingsPage {
            usage.settingsSection(.usage, model)
            requests.settingsSection(.requests, model)
        }
        .task(id: model.tick) {
            loaded = await Task.detached(priority: .userInitiated) {
                let spent = Usage.summaries(sinceToday: Calendar.current.startOfDay(for: Date()))
                return Loaded(today: spent.today, all: spent.all, tasks: TaskRecord.recent())
            }.value
        }
    }

    // MARK: Usage

    /// Antigravity and custom servers report no price, so their rows show none.
    private static func money(_ spend: (tokens: Tokens, dollars: Double?)?) -> String {
        spend.map { $0.dollars.map(Usage.dollars) ?? "Unpriced" } ?? Usage.dollars(0)
    }

    /// Unpriced when something was used and none of it has a price: "$0.00" would say it was free.
    static func total(_ summary: Usage.Summary) -> String {
        let used = summary.values.filter { $0.tokens.total > 0 }
        if !used.isEmpty, used.allSatisfy({ $0.dollars == nil }) { return "Unpriced" }
        return Usage.dollars(summary.values.reduce(0) { $0 + ($1.dollars ?? 0) })
    }

    private var usage: some View {
        let rows = [("Your requests", "task"), ("Hands-free listening", "hands-free"), ("Voice typing cleanup", "dictation"), ("Learning from tasks", "self-improve")]
        return SettingsCard("What Glide has used", footer: "An estimate, not a bill. A Claude subscription is not charged per use.") {
            HStack(spacing: 0) {
                Spacer()
                Group {
                    Text("Today")
                    Text("In total")
                }
                .frame(width: 104, alignment: .trailing)
            }
            .font(DS.Font.caption.weight(.medium)).foregroundStyle(DS.secondary)
            .padding(.horizontal, DS.Space.m)
            .frame(height: 28)
            ForEach(rows, id: \.1) { name, source in
                CardDivider()
                SettingsRow(name) {
                    HStack(spacing: 0) {
                        amount(loaded.map { ($0.today[source]) })
                        amount(loaded.map { ($0.all[source]) })
                    }
                }
            }
            CardDivider()
            SettingsRow("All of Glide", more: "Worked out from Claude's published API prices, for what Glide itself uses on this Mac. A token is a small piece of text. Most tokens are cached, which cost far less. With an API key, the real bill comes from your provider.") {
                HStack(spacing: 0) {
                    Group {
                        Text(loaded.map { Self.total($0.today) } ?? "–")
                        Text(loaded.map { Self.total($0.all) } ?? "–")
                    }
                    .font(DS.Font.label.weight(.semibold)).monospacedDigit()
                    .frame(width: 104, alignment: .trailing)
                }
            }
        }
    }

    /// The outer nil is "not read yet", which takes the same room.
    private func amount(_ spend: (tokens: Tokens, dollars: Double?)??) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(spend.map(Self.money) ?? "–").font(DS.Font.label).foregroundStyle(DS.text)
            Text(spend.map { "\(Usage.short($0?.tokens.total ?? 0)) tokens" } ?? "–").font(DS.Font.caption).foregroundStyle(DS.secondary)
        }
        .monospacedDigit().lineLimit(1)
        .frame(width: 104, alignment: .trailing)
    }

    // MARK: Requests

    private var requests: some View {
        SettingsCard("Recent requests") {
            if let tasks = loaded?.tasks {
                ForEach(tasks) { task in
                    request(task)
                    CardDivider()
                }
                if tasks.isEmpty {
                    Text("Nothing yet. Each thing you ask Glide to do will appear here, with every step it took and whether it worked.")
                        .font(DS.Font.label).foregroundStyle(DS.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(DS.Space.m)
                    CardDivider()
                }
            }
            SettingsRow("Your activity", detail: "Recent requests and token counts, kept on this Mac.") {
                Button("Delete activity…", role: .destructive, action: deleteActivity)
            }
        }
    }

    private func request(_ task: TaskRecord) -> some View {
        let steps = task.actions ?? []
        let failures = steps.filter { !$0.ok }.count
        let mark: (symbol: String, colour: Color) = task.outcome != "finished" ? ("xmark.circle.fill", DS.error)
            : failures > 0 ? ("exclamationmark.triangle.fill", DS.warn) : ("checkmark.circle.fill", DS.ok)
        return ExpandingRow {
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(task.words).font(DS.Font.body).foregroundStyle(DS.text).lineLimit(2).multilineTextAlignment(.leading)
                HStack(spacing: DS.Space.xs) {
                    Image(systemName: mark.symbol).font(.system(size: 10)).foregroundStyle(mark.colour)
                    Text([Self.when(task.at), task.outcome, "\(task.seconds ?? 0)s",
                          task.tokens.map { "\(Usage.short($0)) tokens" },
                          failures > 0 ? "\(failures) failed step\(failures == 1 ? "" : "s")" : nil]
                        .compactMap { $0 }.joined(separator: ", "))
                        .lineLimit(1)
                }
                .font(DS.Font.caption).foregroundStyle(DS.secondary)
            }
        } content: {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(task.words).foregroundStyle(DS.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                buttons(task)
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                        Image(systemName: step.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(step.ok ? DS.ok : DS.error)
                            .accessibilityLabel(step.ok ? "Worked" : "Failed")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(step.action).foregroundStyle(DS.text)
                            if let note = step.note { Text(note).font(DS.Font.caption).foregroundStyle(DS.secondary) }
                        }
                        Spacer(minLength: DS.Space.s)
                        Text(String(format: "%.1fs", Double(step.ms) / 1000)).font(DS.Font.caption).monospacedDigit().foregroundStyle(DS.secondary)
                    }
                }
                if let said = task.said, !said.isEmpty {
                    Text(said).font(DS.Font.caption).foregroundStyle(DS.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(DS.Font.label)
        }
    }

    private func buttons(_ task: TaskRecord) -> some View {
        let cut = task.again == nil ? "This request was too long to keep in full" : nil
        let blocked = cut ?? model.askAgainBlocked()
        return HStack(spacing: DS.Space.s) {
            CopyButton("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(task.words, forType: .string)
            }
            if let askAgain = model.askAgain {
                Button("Ask again") { task.again.map(askAgain) }
                    .disabled(blocked != nil)
                    .help(blocked ?? "Glide does it again, with the same checks as when you type it")
            }
            Button("Save as task…") { sheets.editing = .init(request: task.words) }
                .disabled(cut != nil)
                .help(cut ?? "Keep it as a task you can run by name")
        }
    }

    private static func when(_ iso: String) -> String {
        guard let date = ISO8601DateFormatter().date(from: iso) else { return iso }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func deleteActivity() {
        let alert = NSAlert()
        alert.messageText = "Delete your activity?"
        alert.informativeText = "This removes your recent requests, your past chats, the files you attached and the token counts from this Mac. You can't undo this. What Glide has learned is kept."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        if Journal.deleteActivity() {
            model.activityDeleted()
        } else {
            let failed = NSAlert()
            failed.messageText = "Glide couldn't delete your activity"
            failed.informativeText = "It may be reviewing your tasks right now. Try again in a few minutes."
            failed.runModal()
        }
        model.tick += 1
    }
}

// MARK: - Learning

private struct LearningSettings: View {
    private struct HistoryEntry: Decodable, Sendable {
        let date: String
        var tasks: Int?
        var code: String?
        var summary: String?
        /// The folder with the code from before a fix. Undoing the fix removes it.
        var backup: String?

        var canUndo: Bool {
            guard code == "fixed", let backup, !backup.isEmpty else { return false }
            return FileManager.default.fileExists(atPath: Journal.home.appendingPathComponent("improve/backups/\(backup)").path)
        }
    }

    private struct Loaded: Sendable {
        var lessons = "", notes = ""
        var history: [HistoryEntry] = []
        var canUndo = false

        static func read() -> Loaded {
            let data = try? Data(contentsOf: Journal.home.appendingPathComponent("improve/history.json"))
            let history = data.flatMap { try? JSONDecoder().decode([HistoryEntry].self, from: $0) } ?? []
            return Loaded(lessons: Prefs.lessons, notes: Playbook().text, history: history, canUndo: history.contains(where: \.canUndo))
        }
    }

    @ObservedObject var model: SettingsModel
    @State private var loaded = Loaded()
    @State private var forgetting = false
    @State private var forgetFailed = false
    @State private var undoing = false

    var body: some View {
        SettingsPage {
            learn.settingsSection(.learning, model)
            SettingsCard("What it has learned") {
                if loaded.lessons.isEmpty {
                    note("Nothing yet. Lessons appear here after Glide has made a mistake and reviewed it.", quiet: true)
                } else {
                    notes(loaded.lessons)
                }
            }
            if !loaded.notes.isEmpty {
                SettingsCard("Ways it has figured out") {
                    notes(loaded.notes)
                    CardDivider()
                    SettingsRow("Start over", detail: "Glide works these out again as it needs them.") {
                        Button("Forget these", role: .destructive) { forgetting = true }
                    }
                }
                .confirmationDialog("Forget the ways Glide has figured out?", isPresented: $forgetting) {
                    Button("Forget these", role: .destructive) {
                        do {
                            try FileManager.default.removeItem(at: Playbook().url)
                        } catch {
                            VoiceLog.add("Could not remove the playbook: \(error.localizedDescription)")
                            forgetFailed = true
                        }
                        model.tick += 1
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("You can't undo this.")
                }
                .alert("Glide couldn't forget these", isPresented: $forgetFailed) {} message: {
                    Text("Its file couldn't be removed from this Mac. Reopen Glide, then try again.")
                }
            }
            if !loaded.history.isEmpty { reviews }
        }
        .task(id: model.tick) { loaded = await Task.detached { Loaded.read() }.value }
    }

    private func note(_ text: String, quiet: Bool) -> some View {
        Text(text).font(DS.Font.label).lineSpacing(2).foregroundStyle(quiet ? DS.secondary : DS.text).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(DS.Space.m)
    }

    /// Each "- " line of a saved list as a row of its own.
    private func notes(_ list: String) -> some View {
        let lines = list.split(whereSeparator: \.isNewline).map { String($0.hasPrefix("- ") ? $0.dropFirst(2) : $0) }
        return ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
            if index > 0 { CardDivider() }
            note(line, quiet: false)
        }
    }

    private var learn: some View {
        SettingsCard {
            Toggle(isOn: model.binding({ Prefs.selfImprove }, { Prefs.selfImprove = $0 })) {
                SettingsLabel("Learn from my tasks", detail: "Once a day Glide reviews what went wrong and writes itself lessons.",
                              more: "Once a day Glide reviews what went wrong or what you had to correct, and writes itself lessons.")
            }
            CardDivider()
            Toggle(isOn: model.binding({ Prefs.selfImproveCode }, { Prefs.selfImproveCode = $0 }, while: Prefs.selfImprove)) {
                SettingsLabel("Let Glide repair itself", detail: "A repair is installed only after it passes Glide's checks.",
                              more: "Glide changes its own code to fix a mistake. The change is installed only if it builds, passes Glide's tests and passes a safety review.")
            }
            .disabled(!Prefs.selfImprove)
            CardDivider()
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let running = model.isImproving()
                SettingsRow("Review today's tasks", detail: running ? "This can take a few minutes. You can keep using Glide." : "It also runs by itself every day.") {
                    BusyButton("Review now", busy: running) { model.improve([]) }.disabled(!Prefs.selfImprove)
                }
            }
        }
    }

    private var reviews: some View {
        SettingsCard("Recent reviews") {
            ForEach(Array(loaded.history.suffix(8).reversed().enumerated()), id: \.offset) { _, entry in
                SettingsRow(entry.date, detail: entry.summary.flatMap { $0.isEmpty ? nil : $0 }, detailLines: 4) {
                    Text(entry.code ?? "\(entry.tasks ?? 0) tasks reviewed").font(DS.Font.label).foregroundStyle(entry.code == "fixed" ? DS.ok : DS.secondary)
                }
                CardDivider()
            }
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                SettingsRow("Undo the last code fix", detail: "Puts back the code from before it.") {
                    Button("Undo") { undoing = true }.disabled(!loaded.canUndo || model.isImproving())
                }
            }
        }
        .confirmationDialog("Undo the last code fix?", isPresented: $undoing) {
            Button("Undo the fix", role: .destructive) { model.improve(["undo"]) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Glide goes back to the code from before that fix.")
        }
    }
}

// MARK: - Saved tasks

/// The editor and the remove question for saved tasks.
final class TaskSheets: ObservableObject {
    /// The sheet's subject; no task for a new one, which can start with a request.
    struct Editing: Identifiable {
        let id = UUID()
        var task: SavedTask?
        var request = ""
    }

    @Published var editing: Editing?
    @Published var removing: SavedTask?
    /// Why the last task could not be removed.
    @Published var failure: String?
}

/// Hung on the whole window: a row scrolled out of sight may not exist, and could show neither.
struct SavedTaskSheets: ViewModifier {
    let store: SavedTasks
    @ObservedObject var sheets: TaskSheets

    func body(content: Content) -> some View {
        content
            .sheet(item: $sheets.editing) {
                TaskEditor(store: store, original: $0.task, request: $0.request, height: TaskEditor.height(inside: NSApp.keyWindow)).toggleStyle(ThemedSwitch())
            }
            .confirmationDialog("Remove “\(sheets.removing?.name ?? "")”?",
                                isPresented: Binding(get: { sheets.removing != nil }, set: { if !$0 { sheets.removing = nil } })) {
                Button("Remove", role: .destructive) {
                    guard let task = sheets.removing, let why = store.remove(task) else { return }
                    // The alert can only open once this question has closed.
                    DispatchQueue.main.async { sheets.failure = why }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("The task is still there", isPresented: Binding(get: { sheets.failure != nil }, set: { if !$0 { sheets.failure = nil } })) {
                Button("OK") {}
            } message: {
                Text(sheets.failure ?? "")
            }
    }
}

struct SavedTasksSection: View {
    @ObservedObject var store: SavedTasks
    var run: (SavedTask) -> Void = { _ in }
    var sheets = TaskSheets()

    var body: some View {
        SettingsCard(footer: "Run one from the menu bar, or say \"run\" and its name.") {
            ForEach(store.all) { task in
                let changed = !store.locked && !store.isTrusted(task)
                // A request can be 50,000 characters; two lines never need more than this.
                SettingsRow(task.name, detail: changed ? "Changed outside Glide. Choose Edit to check it." : String(task.summary.prefix(300)), detailLines: 2) {
                    HStack(spacing: DS.Space.s) {
                        Button("Run") { run(task) }.buttonStyle(.glideSecondary(minWidth: 56))
                        Button("Edit") { sheets.editing = .init(task: task) }.buttonStyle(.glideSecondary(minWidth: 56))
                        RowIconButton("trash", "Remove \(task.name)") { sheets.removing = task }
                    }
                }
                CardDivider()
            }
            SettingsRow(store.all.isEmpty ? "No saved tasks yet" : "Add another task",
                        detail: "For example: open my calendar, then read me today's meetings.",
                        more: "Run one from the menu bar, or say \"run\" and its name. Command and Open steps run directly; what you ask Glide has the same checks as when you type it. You can also tell Glide what to automate, and it drafts the task for you to check.",
                        detailLines: 2) {
                Button("New task…") { sheets.editing = .init() }
            }
        }
    }
}

// MARK: - The window

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    let model = SettingsModel()
    private var window: NSWindow?
    var isVisible: Bool { window?.isVisible == true }

    func show(_ tab: SettingsTab, scrollTo section: String? = nil) {
        model.open(tab, section: section)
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
            w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            w.delegate = self
            w.makeSolid()
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        let opening = !isVisible
        window?.makeKeyAndOrderFront(nil)
        // Otherwise the search field takes the keyboard, as the first field in the window.
        if opening { DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(nil) } }
    }

    /// Chat docked to the side floats above other windows and would cover the right edge of this one.
    func windowDidBecomeKey(_ notification: Notification) { if Prefs.chatOnSide { window?.level = .floating } }

    /// The task editor is a sheet on this window and takes the keyboard from it; both stay above Chat meanwhile.
    func windowDidResignKey(_ notification: Notification) {
        if window?.attachedSheet == nil || !NSApp.isActive { window?.level = .normal }
    }

    /// Lets the view go, so its timers and checks end with the window. The model stays, and AppKit is done closing by then.
    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, !window.isVisible, !window.isMiniaturized else { return }
            window.contentView = nil
            self.window = nil
        }
    }
}
