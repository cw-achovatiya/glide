import AppKit
import ServiceManagement
import SwiftUI

/// The first-run guide, one step at a time. The raw values are saved, so they never change; `order` is what is shown.
enum GuideStep: Int, CaseIterable {
    case welcome, access, claude, firstTask, voiceTyping, finish

    /// Something that works comes first, and each permission only before what needs it. Voice typing is opened from the last page.
    static let order: [GuideStep] = [.welcome, .claude, .access, .firstTask, .finish]

    /// Shown as "Step n of 5". Voice typing counts as part of the last page.
    var number: Int { (Self.order.firstIndex(of: self) ?? Self.order.count - 1) + 1 }
}

/// The decisions behind the guide, kept apart from the view so they can be tested.
enum Guide {
    /// Where the guide opens: the saved step, but never past the AI or the permissions while one is missing,
    /// and straight to choosing an AI for someone who already allowed everything.
    static func start(saved: GuideStep, permissionsReady: Bool, connected: Bool) -> GuideStep {
        if saved == .welcome { return permissionsReady ? .claude : .welcome }
        let missing: GuideStep? = !connected ? .claude : !permissionsReady ? .access : nil
        guard let missing, missing.number < saved.number else { return saved }
        return missing
    }

    static func after(_ step: GuideStep) -> GuideStep? {
        if step == .voiceTyping { return .finish }
        return step == .finish ? nil : GuideStep.order[step.number]
    }

    /// The request already filled in on a step. The first one needs no AI and no permission.
    static func example(_ step: GuideStep) -> String {
        step == .firstTask ? "Open Notes and write: buy milk" : "Open Calculator"
    }

    /// The AI to use without asking: the only one of the programs on this Mac that is ready.
    static func onlyReady(_ results: [Connection: Detection]) -> Connection? {
        let ready = [Connection.claudeCode, .codex, .antigravity].filter { results[$0]?.ready == true }
        return ready.count == 1 ? ready.first : nil
    }

    /// Whether the AI in use worked at its last check.
    static var connected: Bool {
        Connections.chosen(in: .shared).flatMap { ConnectionMemory.shared[$0]?.ready } ?? false
    }

    /// Opened from a disk image or from the hidden copy macOS makes of a download: it can't update there, and is gone later.
    static func mustMove(_ path: String, canWrite: Bool) -> Bool {
        path.contains("/AppTranslocation/") || (path.hasPrefix("/Volumes/") && !canWrite)
    }

    /// Only an administrator can switch on Accessibility and Screen Recording. The Applications folder belongs to the same
    /// people, and asking about it never waits for a directory server, as a question about the account can.
    static let isAdministrator = FileManager.default.isWritableFile(atPath: "/Applications")

    /// Whether the primary button works on this step. Optional steps have Skip for when it does not.
    static func canContinue(_ step: GuideStep, permissionsReady: Bool, connected: Bool, triedTask: Bool, practiced: Bool) -> Bool {
        switch step {
        case .welcome, .finish: return true
        case .access: return permissionsReady
        case .claude: return connected
        case .firstTask: return triedTask
        case .voiceTyping: return practiced
        }
    }

    /// What the button of a connection's row does.
    enum RowAction: Equatable {
        /// Opens Settings > AI, where its key or address goes.
        case setUp
        case fix(String)
        case check

        var title: String {
            switch self {
            case .setUp: return "Set up"
            case .fix(let title): return title
            case .check: return "Check"
            }
        }
    }

    static func rowAction(_ state: ConnectionState, isSetUp: Bool, fixTitle: String?) -> RowAction {
        if !isSetUp || [.keyRejected, .notSetUp].contains(state) { return .setUp }
        return fixTitle.map(RowAction.fix) ?? .check
    }

    /// Why the primary button is off, shown under it.
    static func blockedReason(_ step: GuideStep, hasChosen: Bool) -> String? {
        switch step {
        case .access: return "Allow Accessibility and Screen Recording to continue"
        case .claude: return hasChosen ? "The one you picked isn't connected yet" : "Pick one to continue"
        case .firstTask: return "Try it once to continue, or skip"
        case .voiceTyping: return "Try it once to continue, or skip"
        case .welcome, .finish: return nil
        }
    }

    /// Speech is turned into text by macOS, as it is until another speech model is chosen.
    static var builtInVoice: Bool {
        (UserDefaults.standard.string(forKey: "speechModel").flatMap(SpeechModel.init) ?? .apple) == .apple
    }

    /// The permissions this step waits for. The ones for talking are shown too but hold nobody up: a request can be typed,
    /// and some Macs have no microphone.
    static let needed = Permission.all.filter { ["Accessibility", "Screen Recording"].contains($0.title) }

    static var permissionsReady: Bool { needed.allSatisfy { $0.granted() } }

    /// Whether to offer a way out besides Allow: Reopen for Screen Recording, Reset for Accessibility.
    static func stuck(_ permission: Permission, asked: Date?, granted: Bool, launched: Date, now: Date = Date()) -> Bool {
        guard let service = permission.tccService, let asked,
              Permission.mayBeStuck(askedAt: asked, granted: granted, now: now) else { return false }
        // Asked before this launch: Glide has already reopened, and doing it again changes nothing.
        return service != "ScreenCapture" || asked >= launched
    }

    /// Whether the thing the user left the guide for is done, so the guide comes back to the front. Glide has no Dock icon to find it by.
    static func comesForward(_ step: GuideStep, allowedBefore: Int, allowedNow: Int, connectedBefore: Bool, connectedNow: Bool,
                             triedBefore: Bool = false, triedNow: Bool = false) -> Bool {
        switch step {
        // The app that was opened covers the guide.
        case .welcome, .firstTask: return triedNow && !triedBefore
        case .access: return allowedNow > allowedBefore
        case .claude: return connectedNow && !connectedBefore
        default: return false
        }
    }

    /// For the menu's "Finish setup" card: nil once the guide is done.
    static func stepsLeft(done: Bool = Prefs.guideDone, saved: GuideStep = Prefs.guideStep,
                          permissionsReady: Bool = Guide.permissionsReady, connected: Bool = Guide.connected) -> Int? {
        guard !done else { return nil }
        let from = start(saved: saved, permissionsReady: permissionsReady, connected: connected)
        return GuideStep.order.count - from.number + 1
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
        didSet {
            save(step)
            request = Guide.example(step)
        }
    }
    @Published var practice = ""
    /// What "Do it" asks for.
    @Published var request: String
    /// Applied by Done, so nothing changes for someone who never gets there.
    @Published var opensAtLogin = true
    let connections: Connections
    /// Everything was set up when the guide opened, so closing it counts as done.
    let startedReady: Bool
    /// Chat turns there before this step; only a new one counts as trying it.
    private(set) var before: Set<UUID>
    private var looked = false
    /// Replaced in tests, which must not write preferences.
    var save: (GuideStep) -> Void = { Prefs.guideStep = $0 }

    var finish: @MainActor (_ done: Bool) -> Void = { _ in }
    /// Does a typed request as if it came from Chat. Without it the steps only say which key to hold.
    var ask: (@MainActor (String) -> Void)?
    var openChat: @MainActor () -> Void = {}
    var openAISettings: @MainActor () -> Void = {}
    var changeShortcut: @MainActor () -> Void = {}
    var askKeyTaken: @MainActor () -> Bool = { false }
    var isListening: @MainActor () -> Bool = { false }
    var turnOnVoiceTyping: @MainActor () -> Void = {}

    init(step: GuideStep, startedReady: Bool = false, before: Set<UUID> = [], connections: Connections? = nil) {
        self.step = step
        self.startedReady = startedReady
        self.before = before
        request = Guide.example(step)
        self.connections = connections ?? .shared
    }

    /// Once, when the AI step opens. It only looks for programs on this Mac; nothing is sent to an AI.
    func lookForAI() async {
        guard !looked, !connected else { return }
        looked = true
        await checkThisMac()
    }

    func checkThisMac() async {
        await connections.checkThisMac()
        // One the user picked stays, whatever the check found.
        guard connections.chosen == nil, let only = Guide.onlyReady(connections.results) else { return }
        connections.use(only)
    }

    /// The connection in use worked at its last check. Stays true while it is checked again.
    var connected: Bool { connections.chosen.flatMap { connections.results[$0]?.ready } ?? false }

    /// One without a key or address still missing goes into use at once; the others get theirs in Settings first.
    func pick(_ connection: Connection) {
        connections.isSetUp(connection) ? connections.use(connection) : openAISettings()
    }

    /// Working on a connection also picks it, unless another one already works.
    func act(on connection: Connection) {
        switch rowAction(connection) {
        case .setUp: return openAISettings()
        case .fix:
            if !connected { connections.use(connection) }
            connections.fix(connection)
        case .check:
            if !connected { connections.use(connection) }
            Task { await connections.check(connection) }
        }
    }

    func rowAction(_ connection: Connection) -> Guide.RowAction {
        Guide.rowAction(connections.state(connection), isSetUp: connections.isSetUp(connection), fixTitle: connections.fixTitle(connection))
    }

    /// `turns`: the chat so far, so a request made on this step does not count as trying the next one.
    func next(after turns: [ChatLog.Turn] = []) {
        guard let following = Guide.after(step) else { return finish(true) }
        before.formUnion(turns.map(\.id))
        step = following
    }
}

struct GuideView: View {
    @ObservedObject var model: GuideModel
    @ObservedObject var log: ChatLog
    @ObservedObject private var connections: Connections
    @AppStorage(Theme.key) private var theme = Theme.standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: GuideModel, log: ChatLog) {
        self.model = model
        self.log = log
        connections = model.connections
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let ready = Guide.permissionsReady
            let tried = Guide.triedTask(log.turns, since: model.before)
            let can = Guide.canContinue(model.step, permissionsReady: ready, connected: model.connected, triedTask: tried,
 practiced: !model.practice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
        .frame(width: GuideWindow.size.width, height: GuideWindow.size.height)
        .background(DS.window)
        .toggleStyle(ThemedSwitch())
        .tint(theme.accent ?? .gray)
    }

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(1...GuideStep.order.count, id: \.self) { n in
                Capsule()
                    .fill(n <= model.step.number ? theme.ink : Color.primary.opacity(0.15))
                    .frame(width: n == model.step.number ? 18 : 6, height: 6)
                    .animation(Motion.guideDots(reduceMotion: reduceMotion), value: model.step)
            }
            Spacer()
            Text("Step \(model.step.number) of \(GuideStep.order.count)")
                .font(.system(size: 11.5))
                .foregroundStyle(DS.secondary)
                .monospacedDigit()
        }
        .frame(height: 20)
    }

    private func badge(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(theme.onInk)
            .frame(width: 52, height: 52)
            .background(theme.fill, in: Circle())
            .padding(.bottom, 6)
    }

    private func header(_ icon: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            badge(icon)
            Text(title).font(.system(size: 19, weight: .semibold)).multilineTextAlignment(.center)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(DS.secondary)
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
            VStack(spacing: 16) {
                header("paperplane.fill", "Glide does things on your Mac for you",
                       "Try it now. The rest of the setup takes about two minutes.")
                tryIt(tried: tried)
                Text("Glide listens in \(Locale.current.localizedString(forIdentifier: Prefs.language) ?? Prefs.language). You can change this in Settings > Voice.")
                    .font(DS.Font.label).foregroundStyle(DS.secondary)
            }
        case .access:
            VStack(spacing: 16) {
                header("lock.open.fill", "Let Glide see and use your screen",
                       "During a task, Glide sends pictures of your screen to the AI you picked, so it can decide what to do. macOS asks you to allow each one.")
                permissionRows
            }
        case .claude:
            // No symbol above the title, which leaves the room to the list.
            VStack(spacing: DS.Space.m) {
                VStack(spacing: DS.Space.xs) {
                    Text("Choose the AI that Glide thinks with").font(.system(size: 19, weight: .semibold))
                    Text(aiStatus).font(DS.Font.body).foregroundStyle(DS.secondary).lineLimit(1)
                }
                connectionRows
                HStack {
                    VStack(alignment: .leading, spacing: DS.Space.xxs) {
                        HStack(spacing: DS.Space.xs) {
                            Text(recipient).font(DS.Font.label.weight(.medium)).foregroundStyle(DS.text)
                                .lineLimit(1).truncationMode(.middle).help(recipient)
                            InfoButton(title: "what Glide sends", text: "During a task, Glide sends your request, pictures of your screen, and the text and buttons of the app in front to this AI, so it can decide what to do. While Hands-free is on, it also sends what you say, as text. Apps on the Never touch list in Settings > Safety are left out.")
                        }
                        Text(opensTerminal ? "Sign in and Update open a window with text. Follow the steps there, then come back."
                            : "You can change this later in Settings > AI.")
                            .font(DS.Font.label).foregroundStyle(DS.secondary).lineLimit(1)
                    }
                    Spacer()
                    BusyButton("Check all", busy: checkingThisMac) {
                        Task { await model.checkThisMac() }
                    }
                    .buttonStyle(.glideSecondary(minWidth: 96))
                }
            }
            .task { await model.lookForAI() }
        case .firstTask:
            VStack(spacing: 16) {
                header("cursorarrow.click", "Now a real task",
                       "This one uses your AI. Glide moves the pointer and types. Press Esc to pause it, twice to stop.")
                tryIt(tried: tried)
            }
        case .voiceTyping:
            VStack(spacing: 14) {
                header("keyboard", "Type with your voice anywhere",
                       "Hold the \(Shortcuts.spelled(Prefs.dictationKey.short, withSymbols: true)) key, speak, let go. Your words appear where the cursor is.")
                practiceField
            }
        case .finish:
            VStack(spacing: 14) {
                VStack(spacing: 8) {
                    badge("checkmark")
                    Text("You're ready").font(.system(size: 19, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 12) {
                    place(Image(systemName: "paperplane.fill"), "Menu bar",
                          "Click the Glide icon at the top of your screen to turn things on or off. If you can't see it, open Glide again from Applications.")
                    place(Image(systemName: "bubble.left"), "Chat", "Everything Glide does shows up in Chat, whether you talked, typed or used hands-free.") {
                        Button("Open Chat", action: model.openChat).buttonStyle(.glideSecondary)
                    }
                    place(Keycap(text: "esc"), "Esc", "Press Esc to pause Glide. Press it again to stop.")
                    place(Image(systemName: "hand.raised.fill"), "Safety", Prefs.ultraFree || Prefs.unrestricted
                        ? "You chose when Glide asks first. Change it in Settings > Safety."
                        : "Glide asks before it pays, and before it sends or deletes something you didn't ask for. Change this in Settings > Safety.")
                }
                .padding(14)
                .cardSurface(radius: DS.Radius.tile)
                HStack(spacing: 12) {
                    Toggle("Open Glide when I log in", isOn: $model.opensAtLogin).font(.system(size: 13)).fixedSize()
                    Spacer()
                    Button("Try voice typing") { model.step = .voiceTyping }.buttonStyle(.glideSecondary)
                }
                .padding(.horizontal, 14)
            }
        }
    }

    // MARK: The AI step

    private var checkingThisMac: Bool { !connections.busy.isDisjoint(with: [.claudeCode, .codex, .antigravity]) }

    private var aiStatus: String {
        if checkingThisMac { return "Looking for AI programs on this Mac. Nothing is sent to an AI." }
        if model.connected, let chosen = connections.chosen { return "\(chosen.name) is ready to use." }
        return "Pick the one you already use or pay for."
    }

    /// Said before the first real task, so nobody finds out later where their screen went.
    private var recipient: String {
        guard let chosen = connections.chosen else { return "Your screen and requests go to the AI you pick." }
        return chosen.recipient(customAddress: connections.customAddress, account: connections.results[chosen]?.account)
    }

    private var opensTerminal: Bool {
        connections.shown.contains { [.signInNeeded, .updateNeeded].contains(connections.state($0)) }
    }

    private var permissionRows: some View {
        let shown = Permission.shown(builtInVoice: Guide.builtInVoice)
        return VStack(spacing: 0) {
            ForEach(shown) { p in
                let granted = p.granted()
                let asked = Prefs.permissionAskedAt(p.title)
                let stuck = Guide.stuck(p, asked: asked, granted: granted, launched: NSRunningApplication.current.launchDate ?? .distantPast)
                HStack(spacing: 12) {
                    Image(systemName: p.icon)
                        .foregroundStyle(theme.ink)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.ink.opacity(0.12)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.title).font(.system(size: 13))
                        Text(hint(p, granted: granted, asked: asked, stuck: stuck))
                            .font(.caption).foregroundStyle(DS.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    PermissionAction(permission: p, granted: granted, stuck: stuck)
                }
                .frame(height: 46)
                if p.id != shown.last?.id { Divider() }
            }
        }
        .padding(.horizontal, 14)
        .cardSurface(radius: DS.Radius.tile)
    }

    private func hint(_ p: Permission, granted: Bool, asked: Date?, stuck: Bool) -> String {
        switch p.tccService ?? p.title {
        case "Accessibility" where !granted && asked != nil && !Guide.isAdministrator:
            return "macOS needs an administrator's password. Ask the person who manages this Mac to switch on Glide."
        case "ScreenCapture" where stuck && !Guide.isAdministrator:
            return "Needs an administrator of this Mac to switch it on. Already on? Reopen Glide."
        case "Accessibility" where stuck:
            return "Switch on Glide in System Settings. Already on? Reset it."
        case "Accessibility" where !granted && asked != nil:
            return "In System Settings, switch on Glide, then come back here."
        case "ScreenCapture" where granted:
            return "macOS will ask about this again every month. Choose Allow."
        case "ScreenCapture" where stuck:
            return "Switched on in System Settings? Reopen Glide so it can see it."
        case "Accessibility":
            return "So Glide can click and type for you."
        case "ScreenCapture":
            return "So Glide can see your screen. macOS may ask to reopen Glide; you'll come back to this step."
        case "Microphone":
            return "Only for talking to Glide. You can also type."
        case "Speech Recognition":
            return "Only for talking to Glide. It turns your voice into text."
        case "Dictation":
            return granted ? "So your Mac can turn speech into text." : "Switch on Dictation in Keyboard settings."
        default:
            return p.why + "."
        }
    }

    private var connectionRows: some View {
        let shown = connections.shown
        return VStack(spacing: 0) {
            ForEach(shown) { c in
                connectionRow(c)
                if c != shown.last { Rectangle().fill(DS.stroke).frame(height: 1).padding(.horizontal, DS.Space.m) }
            }
        }
        .padding(.vertical, DS.Space.xs)
        .cardSurface(radius: DS.Radius.tile)
    }

    /// The left part picks the connection; the button at the right gets it working. Both keep their place and size.
    private func connectionRow(_ c: Connection) -> some View {
        let state = connections.state(c), chosen = connections.chosen == c, action = model.rowAction(c)
        let detail = connections.results[c]?.reason ?? c.detail
        let paid = c == .bedrock && connections.bedrock.signIn == .profile
        return HStack(spacing: DS.Space.s) {
            Button { model.pick(c) } label: {
                HStack(spacing: DS.Space.s) {
                    Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(chosen ? theme.ink : DS.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.name).font(DS.Font.body).foregroundStyle(DS.text)
                        Text(detail).font(DS.Font.caption).foregroundStyle(DS.secondary).help(detail)
                    }
                    .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            StatusChip(state.chip, state.label)
            BusyButton(action == .check && connections.results[c] != nil ? "Check again" : action.title, busy: state == .checking) { model.act(on: c) }
                .buttonStyle(.glideSecondary(minWidth: 96))
                .accessibilityHint(c.name)
                .help(paid && action == .check ? "Sends a short message to each model, which may cost a little" : "")
        }
        .padding(.horizontal, DS.Space.m)
        .frame(height: 42)
    }

    /// A request to try: typed with one click, or spoken.
    private func tryIt(tried: Bool) -> some View {
        let latest = log.turns.last { !model.before.contains($0.id) && $0.notice != true }
        let working = latest?.outcome == .working
        let empty = model.request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 10) {
            if let ask = model.ask {
                HStack(spacing: DS.Space.s) {
                    GlideField("What Glide should do", text: $model.request)
                        .onSubmit { if !empty { ask(model.request) } }
                    BusyButton("Do it", busy: working) { ask(model.request) }
                        .buttonStyle(.glideSecondary(minWidth: 72))
                        .disabled(empty)
                }
                .disabled(working)
            }
            HStack(spacing: 6) {
                Text(model.ask == nil ? "Hold" : "Or hold")
                HStack(spacing: DS.Space.xs) {
                    ForEach(Shortcuts.caps(Prefs.shortcutLabel), id: \.self) { Keycap(text: $0) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Shortcuts.spelled(Prefs.shortcutLabel))
                Text(model.ask == nil ? "and say “\(Guide.example(model.step))”. Let go when you're done." : "and say it. Let go when you're done.")
            }
            .font(.system(size: 13)).lineLimit(1).minimumScaleFactor(0.8)
            tryState(tried: tried, latest: latest)
        }
    }

    private func tryState(tried: Bool, latest: ChatLog.Turn?) -> some View {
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
            line = "Done. That's Glide."
            icon = "checkmark.circle.fill"
        } else if let latest, case .failed(let why) = latest.outcome {
            line = why
            icon = "exclamationmark.circle"
        } else {
            line = "Glide is waiting for you."
        }
        return HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tried ? Theme.on : theme.ink).frame(width: 18)
            Text(line).font(.system(size: 13)).lineLimit(2).truncationMode(.tail).help(line)
            Spacer(minLength: 8)
            // Always there: macOS doesn't say when a launcher also listens to the same key.
            Button("Change key", action: model.changeShortcut).buttonStyle(.glideSecondary)
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .cardSurface(radius: DS.Radius.tile)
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
                        .font(.system(size: 13)).foregroundStyle(DS.secondary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(8)
            .frame(height: 96)
            .cardSurface(radius: DS.Radius.tile)
            HStack {
                if Power.saved.dictationActive() {
                    Text("Voice typing is on.").foregroundStyle(DS.secondary)
                } else {
                    Text("Voice typing is off.").foregroundStyle(DS.secondary)
                    Button("Turn it on", action: model.turnOnVoiceTyping).buttonStyle(.link)
                }
                Spacer()
                Text("No such key? Pick another:").foregroundStyle(DS.secondary)
                Picker("Voice typing key", selection: Binding(get: { Prefs.dictationKey }, set: { Prefs.dictationKey = $0 })) {
                    ForEach(DictationKey.allCases) { Text($0.name).tag($0) }
                }
                .menuWidth(168)
            }
            .font(.system(size: 12))
            .frame(height: 24)
        }
    }

    private func place(_ icon: some View, _ title: String, _ text: String) -> some View {
        place(icon, title, text) { EmptyView() }
    }

    private func place<Trailing: View>(_ icon: some View, _ title: String, _ text: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .top, spacing: 12) {
            icon.foregroundStyle(theme.ink).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(DS.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing()
        }
    }

    private func footer(can: Bool) -> some View {
        let optional = model.step == .firstTask || model.step == .voiceTyping
        // Return belongs to the field on the steps that have one.
        let hasField = model.ask != nil && [.welcome, .firstTask].contains(model.step)
        return VStack(spacing: 6) {
            Text(can ? " " : Guide.blockedReason(model.step, hasChosen: connections.chosen != nil) ?? " ")
                .font(.system(size: 11.5)).foregroundStyle(DS.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
            HStack(spacing: 10) {
                // Not beside Skip, which reads the same. Closing the window also leaves the rest for later.
                if model.step != .finish, !optional {
                    Button("Set up later") { model.finish(false) }
                        .buttonStyle(.press)
                        .foregroundStyle(DS.secondary)
                }
                Spacer()
                if optional {
                    Button("Skip") { model.next(after: log.turns) }.buttonStyle(.glideSecondary(minWidth: 96)).disabled(can)
                }
                Button(model.step == .finish ? "Done" : "Continue") { model.next(after: log.turns) }
                    // Grey while it is off: the faded colour is too pale to read in light mode.
                    .buttonStyle(GlideButtonStyle(primary: can, minWidth: 96))
                    .disabled(!can)
                    .keyboardShortcut(hasField ? nil : .defaultAction)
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
                    Text(permission.grantedLabel)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolEffect(.bounce, options: .nonRepeating, value: allowedNow)
                }
                .font(.system(size: 12))
                .foregroundStyle(Theme.on)
            } else {
                HStack(spacing: 8) {
                    if stuck, permission.tccService == "ScreenCapture" {
                        Button("Reopen Glide") { Updater.reopen(Bundle.main.bundleURL) }
                            .help("If it's switched on in System Settings, Glide needs to reopen to see it")
                    } else if stuck {
                        Button("Reset", action: permission.reset)
                            .accessibilityLabel("Reset \(permission.title)")
                    }
                    Button("Allow", action: permission.ask)
                        .accessibilityLabel("Allow \(permission.title)")
                }
                .buttonStyle(.glideSecondary)
            }
        }
        .fixedSize()
        .frame(minWidth: 84, alignment: .trailing)
        .onChange(of: granted) { was, now in
            if now, !was, !reduceMotion { allowedNow += 1 }
        }
    }
}

@MainActor
final class GuideWindow: NSObject, NSWindowDelegate {
    /// Tall enough for seven AI rows with what they send under them.
    static let size = NSSize(width: 560, height: 590)

    private var window: NSWindow?
    private var watcher: Timer?
    private var ticks = 0
    /// What the last look of `watcher` found.
    private var seen = (allowed: 0, connected: false, tried: false)
    private(set) var model: GuideModel?
    /// Set when the guide ends with Done or Set up later, so the close that follows is not counted twice.
    private var ended = false
    var configure: @MainActor (GuideModel) -> Void = { _ in }

    var isVisible: Bool { window?.isVisible == true }

    /// Opens at `step`, or where the saved progress says.
    func show(at step: GuideStep? = nil) {
        // Opened again after "Set up later", so it also opens by itself again if Glide restarts halfway.
        Prefs.guideSkipped = false
        if window == nil {
            let ready = Guide.permissionsReady
            let model = GuideModel(step: step ?? Guide.start(saved: Prefs.guideStep, permissionsReady: ready, connected: Guide.connected),
                                   startedReady: ready && step == nil && Prefs.guideStep == .welcome,
                                   before: Set(ChatLog.shared.turns.map(\.id)))
            // Someone who finished it before keeps the choice they made.
            if Prefs.guideDone { model.opensAtLogin = SMAppService.mainApp.status == .enabled }
            model.finish = { [weak self] done in self?.end(done: done) }
            configure(model)
            self.model = model
            ended = false
            let size = NSRect(origin: .zero, size: Self.size)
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
            w.makeSolid()
            w.center()
            window = w
            watch(model)
            bringForward()
            askToMove(w)
            return
        } else if let step {
            model?.step = step
        }
        bringForward()
    }

    /// Before any permission is given to a copy that won't be there tomorrow. A sheet, so nothing else waits for it.
    private func askToMove(_ window: NSWindow) {
        let app = Bundle.main.bundleURL
        guard Guide.mustMove(app.path, canWrite: FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)) else { return }
        let alert = NSAlert()
        alert.messageText = "Move Glide to Applications first"
        alert.informativeText = "Glide is running from a temporary place. It can't update itself there, and macOS would ask for every permission again. Drag Glide into the Applications folder, then open it from there."
        alert.addButton(withTitle: "Quit and open Applications")
        alert.addButton(withTitle: "Not now")
        alert.beginSheetModal(for: window) { answer in
            guard answer == .alertFirstButtonReturn else { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
            NSApp.terminate(nil)
        }
    }

    private func bringForward() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// A timer and not the view, whose updates may pause while System Settings or Terminal covers it.
    private func watch(_ model: GuideModel) {
        seen = Self.look(at: model)
        watcher?.invalidate()
        watcher = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.comeBackIfDone() }
        }
    }

    private static func look(at model: GuideModel) -> (allowed: Int, connected: Bool, tried: Bool) {
        (Permission.shown(builtInVoice: Guide.builtInVoice).filter { $0.granted() }.count, model.connected,
         Guide.triedTask(ChatLog.shared.turns, since: model.before))
    }

    private func comeBackIfDone() {
        guard let model, isVisible else { return }
        ticks += 1
        if model.step == .claude, !NSApp.isActive, ticks % 5 == 0 { model.connections.checkAwaited() }
        let before = seen
        seen = Self.look(at: model)
        guard !NSApp.isActive, Guide.comesForward(model.step, allowedBefore: before.allowed, allowedNow: seen.allowed,
                                                  connectedBefore: before.connected, connectedNow: seen.connected,
                                                  triedBefore: before.tried, triedNow: seen.tried) else { return }
        bringForward()
        window?.orderFrontRegardless()
    }

    private func end(done: Bool) {
        ended = true
        record(done: done)
        if done, let model { Self.openAtLogin(model.opensAtLogin) }
        window?.close()
    }

    /// Asks another process, so not on the main thread.
    private static func openAtLogin(_ on: Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            let glide = SMAppService.mainApp
            guard on != (glide.status == .enabled) else { return }
            if on { try? glide.register() } else { try? glide.unregister() }
            guard on, glide.status != .enabled else { return }
            // Not on the main queue: an alert there would hold up everything else that waits for it.
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    let alert = NSAlert()
                    alert.messageText = "Glide won't open by itself yet"
                    alert.informativeText = "macOS is holding this back. In System Settings > General > Login Items, switch on Glide."
                    alert.addButton(withTitle: "Open Login Items")
                    alert.addButton(withTitle: "Not now")
                    if alert.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
                }
            }
        }
    }

    private func record(done: Bool) {
        if done || (model?.startedReady == true && model?.connected == true) {
            Prefs.guideDone = true
        } else {
            Prefs.guideSkipped = true
        }
    }

    func windowWillClose(_ notification: Notification) {
        if !ended { record(done: false) }
        watcher?.invalidate()
        watcher = nil
        // A fresh model next time, so "before" and the start step are taken again. Let go after AppKit is done closing.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible != true else { return }
            self.window = nil
            self.model = nil
        }
    }
}
