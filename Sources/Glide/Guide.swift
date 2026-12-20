import AppKit
import SwiftUI

/// The first-run guide, one step at a time. The raw values are saved, so new steps go before `finish` only with care.
enum GuideStep: Int, CaseIterable, Comparable {
    case welcome, access, claude, firstTask, voiceTyping, finish

    static func < (a: GuideStep, b: GuideStep) -> Bool { a.rawValue < b.rawValue }

    /// Shown as "Step n of 5"; the welcome screen is not counted.
    var number: Int { rawValue }
    static let counted = GuideStep.allCases.count - 1
}

/// The decisions behind the guide, kept apart from the view so they can be tested.
enum Guide {
    /// Where the guide opens: the saved step, but never past the permissions while one is off,
    /// and straight to Claude for someone who already allowed everything.
    static func start(saved: GuideStep, permissionsReady: Bool) -> GuideStep {
        if !permissionsReady { return min(saved, .access) }
        return max(saved, .claude)
    }

    /// Whether the primary button works on this step. Optional steps have Skip for when it does not.
    static func canContinue(_ step: GuideStep, permissionsReady: Bool, claude: ClaudeStatus, otherAI: Bool,
                            triedTask: Bool, practiced: Bool) -> Bool {
        switch step {
        case .welcome, .finish: return true
        case .access: return permissionsReady
        case .claude: return otherAI || claude == .ready
        case .firstTask: return triedTask
        case .voiceTyping: return practiced
        }
    }

    /// Why the primary button is off, shown under it.
    static func blockedReason(_ step: GuideStep, claude: ClaudeStatus) -> String? {
        switch step {
        case .access: return "Allow all three to continue"
        case .claude: return claude == .checking ? "Checking your Claude account…" : "Connect Claude to continue"
        case .firstTask: return "Try it once to continue, or skip"
        case .voiceTyping: return "Try it once to continue, or skip"
        case .welcome, .finish: return nil
        }
    }

    /// For the menu's "Finish setup" card: nil once the guide is done.
    static func stepsLeft(done: Bool = Prefs.guideDone, saved: GuideStep = Prefs.guideStep,
                          permissionsReady: Bool = Permission.allGranted) -> Int? {
        guard !done else { return nil }
        let from = start(saved: saved, permissionsReady: permissionsReady)
        return GuideStep.allCases.filter { $0 >= from && $0 != .welcome }.count
    }

    static func opensAtLaunch(done: Bool = Prefs.guideDone, skipped: Bool = Prefs.guideSkipped) -> Bool {
        !done && !skipped
    }

    /// A request made since the guide opened ended with an answer, so the key works.
    static func triedTask(_ turns: [ChatLog.Turn], since before: Set<UUID>) -> Bool {
        turns.contains { turn in
            guard !before.contains(turn.id), turn.notice != true, case .replied = turn.outcome else { return false }
            return true
        }
    }
}

/// One-time tips after a task ends, each shown once.
enum Tips {
    static let esc = "Tip: press Esc to pause Glide while it works."
    static let chat = "All your tasks are in Chat. Open it from the menu bar."

    /// `finished` counts this task.
    static func next(spoken: Bool, finished: Int, shown: Set<String>) -> String? {
        if spoken, !shown.contains(esc) { return esc }
        if finished >= 3, !shown.contains(chat) { return chat }
        return nil
    }
}

@MainActor
final class GuideModel: ObservableObject {
    @Published var step: GuideStep {
        didSet { Prefs.guideStep = step }
    }
    @Published var claude = ClaudeStatus.checking
    @Published var practice = ""
    /// Everything was set up when the guide opened, so closing it counts as done.
    let startedReady: Bool
    /// Chat turns there before the guide opened; only a new one counts as the first task.
    let before: Set<UUID>
    /// Off only for screenshots, which set `claude` themselves.
    var watchesClaude = true

    var finish: @MainActor (_ done: Bool) -> Void = { _ in }
    var openChat: @MainActor () -> Void = {}
    var openAISettings: @MainActor () -> Void = {}
    var changeShortcut: @MainActor () -> Void = {}
    var askKeyTaken: @MainActor () -> Bool = { false }
    var isListening: @MainActor () -> Bool = { false }
    var turnOnVoiceTyping: @MainActor () -> Void = {}

    init(step: GuideStep, startedReady: Bool = false, before: Set<UUID> = []) {
        self.step = step
        self.startedReady = startedReady
        self.before = before
    }

    func next() {
        guard let following = GuideStep(rawValue: step.rawValue + 1) else { return finish(true) }
        step = following
    }
}

struct GuideView: View {
    @ObservedObject var model: GuideModel
    @ObservedObject var log: ChatLog
    @AppStorage(Theme.key) private var theme = Theme.standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let ready = Permission.allGranted
            let other = ClaudeStatus.otherProvider(model.claude) != nil
            let tried = Guide.triedTask(log.turns, since: model.before)
            let can = Guide.canContinue(model.step, permissionsReady: ready, claude: model.claude, otherAI: other,
                                        triedTask: tried, practiced: !model.practice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            VStack(spacing: 0) {
                progress
                Spacer(minLength: 12)
                // The step lives in the model, outside this timeline, and `id` keeps the view's identity between ticks,
                // so only a real step change runs the transition.
                ZStack {
                    content(tried: tried)
                        .id(model.step)
                        .transition(Motion.guideTransition(reduceMotion: reduceMotion))
                }
                .animation(Motion.guideStep(reduceMotion: reduceMotion), value: model.step)
                Spacer(minLength: 12)
                footer(can: can)
            }
            .padding(.horizontal, 32)
            .padding(.top, 36)
            .padding(.bottom, 20)
        }
        .frame(width: 560, height: 460)
        .toggleStyle(ThemedSwitch())
        .tint(theme.accent ?? .gray)
        .task(id: [model.step.rawValue, recheck]) {
            guard model.step == .claude, model.watchesClaude else { return }
            await watchClaude()
        }
    }

    @State private var recheck = 0

    /// Looks again every 4 seconds until Claude is ready, so the step updates while the user signs in.
    private func watchClaude() async {
        while !Task.isCancelled {
            model.claude = await ClaudeStatus.check()
            if model.claude == .ready { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
        }
    }

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(1...GuideStep.counted, id: \.self) { n in
                Capsule()
                    .fill(n <= model.step.number ? theme.ink : Color.primary.opacity(0.15))
                    .frame(width: n == model.step.number ? 18 : 6, height: 6)
                    .animation(Motion.guideDots(reduceMotion: reduceMotion), value: model.step)
            }
            Spacer()
            Text("Step \(model.step.number) of \(GuideStep.counted)")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(height: 20)
        // Kept on the welcome screen too, so nothing moves when the steps begin.
        .opacity(model.step == .welcome ? 0 : 1)
        .accessibilityHidden(model.step == .welcome)
    }

    private func header(_ icon: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(theme.onInk)
                .frame(width: 52, height: 52)
                .background(theme.ink, in: Circle())
                .padding(.bottom, 6)
            Text(title).font(.system(size: 19, weight: .semibold)).multilineTextAlignment(.center)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
                // Two lines' room, so the step does not jump when a state with a shorter text replaces it.
                .frame(minHeight: 36, alignment: .top)
        }
    }

    @ViewBuilder private func content(tried: Bool) -> some View {
        switch model.step {
        case .welcome:
            header("paperplane.fill", "Glide does things on your Mac for you",
                   "Hold a key, say what you want, and Glide clicks and types for you. Setup takes about two minutes.")
        case .access:
            VStack(spacing: 16) {
                header("lock.open.fill", "Let Glide see and use your screen",
                       "macOS asks you to allow each one. Glide only acts when you ask it to, and stops when you press Esc.")
                permissionRows
            }
        case .claude:
            VStack(spacing: 16) {
                claudeHeader
                claudeAction
            }
        case .firstTask:
            VStack(spacing: 16) {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Hold")
                        Keycap(text: Prefs.shortcutLabel).scaleEffect(1.25).padding(.horizontal, 6)
                        Text("and say “Open Calculator”")
                    }
                    .font(.system(size: 19, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    Text("Let go when you're done. Prefer typing? Tap \(Prefs.shortcutLabel) instead.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                firstTaskState(tried: tried)
            }
        case .voiceTyping:
            VStack(spacing: 14) {
                header("keyboard", "Type with your voice anywhere",
                       "Hold \(Prefs.dictationKey.short), speak, let go. Your words appear where the cursor is.")
                practiceField
            }
        case .finish:
            VStack(spacing: 14) {
                Text("Where things are").font(.system(size: 19, weight: .semibold))
                VStack(alignment: .leading, spacing: 12) {
                    place("menubar.arrow.up.rectangle", "Menu bar",
                          "Click the Glide icon at the top of your screen to turn things on or off. If you can't see it, open Glide again from Applications.")
                    place("bubble.left", "Chat", "Everything Glide does shows up in Chat, whether you talked, typed or used hands-free.") {
                        Button("Open Chat", action: model.openChat).controlSize(.small)
                    }
                    place("escape", "Esc", "Press Esc to pause Glide. Press it again to stop.")
                }
                .padding(14)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private var permissionRows: some View {
        VStack(spacing: 0) {
            ForEach(Permission.all.filter(\.required)) { p in
                let granted = p.granted()
                let asked = Prefs.permissionAskedAt(p.title)
                HStack(spacing: 12) {
                    Image(systemName: p.icon)
                        .foregroundStyle(theme.ink)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.ink.opacity(0.12)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.title).font(.system(size: 13))
                        Text(hint(p, granted: granted, asked: asked))
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    PermissionAction(permission: p, granted: granted, stuck: p.tccService == "ScreenCapture" && Permission.mayBeStuck(askedAt: asked, granted: granted))
                }
                .frame(height: 46)
                if p.id != Permission.all.filter(\.required).last?.id { Divider() }
            }
        }
        .padding(.horizontal, 14)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func hint(_ p: Permission, granted: Bool, asked: Date?) -> String {
        switch p.tccService {
        case "Accessibility" where !granted && asked != nil:
            return "In System Settings, switch on Glide, then come back here."
        case "ScreenCapture" where granted:
            return "macOS will ask about this again every month. Choose Allow."
        case "ScreenCapture" where Permission.mayBeStuck(askedAt: asked, granted: granted):
            return "Switched on in System Settings? Reopen Glide so it can see it."
        case "Accessibility":
            return "So Glide can click and type for you."
        case "ScreenCapture":
            return "So Glide can see what's on your screen."
        default:
            return p.why + "."
        }
    }

    @ViewBuilder private var claudeHeader: some View {
        if let other = ClaudeStatus.otherProvider(model.claude) {
            header("sparkles", "Glide will use \(other == .custom ? "your custom model" : other.name)", "You chose it in Settings > AI.")
        } else {
            switch model.claude {
            case .checking: header("sparkles", "Checking your Claude account…", "This takes a few seconds.")
            case .ready: header("checkmark", "Claude is connected", "Glide thinks with your Claude account.")
            case .missing: header("arrow.down.circle", "Install Claude Code",
                                  "Glide uses it to think. It's free to install; you sign in with your Claude account.")
            case .signedOut: header("person.crop.circle", "Sign in to Claude",
                                    "A Terminal window opens. Follow the steps there, then come back.")
            case .outdated: header("arrow.triangle.2.circlepath", "Update Claude Code", "Your version is too old for Glide.")
            case .unknown: header("questionmark", "Glide couldn't check Claude", "Check that Claude Code starts, then try again.")
            }
        }
    }

    /// One fixed-height row, so the step does not jump as the account state changes.
    @ViewBuilder private var claudeAction: some View {
        Group {
            if ClaudeStatus.otherProvider(model.claude) != nil {
                EmptyView()
            } else {
                switch model.claude {
                case .checking: ProgressView().controlSize(.small)
                case .ready: Label("Signed in", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.on)
                case .missing: Button("Open download page", action: ClaudeTerminal.openDownloadPage)
                case .signedOut: Button("Sign in") { ClaudeTerminal.run([]) }
                case .outdated: Button("Update now") { ClaudeTerminal.run(["update"]) }
                case .unknown:
                    HStack(spacing: 12) {
                        Button("Try again") {
                            model.claude = .checking
                            recheck += 1
                        }
                        Button("Use another AI", action: model.openAISettings).buttonStyle(.link)
                    }
                }
            }
        }
        .frame(height: 32)
    }

    private func firstTaskState(tried: Bool) -> some View {
        let latest = log.turns.last { !model.before.contains($0.id) && $0.notice != true }
        let line: String
        var icon = "waveform"
        if model.askKeyTaken() {
            line = "\(Prefs.shortcutLabel) is used by another app. Pick a different key."
            icon = "exclamationmark.triangle.fill"
        } else if model.isListening() {
            line = "Listening…"
        } else if let latest, latest.outcome == .working {
            line = "“\(latest.request.prefix(80))”. Working…"
        } else if tried {
            line = "Done. That's all there is to it."
            icon = "checkmark.circle.fill"
        } else if let latest, case .failed(let why) = latest.outcome {
            line = why
            icon = "exclamationmark.circle"
        } else {
            line = "Glide is waiting for you."
        }
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(tried ? Theme.on : theme.ink).frame(width: 18)
                Text(line).font(.system(size: 13)).lineLimit(2).truncationMode(.tail)
                Spacer(minLength: 8)
                if model.askKeyTaken() {
                    Button("Change key", action: model.changeShortcut)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("Now try something bigger: “Open Notes and write: buy milk”. This one uses Claude.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .opacity(tried ? 1 : 0)
                .accessibilityHidden(!tried)
        }
    }

    private var practiceField: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $model.practice)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel("Practice")
                if model.practice.isEmpty {
                    Text("Click here, then hold \(Prefs.dictationKey.short) and talk.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(8)
            .frame(height: 96)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            HStack {
                if Power.saved.dictationActive() {
                    Text("Voice typing is on.").foregroundStyle(.secondary)
                } else {
                    Text("Voice typing is off.").foregroundStyle(.secondary)
                    Button("Turn it on", action: model.turnOnVoiceTyping).buttonStyle(.link)
                }
                Spacer()
            }
            .font(.system(size: 12))
            .frame(height: 18)
        }
    }

    private func place(_ icon: String, _ title: String, _ text: String) -> some View {
        place(icon, title, text) { EmptyView() }
    }

    private func place<Trailing: View>(_ icon: String, _ title: String, _ text: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(theme.ink).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing()
        }
    }

    private func footer(can: Bool) -> some View {
        let optional = model.step == .firstTask || model.step == .voiceTyping
        let primary = switch model.step {
        case .welcome: "Get started"
        case .finish: "Done"
        default: "Continue"
        }
        return VStack(spacing: 6) {
            Text(can ? " " : Guide.blockedReason(model.step, claude: model.claude) ?? " ")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
            HStack(spacing: 10) {
                if model.step != .finish {
                    Button("Set up later") { model.finish(false) }
                        .buttonStyle(.press)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if optional {
                    Button("Skip", action: model.next).buttonStyle(GuideButton(primary: false))
                }
                Button(primary, action: model.next)
                    .buttonStyle(GuideButton(primary: true))
                    .disabled(!can)
                    .keyboardShortcut(.defaultAction)
            }
            .frame(height: 32)
        }
    }
}

/// The right end of a permission row. A view of its own, so it remembers across the guide's 0.5 s refresh that the
/// permission was off a moment ago and the tick bounces once when it turns on, not each time the guide opens.
private struct PermissionAction: View {
    let permission: Permission
    let granted: Bool
    let stuck: Bool
    @State private var allowedNow = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if granted {
                Label {
                    Text("Allowed")
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolEffect(.bounce, options: .nonRepeating, value: allowedNow)
                }
                .font(.system(size: 12))
                .foregroundStyle(Theme.on)
            } else if stuck {
                Button("Reopen Glide") { Updater.reopen(Bundle.main.bundleURL) }
                    .help("If it's switched on in System Settings, Glide needs to reopen to see it")
            } else {
                Button("Allow", action: permission.ask)
                    .accessibilityLabel("Allow \(permission.title)")
            }
        }
        .frame(width: 112, alignment: .trailing)
        .onChange(of: granted) { was, now in
            if now, !was, !reduceMotion { allowedNow += 1 }
        }
    }
}

/// Solid buttons, so they read on the frosted window: the theme colour for the main one, grey for the other.
private struct GuideButton: ButtonStyle {
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration, primary: primary)
    }

    private struct Look: View {
        let configuration: ButtonStyleConfiguration
        let primary: Bool
        @AppStorage(Theme.key) private var theme = Theme.standard
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(primary ? theme.onInk : Color.primary)
                .padding(.horizontal, 16)
                .frame(minWidth: 96)
                .frame(height: 32)
                .background(primary ? theme.ink : Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .opacity(enabled ? 1 : 0.4)
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .pressFeedback(configuration.isPressed)
        }
    }
}

@MainActor
final class GuideWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private(set) var model: GuideModel?
    /// Set when the guide ends with Done or Set up later, so the close that follows is not counted twice.
    private var ended = false
    var configure: @MainActor (GuideModel) -> Void = { _ in }

    var isVisible: Bool { window?.isVisible == true }

    /// Opens at `step`, or where the saved progress says.
    func show(at step: GuideStep? = nil) {
        if window == nil {
            let ready = Permission.allGranted
            let model = GuideModel(step: step ?? Guide.start(saved: Prefs.guideStep, permissionsReady: ready),
                                   startedReady: ready && step == nil && Prefs.guideStep == .welcome,
                                   before: Set(ChatLog.shared.turns.map(\.id)))
            model.finish = { [weak self] done in self?.end(done: done) }
            configure(model)
            self.model = model
            ended = false
            let size = NSRect(x: 0, y: 0, width: 560, height: 460)
            let w = NSWindow(contentRect: size, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: GuideView(model: model, log: .shared))
            host.frame = size
            w.contentView = host
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "Set up Glide"
            w.isReleasedWhenClosed = false
            w.isMovableByWindowBackground = true
            w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            w.delegate = self
            w.makeTranslucent(.underWindowBackground)
            w.center()
            window = w
        } else if let step {
            model?.step = step
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func end(done: Bool) {
        ended = true
        record(done: done)
        window?.close()
    }

    private func record(done: Bool) {
        let connected = model.map { $0.claude == .ready || ClaudeStatus.otherProvider($0.claude) != nil } ?? false
        if done || (model?.startedReady == true && connected) {
            Prefs.guideDone = true
        } else {
            Prefs.guideSkipped = true
        }
    }

    func windowWillClose(_ notification: Notification) {
        if !ended { record(done: false) }
        // A fresh model next time, so "before" and the start step are taken again. Let go after AppKit is done closing.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible != true else { return }
            self.window = nil
            self.model = nil
        }
    }
}
