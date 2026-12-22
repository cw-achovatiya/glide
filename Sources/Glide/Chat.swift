import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Parsed chat text, kept so a redraw with the same text does not parse it again.
final class MarkdownCache: @unchecked Sendable {
    static let shared = MarkdownCache(limit: 64)
    private let limit: Int
    private let lock = NSLock()
    private var parsed: [String: AttributedString] = [:]
    private var order: [String] = []

    init(limit: Int) { self.limit = limit }

    var count: Int { lock.withLock { parsed.count } }

    func text(_ source: String) -> AttributedString {
        if let hit = lock.withLock({ parsed[source] }) { return hit }
        let result = markdown(source)
        lock.withLock {
            guard parsed[source] == nil else { return }
            parsed[source] = result
            order.append(source)
            if order.count > limit { parsed[order.removeFirst()] = nil }
        }
        return result
    }
}

/// What has happened in the current session: each request, the steps Glide took for it, and how it ended.
/// The shared log is saved to disk so a restart keeps the chat; "New conversation" clears it.
@MainActor
final class ChatLog: ObservableObject {
    struct Turn: Identifiable, Equatable, Codable {
        enum Outcome: Equatable, Codable {
            case working, replied(String), failed(String)
        }
        let id = UUID()
        let startedAt = Date()
        let request: String
        let spoken: Bool
        var steps: [Step] = []
        var outcome = Outcome.working
        /// A line from Glide about the chat itself, such as a model change, shown in place of a request.
        var notice: Bool?
        var attachments: [Attachment]?
        var overheard: Bool?

        /// What Retry sends: an overheard request stays one.
        var resent: String { overheard == true ? "(heard hands-free) " + request : request }

        private enum CodingKeys: String, CodingKey { case request, spoken, steps, outcome, notice, attachments, overheard }
    }

    struct Step: Equatable, Codable {
        enum State: String, Codable { case running, done, failed, stopped }
        let text: String
        /// Written by Glide to the user, as opposed to something it did.
        let said: Bool
        /// Set for a tool call; steps saved before these existed have neither.
        var id: String?
        var state: State?
    }

    /// What the running task streams. Kept in memory only and cleared when the task ends.
    struct Live: Equatable {
        var thinking = ""
        var text = ""
        var plan: [String] = []
        /// A passing problem, such as a retry, shown in place of "Working".
        var status: String?
        var stopping = false
    }

    /// A shell command and the end of its output. In memory only: a command can hold something typed or secret.
    struct Shell: Equatable {
        var command: String
        var output: String?
    }

    static let shared = ChatLog(persistent: true)
    @Published private(set) var turns: [Turn] = [] {
        didSet { save() }
    }
    @Published private(set) var live = Live()
    /// A task the agent runs, which Stop can end. A one-step action shows as working too but cannot be stopped.
    @Published var stoppable = false
    @Published private(set) var shell: [String: Shell] = [:]
    /// The open plan Glide holds, shown as a checklist; nil when there is none.
    @Published var plan: TaskPlan?
    private var shellOrder: [String] = []
    /// Calls whose end arrived before their start.
    private var earlyEnds: [String: Step.State] = [:]

    private static let keep = 100
    static let stepsPerTurn = 200
    static let thinkingLimit = 8000
    static let textLimit = 20_000
    private static let shellKept = 40
    private let persistent: Bool
    private var saving: Task<Void, Never>?
    private static var file: URL { Journal.home.appendingPathComponent("chat.json") }

    init(persistent: Bool = false) {
        self.persistent = persistent
        guard persistent else { return }
        defer {
            let kept = Set(turns.flatMap { $0.attachments ?? [] }.map(\.file))
            Task.detached(priority: .utility) { Attachments.removeAll(except: kept) }
        }
        guard let data = try? Data(contentsOf: Self.file),
              var saved = try? JSONDecoder().decode([Turn].self, from: data) else { return }
        // The task did not survive the restart.
        for i in saved.indices where saved[i].outcome == .working {
            saved[i].outcome = .failed("Glide closed before this finished.")
            for s in saved[i].steps.indices where saved[i].steps[s].state == .running { saved[i].steps[s].state = .stopped }
        }
        turns = Array(saved.suffix(Self.keep))
    }

    private func save() {
        guard persistent else { return }
        saving?.cancel()
        let snapshot = Array(turns.suffix(Self.keep))
        let previous = saving, url = Self.file
        // Off the main thread: long prompts make a large file. Waiting for the last write keeps them in order.
        saving = Task.detached(priority: .utility) { [snapshot] in
            await previous?.value
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            if snapshot.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else if let data = try? JSONEncoder().encode(snapshot) {
                try? FileManager.default.createDirectory(at: Journal.home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func asked(_ request: String, attachments: [Attachment] = []) {
        if open == nil { live = Live() }
        let text = spokenText(request, limit: .max)
        turns.append(Turn(request: text, spoken: request.hasPrefix("(spoken)") || request.hasPrefix("(heard hands-free)"),
                          attachments: attachments.isEmpty ? nil : attachments))
        if request.hasPrefix("(heard hands-free)") { turns[turns.count - 1].overheard = true }
        if turns.count > 200 { turns.removeFirst() }
    }

    func step(_ what: String, said: Bool = false) {
        let step = Step(text: what, said: said)
        guard let i = open, turns[i].steps.last != step else { return }
        append(step, to: i)
        // Streamed text has arrived whole as a said step, or belonged to an attempt that was dropped.
        live.text = ""
        live.status = nil
    }

    func toolStarted(id: String, what: String, command: String?) {
        guard let i = open else { return }
        append(Step(text: what, said: false, id: id, state: earlyEnds.removeValue(forKey: id) ?? .running), to: i)
        live.text = ""
        live.status = nil
        guard let command else { return }
        shell[id] = Shell(command: String(command.prefix(Activity.outputLimit)))
        shellOrder.append(id)
        if shellOrder.count > Self.shellKept { shell[shellOrder.removeFirst()] = nil }
    }

    func toolEnded(id: String, failed: Bool, output: String?) {
        guard let i = open else { return }
        if let output, shell[id] != nil { shell[id]?.output = output }
        guard let s = turns[i].steps.lastIndex(where: { $0.id == id }) else {
            if earlyEnds.count < 20 { earlyEnds[id] = failed ? .failed : .done }
            return
        }
        guard turns[i].steps[s].state == .running else { return }
        turns[i].steps[s].state = failed ? .failed : .done
    }

    func streamed(thinking: String, text: String) {
        guard open != nil else { return }
        if !thinking.isEmpty { live.thinking = String((live.thinking + thinking).suffix(Self.thinkingLimit)) }
        // The start of a reply is what is read first; the whole of it arrives as a step anyway.
        if !text.isEmpty, live.text.count < Self.textLimit { live.text = String((live.text + text).prefix(Self.textLimit)) }
        live.status = nil
    }

    func planned(_ entries: [String]) {
        guard open != nil else { return }
        live.plan = Array(entries.prefix(30))
    }

    func retrying(_ line: String) {
        guard open != nil else { return }
        live.status = line
    }

    func stopRequested() {
        guard open != nil else { return }
        live.stopping = true
    }

    private func append(_ step: Step, to i: Int) {
        if turns[i].steps.count >= Self.stepsPerTurn { turns[i].steps.removeFirst() }
        turns[i].steps.append(step)
    }

    func ended(_ outcome: Turn.Outcome) {
        guard let last = open else { return }
        // The final message also arrives as the last thing said.
        if case .replied(let text) = outcome, turns[last].steps.last == Step(text: text.trimmingCharacters(in: .whitespacesAndNewlines), said: true) {
            turns[last].steps.removeLast()
        }
        var finished = false
        if case .replied(let text) = outcome { finished = text != "Stopped." }
        // A follow-up sent while a task runs joins that task, so one ending closes them all.
        for i in turns.indices where turns[i].outcome == .working {
            for s in turns[i].steps.indices where turns[i].steps[s].state == .running {
                turns[i].steps[s].state = finished ? .done : .stopped
            }
            if i != last { turns[i].outcome = .replied("Continued below") }
        }
        turns[last].outcome = outcome
        live = Live()
        earlyEnds = [:]
    }

    func notice(_ text: String) {
        turns.append(Turn(request: text, spoken: false, outcome: .replied(""), notice: true))
    }

    /// Also deletes the pictures the chat's messages carried.
    func clear() {
        if persistent {
            let files = turns.flatMap { $0.attachments ?? [] }.map(\.file)
            Task.detached(priority: .utility) { Attachments.remove(files) }
        }
        turns = []
        live = Live()
        shell = [:]
        shellOrder = []
        earlyEnds = [:]
    }

    var isWorking: Bool { open != nil }

    private var open: Int? { turns.lastIndex { $0.outcome == .working } }
}

/// The model picker in the chat header: Claude's models, and Antigravity and the custom model once set up.
enum ChatModel {
    struct Option: Equatable {
        let id: String
        let title: String
    }

    static let claude = [Option(id: "sonnet", title: "Sonnet"), Option(id: "haiku", title: "Haiku"), Option(id: "opus", title: "Opus"),
                         Option(id: ModelTier.opusPlan, title: "Opus plan")]
    static let antigravity = Option(id: "antigravity", title: "Antigravity")
    static let custom = Option(id: "custom", title: "Custom model")
    static let codex = Option(id: "codex", title: "ChatGPT (beta)")

    static func current(provider: String, model: String, lastChoice: Provider?) -> String {
        if provider == "custom" { return custom.id }
        if provider == "codex" { return codex.id }
        if provider == "antigravity" || (provider == "auto" && lastChoice == .antigravity) { return antigravity.id }
        return model
    }

    static func options(current: String, antigravityInstalled: Bool, customReady: Bool, codexReady: Bool = false) -> [Option] {
        claude + (antigravityInstalled || current == antigravity.id ? [antigravity] : [])
            + (customReady || current == custom.id ? [custom] : [])
            + (codexReady || current == codex.id ? [codex] : [])
    }

    static func title(of id: String) -> String {
        (claude + [antigravity, custom, codex]).first { $0.id == id }?.title ?? id.capitalized
    }

    /// What to save for a choice. A Claude model keeps Automatic only while Automatic is using Claude.
    static func choose(_ id: String, provider: String, lastChoice: Provider?) -> (provider: String, model: String?) {
        if id == antigravity.id || id == custom.id || id == codex.id { return (id, nil) }
        let staysAutomatic = provider == "auto" && lastChoice != .antigravity
        return (staysAutomatic ? "auto" : "claude", id)
    }
}

/// Talking to Glide from the chat window. The app owns the microphone; this is what the window shows of it.
@MainActor
final class ChatVoice: ObservableObject {
    @Published var on = false
    @Published var listening = false
    @Published var partial = ""
    var toggle: () -> Void = {}
    /// Throws away what was said so far.
    var cancel: () -> Void = {}
}

/// Help > Things to try asks Chat to show its examples, also when the chat already has messages.
@MainActor
final class ChatExamples: ObservableObject {
    static let shared = ChatExamples()
    @Published var shown = false
}

/// The message being written, with the pictures added to it so far.
@MainActor
final class ChatDraft: ObservableObject {
    @Published var text = ""
    @Published private(set) var pictures: [Attachment] = []
    /// Pictures still being read and shrunk.
    @Published private(set) var preparing = 0
    @Published private(set) var problem: String?

    var room: Int { max(0, Attachments.limit - pictures.count - preparing) }
    /// Nothing written or added yet, so a restart for an update loses nothing.
    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pictures.isEmpty && preparing == 0 }

    func add(_ sources: [Attachments.Source], region: CGRect? = nil) {
        queue(sources.map { source in { source } }, region: region)
    }

    /// Dropped items: files, or picture data such as one dragged out of a browser.
    func add(_ providers: [NSItemProvider]) {
        let pictures = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) || $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        queue(pictures.map { provider in { try await within(10, "That file could not be read. Try again.") { try await Self.source(of: provider) } } },
              region: nil)
    }

    /// Reads and shrinks the pictures one after another, so they keep the order they were chosen in. Each step has a
    /// time limit: a file that never arrives must not leave Send disabled.
    private func queue(_ loads: [() async throws -> Attachments.Source], region: CGRect?) {
        problem = loads.count > room ? "A message can carry up to \(Attachments.limit) files." : nil
        let taken = Array(loads.prefix(room))
        preparing += taken.count
        Task { @MainActor in
            for load in taken {
                defer { preparing -= 1 }
                do {
                    let source = try await load()
                    let file = try await within(20, "Adding that file took too long. Try again.") { try await Attachments.prepare(source) }
                    var added = Attachment(file: file, region: region)
                    if !added.isPicture, case .file(let url) = source { added.name = url.lastPathComponent }
                    let files = pictures.map(\.file) + [file]
                    guard await Task.detached(operation: { Attachments.pdfsFit(files) }).value else {
                        Attachments.remove([file])
                        throw GlideError("Together those PDFs are too large. Use up to \(Attachments.maxPDFPages) pages and 20 MB in one message.")
                    }
                    pictures.append(added)
                } catch {
                    problem = error.localizedDescription
                }
            }
        }
    }

    private static func source(of provider: NSItemProvider) async throws -> Attachments.Source {
        let source: Attachments.Source? = if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            await withCheckedContinuation { c in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in c.resume(returning: url.map { .file($0) }) }
            }
        } else {
            await withCheckedContinuation { c in
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in c.resume(returning: data.map { .data($0) }) }
            }
        }
        guard let source else { throw GlideError("Glide can't read that file. Add a picture, a PDF or a text file.") }
        return source
    }

    func remove(_ picture: Attachment) {
        pictures.removeAll { $0 == picture }
        problem = nil
        Task.detached(priority: .utility) { Attachments.remove([picture.file]) }
    }

    /// For a message spoken in Chat: the pictures go with it and the typed text stays.
    func takePictures() -> [Attachment] {
        defer {
            pictures = []
            problem = nil
        }
        return pictures
    }

    /// The pictures now belong to the message that was sent.
    func sent() {
        text = ""
        pictures = []
        problem = nil
    }
}

struct ChatView: View {
    @ObservedObject var log: ChatLog
    /// Returns false when the message could not be taken, so the draft is kept.
    var send: (String, [Attachment]) -> Bool
    var newConversation: () -> Void
    /// Called with the new model's name once the choice is saved.
    var modelChanged: (String) -> Void = { _ in }
    @ObservedObject var voice: ChatVoice
    var stop: () -> Void = {}
    /// Docks the window down the side of the screen, or puts it back.
    var toggleSide: () -> Void = {}
    @ObservedObject var draft = ChatDraft()
    var markArea: () -> Void = {}
    @State private var dropping = false
    @ObservedObject private var examples = ChatExamples.shared
    @State private var confirmingClear = false
    @State private var pin = ScrollPin()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Theme.key) private var theme = Theme.standard
    @AppStorage("chatOnSide") private var onSide = false
    @AppStorage("model") private var model = "sonnet"
    @AppStorage("provider") private var provider = "auto"
    @AppStorage("customURL") private var customURL = ""
    @AppStorage("customModel") private var customModel = ""

    private var currentModel: String { ChatModel.current(provider: provider, model: model, lastChoice: Providers.lastChoice) }

    private var modelChoices: some View {
        let current = currentModel
        let options = ChatModel.options(current: current, antigravityInstalled: Providers.installedInUsualPlace("agy"),
                                        customReady: !customURL.isEmpty && !customModel.isEmpty,
                                        codexReady: Providers.installedInUsualPlace("codex"))
        return Picker("Model", selection: Binding(get: { current }, set: choose)) {
            ForEach(options, id: \.id) { Text($0.title).tag($0.id) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    private var modelPicker: some View {
        Menu {
            modelChoices
        } label: {
            Text("Model: \(ChatModel.title(of: currentModel))").font(.system(size: 13, weight: .semibold)).lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .frame(width: 150, alignment: .leading)
        // Changing the model under a running task would restart it.
        .disabled(log.isWorking)
        .help(log.isWorking ? "You can change the model once Glide has finished" : "The AI that does the work. Changing it starts fresh, with a short summary of this chat.")
        .accessibilityLabel("Model")
    }

    private func choose(_ id: String) {
        guard id != currentModel else { return }
        let saved = ChatModel.choose(id, provider: provider, lastChoice: Providers.lastChoice)
        provider = saved.provider
        if let next = saved.model { model = next }
        modelChanged(ChatModel.title(of: id))
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack(spacing: 8) {
                    modelPicker
                    Spacer()
                    headerButton(onSide ? "sidebar.right" : "rectangle.righthalf.inset.filled",
                                 onSide ? "Stop keeping Chat on the side" : "Keep on the side", action: toggleSide)
                    headerButton("square.and.pencil", "New chat") {
                        if log.turns.count > 1 { confirmingClear = true } else { newConversation() }
                    }
                    .disabled(log.turns.isEmpty)
                    .opacity(log.turns.isEmpty ? 0.4 : 1)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 46)
            if log.turns.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(theme.onInk)
                        .frame(width: 52, height: 52)
                        .background(theme.ink, in: Circle())
                        .padding(.bottom, 6)
                    Text("What should Glide do?").font(.system(size: 15, weight: .semibold))
                    Text("Hold \(Prefs.shortcutLabel) and talk, or type below. Everything Glide does shows up here.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 270)
                    exampleChips.padding(.top, 10)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Built once per update, not once per turn: it looks for agy on disk.
                let choices = AnyView(modelChoices)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 26) {
                            ForEach(log.turns) { turn in
                                let newest = turn.id == log.turns.last?.id
                                TurnView(turn: turn, newest: newest, retry: { _ = send(turn.resent, turn.attachments ?? []) },
                                         modelChoices: choices, working: log.isWorking,
                                         live: newest && turn.outcome == .working ? log.live : nil, shell: log.shell).id(turn.id)
                                    .transition(Motion.bubbleTransition(reduceMotion: reduceMotion))
                            }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .animation(Motion.bubble(reduceMotion: reduceMotion), value: log.turns.count)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(ScrollWatcher(pin: pin))
                    }
                    .onAppear { proxy.scrollTo("end") }
                    // A new request always pulls the view down. Steps and streamed text follow only while the user is
                    // already at the bottom, so scrolling up to read is never undone.
                    .onChange(of: log.turns.count) {
                        pin.pin()
                        scrollToEnd(proxy)
                    }
                    .onChange(of: log.live.text) { follow(proxy) }
                    .onChange(of: log.turns.last?.steps.count) { follow(proxy) }
                    .onChange(of: log.turns.last?.outcome) { follow(proxy) }
                }
            }
            if examples.shown, !log.turns.isEmpty { examplesStrip }
            if let plan = log.plan, let current = plan.current { PlanChecklist(plan: plan, current: current, working: log.isWorking) }
            if !draft.pictures.isEmpty || draft.preparing > 0 || draft.problem != nil { picturesStrip }
            if voice.on { voiceBar } else { composer }
        }
        .frame(minWidth: 340, minHeight: 360)
        .tint(theme.accent ?? .gray)
        .onDrop(of: [.fileURL, .image], isTargeted: $dropping) { providers in
            draft.add(providers)
            return true
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(theme.accent ?? Color.primary.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(Text(draft.room > 0 ? "Drop to add to your message" : "This message already has \(Attachments.limit) files")
                        .font(.system(size: 13, weight: .semibold)))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .confirmationDialog("Start a new chat?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("New chat", role: .destructive) { newConversation() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This chat is cleared.")
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        guard let animation = Motion.scroll(reduceMotion: reduceMotion) else { return proxy.scrollTo("end") }
        withAnimation(animation) { proxy.scrollTo("end") }
    }

    /// At most five times a second; a change skipped by that limit is followed once the gap has passed.
    private func follow(_ proxy: ScrollViewProxy) {
        guard pin.shouldFollow else { return }
        let now = Date()
        if ChatFollow.mayFollow(now: now, last: pin.lastFollow) {
            pin.lastFollow = now
            return scrollToEnd(proxy)
        }
        guard !pin.trailing else { return }
        pin.trailing = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(ChatFollow.interval * 1_000_000_000))
            pin.trailing = false
            follow(proxy)
        }
    }

    static let examples = ["Open Calculator", "Find a flight to Goa next Friday in Chrome", "Summarise the page I'm on"]

    private var exampleChips: some View {
        VStack(spacing: 6) {
            ForEach(ChatView.examples, id: \.self) { example in
                Button {
                    if send(example, []) { examples.shown = false }
                } label: {
                    Text(example)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: 280)
                        .frame(height: 30)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.press)
                .disabled(log.isWorking)
                .help("Send “\(example)”")
            }
        }
    }

    private var examplesStrip: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Things to try").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button { examples.shown = false } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.press)
                    .foregroundStyle(.secondary)
                    .help("Hide")
                    .accessibilityLabel("Hide things to try")
            }
            exampleChips
        }
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12)
    }

    private func headerButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30)
                .background(Color.primary.opacity(0.07), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.press)
        .help(label)
        .accessibilityLabel(label)
    }

    private var voiceBar: some View {
        VStack(spacing: 10) {
            Text(voice.listening ? (voice.partial.isEmpty ? "Listening. Tap when you're done" : voice.partial) : "Tap and talk")
                .font(.system(size: 12))
                .foregroundStyle(voice.listening && !voice.partial.isEmpty ? Color.primary : .secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .bottom)
            ZStack {
                Button(action: voice.toggle) {
                    Image(systemName: voice.listening ? "arrow.up" : "mic.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(theme.onInk)
                        .frame(width: 60, height: 60)
                        .background(theme.ink, in: Circle())
                        .overlay(Circle().strokeBorder(theme.ink.opacity(voice.listening ? 0.35 : 0), lineWidth: 6).padding(-6))
                        .contentShape(Circle())
                }
                .buttonStyle(.press)
                .accessibilityLabel(voice.listening ? "Send what you said" : "Start talking")
                HStack {
                    if voice.listening { modeButton("xmark", "Cancel, send nothing") { voice.cancel() } } else { stopButton }
                    Spacer()
                    modeButton("keyboard", "Type instead") { voice.on = false }
                        // Leaving mid-sentence would strand an open microphone.
                        .disabled(voice.listening)
                        .opacity(voice.listening ? 0.4 : 1)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 18)
    }

    private func modeButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30)
                .background(Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.press)
        .help(label)
        .accessibilityLabel(label)
    }

    private var composer: some View {
            HStack(alignment: .bottom, spacing: 8) {
                addMenu
                // Not a multi-line TextField: that keeps its old wrapping width when the window is resized and cuts text off.
                // Only sizes the box, up to six lines, so a huge draft is not laid out twice.
                Text(draft.text.isEmpty ? " " : draft.text.prefix(2000) + " ")
                    .font(.system(size: 13))
                    .lineLimit(6)
                    .padding(.horizontal, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hidden()
                    .overlay(alignment: .topLeading) {
                        if draft.text.isEmpty {
                            Text(!draft.pictures.isEmpty ? "Say what to do"
                                 : log.turns.last?.outcome == .working ? "Add or change something" : "What should Glide do?")
                                .font(.system(size: 13)).foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        TextEditor(text: $draft.text)
                            .font(.system(size: 13))
                            .scrollContentBackground(.hidden)
                            .scrollIndicators(.never)
                            .accessibilityLabel("Message")
                            .onKeyPress(keys: [.return], phases: .down) { press in
                                guard !press.modifiers.contains(.shift) else { return .ignored }
                                submit()
                                return .handled
                            }
                    }
                    .padding(.leading, 3)
                    .padding(.vertical, 7)
                modeButton("mic.fill", "Talk instead") { voice.on = true }
                stopButton
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(empty ? Color.primary.opacity(0.4) : theme.onInk)
                        .frame(width: 30, height: 30)
                        .background(empty ? Color.primary.opacity(0.08) : theme.ink, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.press)
                .disabled(empty)
                .accessibilityLabel("Send")
            }
            .padding(6)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 21, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .padding(.top, 6)
    }

    /// Always in place, so the composer keeps its width; it works only while a task runs, and says when it is stopping.
    private var stopButton: some View {
        let stopping = log.live.stopping
        let active = log.stoppable && log.isWorking && !stopping
        return Button(action: stop) {
            ZStack {
                if stopping {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                }
            }
            .foregroundStyle(active ? Color.primary : Color.primary.opacity(0.4))
            .frame(width: 30, height: 30)
            .background(Color.primary.opacity(active ? 0.14 : 0.08), in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.press)
        .disabled(!active)
        .help(stopping ? "Stopping" : active ? "Stop" : "Nothing to stop")
        .accessibilityLabel(stopping ? "Stopping" : "Stop")
    }

    /// Also true while a picture is still being added, so a message never leaves without it.
    private var empty: Bool { draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.preparing > 0 }

    private func submit() {
        guard !empty, send(draft.text, draft.pictures) else { return }
        draft.sent()
    }

    private var addMenu: some View {
        Menu {
            Button("Add files…", action: pickFiles).disabled(draft.room == 0)
            Button("Mark an area on screen", action: markArea).disabled(draft.room == 0)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(draft.room == 0 ? "A message can carry up to \(Attachments.limit) files" : "Add a file, or mark an area on screen")
        .accessibilityLabel("Add a file")
    }

    /// Any file can be chosen: what is in it, not its name, decides whether a model can take it.
    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose up to \(draft.room) file\(draft.room == 1 ? "" : "s") to add to your message"
        panel.prompt = "Add"
        panel.begin { [draft] response in
            guard response == .OK else { return }
            MainActor.assumeIsolated { draft.add(panel.urls.map { .file($0) }) }
        }
    }

    /// The pictures waiting to go with the next message. Keeps one height whether they are loading or ready.
    private var picturesStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ForEach(draft.pictures, id: \.file) { picture in
                    PictureThumb(file: picture.file, name: picture.name, size: 52)
                        .overlay(alignment: .topTrailing) {
                            Button { draft.remove(picture) } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(theme.onInk)
                                    .frame(width: 18, height: 18)
                                    .background(theme.ink, in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.press)
                            .offset(x: 5, y: -5)
                            .help(picture.isPicture ? "Remove this picture" : "Remove this file")
                            .accessibilityLabel(picture.isPicture ? "Remove picture" : "Remove file")
                        }
                        .help(picture.region == nil ? picture.name ?? "Picture" : "Area you marked on screen")
                }
                ForEach(0..<draft.preparing, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 52, height: 52)
                        .overlay(ProgressView().controlSize(.small))
                        .accessibilityLabel("Adding file")
                }
                Spacer(minLength: 0)
            }
            .frame(height: draft.pictures.isEmpty && draft.preparing == 0 ? 0 : 58)
            if let problem = draft.problem {
                Text(problem)
                    .font(.system(size: 11.5)).foregroundStyle(.orange)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }
}

/// The plan Glide holds, pinned above the message box: where it is, and every step when opened.
struct PlanChecklist: View {
    let plan: TaskPlan
    let current: Int
    let working: Bool
    @AppStorage(Theme.key) private var theme = Theme.standard
    @State private var open = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let rowHeight: CGFloat = 20
    private static let listHeight: CGFloat = 160

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.disclosure(reduceMotion: reduceMotion)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Text("Step \(current + 1) of \(plan.steps.count)").font(.system(size: 12, weight: .semibold)).fixedSize()
                    Text(plan.goal).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(open ? "Hide the steps" : "Show every step")
            .accessibilityLabel("Plan: step \(current + 1) of \(plan.steps.count), \(plan.goal)")
            if open {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                                row(step, index: index).id(index)
                            }
                        }
                    }
                    .frame(height: min(CGFloat(plan.steps.count) * Self.rowHeight, Self.listHeight))
                    .onAppear { proxy.scrollTo(current, anchor: .center) }
                    .onChange(of: current) { proxy.scrollTo(current, anchor: .center) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private func row(_ step: TaskPlan.Step, index: Int) -> some View {
        HStack(spacing: 9) {
            icon(step, index: index).frame(width: 12)
            Text(step.text)
                .font(.system(size: 11.5))
                .foregroundStyle(index == current ? Color.primary : .secondary)
                .lineLimit(1).truncationMode(.tail)
        }
        .frame(height: Self.rowHeight)
        .help(step.note.map { "\(step.text)\n\($0)" } ?? step.text)
    }

    /// One symbol view for every state, so a step that finishes swaps its glyph in place.
    private func icon(_ step: TaskPlan.Step, index: Int) -> some View {
        let glyph: (name: String, size: CGFloat, weight: Font.Weight, tint: Color, label: String) = switch step.state {
        case .done: ("checkmark", 8.5, .bold, theme.accent ?? Color.secondary, "Done")
        case .blocked: ("exclamationmark", 9, .heavy, .orange, "Needs you")
        case .todo where index == current: (working ? "circle.dotted" : "circle", 10, .bold, theme.accent ?? Color.secondary, working ? "Now" : "Next")
        case .todo: ("circle", 5, .bold, .secondary, "To do")
        }
        return StateSymbol(name: glyph.name, key: step.state)
            .font(.system(size: glyph.size, weight: glyph.weight))
            .foregroundStyle(glyph.tint)
            .accessibilityLabel(glyph.label)
    }
}

/// A file from a chat message, small. Read off the main thread; a picture that is gone shows as an empty tile.
struct PictureThumb: View {
    let file: String
    var name: String?
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.08))
            .frame(width: size, height: size)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else if let name {
                    VStack(spacing: 3) {
                        Image(systemName: "doc.text").font(.system(size: size * 0.3))
                        Text(name).font(.system(size: 8)).lineLimit(1).truncationMode(.middle)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                } else {
                    Image(systemName: "photo").font(.system(size: size * 0.3)).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .task(id: file) { if name == nil { image = await Attachments.thumbnail(file) } }
            .accessibilityLabel(name ?? "Picture")
    }
}

private struct TurnView: View {
    let turn: ChatLog.Turn
    let newest: Bool
    var retry: () -> Void
    /// The chat header's model list, so a limit or plan error can be fixed where it is shown.
    let modelChoices: AnyView
    /// A task is running somewhere in the chat.
    let working: Bool
    /// What the running task streams, for the newest turn while it works.
    let live: ChatLog.Live?
    let shell: [String: ChatLog.Shell]
    @AppStorage(Theme.key) private var theme = Theme.standard
    @State private var showsThinking = false
    @State private var openCommands: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder private func fixes(_ why: String) -> some View {
        HStack(spacing: 8) {
            switch FriendlyError.fix(for: why) {
            case .signIn:
                Button("Sign in") { ClaudeTerminal.run([]) }.controlSize(.small)
                Button("Try again", action: retry).controlSize(.small)
            case .update:
                Button("Update now") { ClaudeTerminal.run(["update"]) }.controlSize(.small)
                Button("Try again", action: retry).controlSize(.small)
            case .changeModel:
                Menu("Change model") { modelChoices }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .fixedSize()
                    // Changing the model under a running task would restart it, as in the header.
                    .disabled(working)
            case .tryAgain:
                Button("Try again", action: retry).controlSize(.small)
            }
        }
    }

    var body: some View {
        if turn.notice == true {
            Text(turn.request)
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        } else {
            exchange
        }
    }

    /// Whole seconds since the request, ticking once a second only while this turn is working and on screen.
    private var elapsed: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = Int(max(0, context.date.timeIntervalSince(turn.startedAt)))
            Text(Elapsed.label(TimeInterval(seconds)))
                .font(.system(size: 12)).foregroundStyle(.tertiary)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: seconds)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var hasThoughts: Bool { !(live?.thinking.isEmpty ?? true) || !(live?.plan.isEmpty ?? true) }

    /// Folded by default: most people only want to know it is thinking, not read along.
    private var thinking: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(Motion.disclosure(reduceMotion: reduceMotion)) { showsThinking.toggle() }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(showsThinking ? 90 : 0))
                        .frame(width: 12)
                    Text(live?.plan.isEmpty == false ? "Plan and thinking" : "Thinking").font(.system(size: 11.5))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsThinking ? "Hide thinking" : "Show thinking")
            if showsThinking, let live {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(live.plan.enumerated()), id: \.offset) { _, entry in
                        Text("• \(entry)").font(.system(size: 11.5))
                    }
                    if !live.thinking.isEmpty {
                        Text(live.thinking).font(.system(size: 11.5)).italic()
                    }
                }
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 21)
                .transition(.opacity)
            }
        }
    }

    private func stepRow(_ step: ChatLog.Step, current: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            stateIcon(step, current: current)
            Text(step.text).font(.system(size: 11.5)).foregroundStyle(current || step.state == .running ? Color.primary : .secondary)
        }
    }

    /// The icon keeps one width in every state, so a step that finishes does not move its text.
    /// One symbol view for every state, so a step that finishes swaps its glyph in place and bounces once.
    private func stateIcon(_ step: ChatLog.Step, current: Bool) -> some View {
        let accent = theme.accent ?? Color.secondary
        let glyph: (name: String, size: CGFloat, weight: Font.Weight, tint: Color, label: String?) = switch step.state {
        case .running: ("circle.dotted", 10, .bold, accent, "Running")
        case .done: ("checkmark", 8.5, .bold, accent, "Done")
        case .failed: ("exclamationmark", 9, .heavy, .orange, "Did not work")
        case .stopped: ("minus", 8.5, .bold, .secondary, "Stopped")
        case nil: (current ? "circle.dotted" : "circle.fill", current ? 10 : 5, .bold, accent, nil)
        }
        return StateSymbol(name: glyph.name, key: step.state)
            .font(.system(size: glyph.size, weight: glyph.weight))
            .foregroundStyle(glyph.tint)
            .accessibilityLabel(glyph.label ?? "")
            .help(step.state == .failed ? "This step did not work. Glide tries another way." : "")
            .frame(width: 12)
    }

    /// A shell command, folded to its step line; open, it shows the command and the end of what it printed.
    private func commandCard(_ step: ChatLog.Step, id: String, _ command: ChatLog.Shell) -> some View {
        let open = openCommands.contains(id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(Motion.disclosure(reduceMotion: reduceMotion)) {
                    if open { openCommands.remove(id) } else { openCommands.insert(id) }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    stateIcon(step, current: false)
                    Text(step.text).font(.system(size: 11.5))
                        .foregroundStyle(step.state == .running ? Color.primary : .secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(open ? "Hide the command" : "Show the command and what it printed")
            .accessibilityLabel(open ? "Hide the command" : "Show the command")
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    Text("$ " + command.command)
                    if let output = command.output {
                        Text(output).foregroundStyle(.secondary)
                    } else {
                        Text(step.state == .running ? "Running…" : "No output").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11, design: .monospaced))
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.leading, 21)
                .transition(.opacity)
            }
        }
    }

    private var exchange: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let pictures = turn.attachments, !pictures.isEmpty {
                HStack(spacing: 6) {
                    Spacer(minLength: 48)
                    ForEach(pictures, id: \.file) { picture in
                        PictureThumb(file: picture.file, name: picture.name, size: 56)
                            .help(picture.region == nil ? picture.name ?? "Picture you added" : "Area you marked on screen")
                    }
                }
            }
            HStack(alignment: .top) {
                Spacer(minLength: 48)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if turn.spoken {
                        Image(systemName: "waveform").font(.system(size: 10)).opacity(0.75).accessibilityLabel("Spoken")
                    }
                    // Only the bubble is clipped: laying out a huge text would stall the window.
                    Text(spokenText(turn.request, limit: 4000)).textSelection(.enabled)
                }
                .font(.system(size: 13))
                .lineSpacing(2)
                .foregroundStyle(theme.accent == nil ? Color.primary : .white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(theme.accent ?? Color.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            if waitingForReply {
                ThinkingPlaceholder(animating: live?.stopping != true)
            } else if !turn.steps.isEmpty || hasThoughts || !(live?.text.isEmpty ?? true) {
                VStack(alignment: .leading, spacing: 8) {
                    if hasThoughts { thinking }
                    ForEach(Array(turn.steps.enumerated()), id: \.offset) { index, step in
                        let current = newest && turn.outcome == .working && index == turn.steps.count - 1
                        Group {
                            if step.said {
                                Text(MarkdownCache.shared.text(step.text))
                                    .font(.system(size: 12.5)).lineSpacing(3).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.vertical, 3)
                            } else if let id = step.id, let command = shell[id], !command.command.isEmpty {
                                commandCard(step, id: id, command)
                            } else {
                                stepRow(step, current: current)
                            }
                        }
                        .transition(Motion.rowTransition(reduceMotion: reduceMotion))
                    }
                    // The same renderer as the finished reply, so the text does not change shape when the task ends.
                    if let text = live?.text, !text.isEmpty {
                        Text(markdown(text))
                            .font(.system(size: 12.5)).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 3)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            switch turn.outcome {
            case .working:
                // A follow-up joins the running task, so only the newest message shows the spinner.
                if newest {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.small)
                        Text(live?.stopping == true ? "Stopping" : live?.status ?? "Working")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                        elapsed
                    }
                    .padding(.leading, 4)
                }
            case .replied(let text):
                Text(MarkdownCache.shared.text(text)).font(.system(size: 13)).lineSpacing(3).textSelection(.enabled)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .failed(let why):
                VStack(alignment: .leading, spacing: 8) {
                    Label(why, systemImage: "exclamationmark.circle").font(.system(size: 12.5)).foregroundStyle(.red)
                        .textSelection(.enabled)
                    fixes(why)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        // Only the newest running turn animates, so reading or scrolling old turns never moves anything.
        .animation(newest && turn.outcome == .working ? Motion.row(reduceMotion: reduceMotion) : nil, value: turn.steps.count)
        .animation(newest && turn.outcome == .working ? Motion.row(reduceMotion: reduceMotion) : nil, value: live?.text.isEmpty ?? true)
    }

    /// Thinking, with nothing to show yet: the placeholder stands in for the reply's box.
    private var waitingForReply: Bool {
        newest && turn.outcome == .working && turn.steps.isEmpty && !hasThoughts && (live?.text.isEmpty ?? true)
    }
}

@MainActor
final class ChatWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func windowWillClose(_ notification: Notification) {
        if voice.listening { voice.cancel() }
        ChatExamples.shared.shown = false
        // Closing Chat never stops the work.
        if ChatLog.shared.isWorking { closedWhileWorking() }
    }
    /// Set by the app to say the task goes on.
    var closedWhileWorking: @MainActor () -> Void = {}
    /// Set by the app: opens the layer for marking an area of the screen.
    var markArea: @MainActor () -> Void = {}
    private let send: (String, [Attachment]) -> Bool
    private let newConversation: () -> Void
    private let modelChanged: (String) -> Void
    private let voice: ChatVoice
    private let stop: () -> Void
    let draft = ChatDraft()
    private var pasteMonitor: Any?

    var isVisible: Bool { window?.isVisible == true }

    /// A marked area, added to the message being written.
    func attach(_ image: CGImage, region: CGRect) {
        draft.add([.image(image)], region: region)
        show()
    }

    /// ⌘V with a picture, or a picture, PDF or text file, on the clipboard adds it; anything else pastes as usual.
    /// True when the key press was such a paste and has been handled.
    private func pasted(_ event: NSEvent) -> Bool {
        guard event.window === window, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "v" else { return false }
        let board = NSPasteboard.general
        let files = board.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier, UTType.pdf.identifier, UTType.text.identifier],
        ]) as? [URL] ?? []
        if !files.isEmpty {
            draft.add(files.map { .file($0) })
            return true
        }
        // Copied text wins: a web page copy often carries a picture of itself too.
        guard board.string(forType: .string) == nil, let data = board.data(forType: .png) ?? board.data(forType: .tiff) else { return false }
        draft.add([.data(data)])
        return true
    }

    init(voice: ChatVoice, send: @escaping (String, [Attachment]) -> Bool, newConversation: @escaping () -> Void, modelChanged: @escaping (String) -> Void,
         stop: @escaping () -> Void) {
        self.voice = voice
        self.send = send
        self.newConversation = newConversation
        self.modelChanged = modelChanged
        self.stop = stop
        super.init()
    }

    func hide() {
        window?.orderOut(nil)
    }

    /// While Glide clicks, its clicks must reach the app underneath the panel.
    func setPassThrough(_ on: Bool) {
        window?.ignoresMouseEvents = on
    }

    /// Down the right edge of the screen, on top of the work.
    private func dock() {
        guard let window, let area = (NSScreen.main ?? window.screen)?.visibleFrame else { return }
        window.level = .floating
        window.setFrame(NSRect(x: area.maxX - 388, y: area.minY + 8, width: 380, height: area.height - 16), display: true)
    }

    /// The user's choice, from the chat header: on the side and on top, or an ordinary window.
    private func toggleSide() {
        Prefs.chatOnSide.toggle()
        guard let window else { return }
        if Prefs.chatOnSide { return dock() }
        window.level = .normal
        window.setContentSize(NSSize(width: 400, height: 560))
        window.center()
    }

    /// Shows the current conversation. Changes nothing else, and leaves the window where it is if already open.
    func show() {
        if window == nil {
            let size = NSRect(x: 0, y: 0, width: 400, height: 560)
            let w = NSWindow(contentRect: size, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: ChatView(log: .shared, send: send, newConversation: newConversation, modelChanged: modelChanged, voice: voice, stop: stop,
                                                        toggleSide: { [weak self] in self?.toggleSide() }, draft: draft,
                                                        markArea: { [weak self] in self?.markArea() }))
            pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.pasted(event) ?? false } ? nil : event
            }
            host.frame = size
            w.contentView = host
            w.contentMinSize = NSSize(width: 340, height: 360)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "Glide Chat"
            w.isReleasedWhenClosed = false
            // Opens on the current Space, also over a full-screen app.
            w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            w.delegate = self
            w.makeTranslucent(.underWindowBackground)
            w.center()
            window = w
        }
        if !isVisible, Prefs.chatOnSide { dock() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
