import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Parsed chat text, kept so a redraw with the same text does not parse it again.
final class MarkdownCache: @unchecked Sendable {
    /// More than a turn's step cap: a turn draws all its steps in order, so a smaller cache would miss every one.
    static let shared = MarkdownCache(limit: 512)
    private let limit: Int
    private let parse: (String) -> AttributedString
    private let lock = NSLock()
    private var parsed: [String: AttributedString] = [:]
    private var order: [String] = []

    init(limit: Int, parse: @escaping (String) -> AttributedString = markdown) {
        self.limit = limit
        self.parse = parse
    }

    var count: Int { lock.withLock { parsed.count } }

    func text(_ source: String) -> AttributedString {
        if let hit = lock.withLock({ parsed[source] }) { return hit }
        let result = parse(source)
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
/// The shared log is saved to disk so a restart keeps the chat; "New chat" moves it to the past chats.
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
        /// Paths of the files the task wrote, for the buttons under its reply.
        var files: [String]?

        /// What Retry sends: an overheard request stays one.
        var resent: String { overheard == true ? "(heard hands-free) " + request : request }

        /// Glide did something before this ended, so sending it again could do that twice. A step that failed or was
        /// stopped may have taken effect too.
        var mayBePartlyDone: Bool { steps.contains { !$0.said } }

        private enum CodingKeys: String, CodingKey { case request, spoken, steps, outcome, notice, attachments, overheard, files }
    }

    struct Step: Equatable, Codable {
        enum State: String, Codable {
            case running, done, failed, stopped

            /// What VoiceOver says for it.
            var label: String {
                switch self {
                case .running: "Running"
                case .done: "Done"
                case .failed: "Did not work"
                case .stopped: "Stopped"
                }
            }
        }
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

    static let shared = ChatLog(file: Journal.home.appendingPathComponent("chat.json"))
    @Published private(set) var turns: [Turn] = [] {
        didSet { save() }
    }
    @Published private(set) var live = Live()
    /// A task the agent runs, which Stop can end. A one-step action shows as working too but cannot be stopped.
    @Published var stoppable = false
    @Published private(set) var shell: [String: Shell] = [:]
    /// The open plan Glide holds, shown as a checklist; nil when there is none.
    @Published var plan: TaskPlan?
    /// Requests that run once the current one is done, set by the app and shown above the message box.
    @Published var waiting: [TaskQueue.Item] = []
    private var shellOrder: [String] = []
    /// Calls whose end arrived before their start.
    private var earlyEnds: [String: Step.State] = [:]

    private static let keep = 100
    static let stepsPerTurn = 200
    static let thinkingLimit = 8000
    static let textLimit = 20_000
    private static let shellKept = 40
    /// Where the chat is saved, with its attachments in a folder beside it; nil keeps it in memory only.
    private let file: URL?
    private var past: URL? { file?.deletingLastPathComponent().appendingPathComponent("chats") }
    private var saving: Task<Void, Never>?
    /// One write at a time, in order.
    private static let disk = DispatchQueue(label: "glide.chat.save", qos: .utility)

    init(file: URL? = nil) {
        guard let file, FileManager.default.fileExists(atPath: file.path) else {
            self.file = file
            if let file { Self.tidy([], file) }
            return
        }
        let (saved, state) = Self.read(file)
        // Saving over a file that could not be read would lose it, so this chat stays in memory only.
        self.file = state == .unreadable ? nil : file
        // The task did not survive the restart.
        turns = Array(Self.settled(saved, as: .failed("Glide closed before this finished.")).suffix(Self.keep))
        if state == .whole { Self.tidy(turns, file) }
        if state == .unreadable {
            notice("Glide can't read the file this chat is kept in, so new messages here will be gone when Glide closes. Quit Glide and open it again to try once more.")
        }
    }

    private enum Saved { case whole, salvaged, unreadable }

    /// One turn of a damaged chat: nil when it cannot be understood, so the others can still be kept.
    private struct Salvaged: Decodable {
        let turn: Turn?
        init(from decoder: Decoder) { turn = try? Turn(from: decoder) }
    }

    private nonisolated static func read(_ file: URL) -> ([Turn], Saved) {
        guard let data = try? Data(contentsOf: file) else { return ([], .unreadable) }
        if let turns = try? JSONDecoder().decode([Turn].self, from: data) { return (turns, .whole) }
        let good = (try? JSONDecoder().decode([Salvaged].self, from: data))?.compactMap(\.turn) ?? []
        guard DamagedFile.setAside(file) else { return (good, .unreadable) }
        // At once: nothing else is written until the chat changes, and Glide may quit before that.
        if !good.isEmpty { write(good, to: file) }
        return (good, .salvaged)
    }

    private static func tidy(_ turns: [Turn], _ file: URL) {
        let kept = Set(turns.flatMap { $0.attachments ?? [] }.map(\.file))
        disk.async { PastChats.tidyAttachments(besides: kept, chat: file) }
    }

    /// Turns whose task is no longer running.
    private static func settled(_ turns: [Turn], as outcome: Turn.Outcome) -> [Turn] {
        turns.map { turn in
            guard turn.outcome == .working else { return turn }
            var turn = turn
            turn.outcome = outcome
            for s in turn.steps.indices where turn.steps[s].state == .running { turn.steps[s].state = .stopped }
            return turn
        }
    }

    private func save() {
        // A change while a save waits goes out with it, so a steady stream of changes is still written.
        guard let file, saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, !Task.isCancelled else { return }
            self.saving = nil
            let snapshot = Array(self.turns.suffix(Self.keep))
            // Off the main thread: long prompts make a large file.
            Self.disk.async { Self.write(snapshot, to: file) }
        }
    }

    /// Writes a waiting change now, before Glide quits.
    func flush() {
        guard let file else { return }
        let snapshot = saving == nil ? nil : Array(turns.suffix(Self.keep))
        saving?.cancel()
        saving = nil
        Self.disk.sync { if let snapshot { Self.write(snapshot, to: file) } }
    }

    @discardableResult
    private nonisolated static func write(_ turns: [Turn], to file: URL) -> Bool {
        guard !turns.isEmpty else { return (try? FileManager.default.removeItem(at: file)) != nil }
        guard let data = try? JSONEncoder().encode(turns) else { return false }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return (try? data.write(to: file, options: .atomic)) != nil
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
        // A reply cut off half way stays readable.
        let cutOff = live.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !finished, !cutOff.isEmpty, turns[last].steps.last(where: \.said)?.text != cutOff {
            append(Step(text: cutOff, said: true), to: last)
        }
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

    /// A file the task has written.
    func wrote(_ path: String) {
        guard let i = open, turns[i].files?.contains(path) != true, turns[i].files?.count ?? 0 < 5 else { return }
        turns[i].files = (turns[i].files ?? []) + [path]
    }

    /// Set while a past chat is being opened, so that moving this one to the past chats does not push it out.
    var reopening: PastChat.ID?

    /// Starts an empty chat. This one moves to the past chats, with its attachments.
    func clear() {
        if let past {
            let ended = Array(Self.settled(turns, as: .replied("Stopped.")).suffix(Self.keep))
            Self.disk.async { [reopening] in PastChats.add(ended, in: past, reopening: reopening) }
        }
        turns = []
        live = Live()
        shell = [:]
        shellOrder = []
        earlyEnds = [:]
    }

    func pastChats() async -> [PastChat] {
        guard let past else { return [] }
        return await withCheckedContinuation { done in Self.disk.async { done.resume(returning: PastChats.load(in: past)) } }
    }

    func deletePast(_ chat: PastChat) {
        guard let past else { return }
        Self.disk.async { PastChats.remove(chat.id, in: past) }
    }

    /// Makes a past chat the current one again. Only over an empty chat, so nothing is lost.
    func resume(_ chat: PastChat) {
        guard turns.isEmpty, let file, let past else { return }
        turns = chat.turns
        Self.disk.async {
            // The past copy goes only once this one is safe on disk.
            if Self.write(chat.turns, to: file) { PastChats.remove(chat.id, in: past, keepingFiles: true) }
        }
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
    /// Goes up when the message box should take the keyboard.
    @Published private(set) var focusAsked = 0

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
        problem = loads.count > room ? "You can add up to \(Attachments.limit) files." : nil
        let taken = Array(loads.prefix(room))
        preparing += taken.count
        Task { @MainActor in
            for load in taken {
                defer { preparing -= 1 }
                do {
                    let source = try await load()
                    let file = try await within(20, "Adding that file took too long. Try again.") { try await Attachments.prepare(source) }
                    var added = Attachment(file: file, region: region)
                    if !added.isPicture { added = Attachment(file: file, name: source.name) }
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
        guard let source else { throw Attachments.unreadable }
        return source
    }

    /// Puts an earlier message back to be changed and sent as a new one. Its files are copied, because removing one here
    /// must not take it from the old message.
    func edit(_ message: String, _ attached: [Attachment]) {
        guard isEmpty else { return }
        text = message
        problem = nil
        focusAsked += 1
        let taken = Array(attached.prefix(room))
        preparing += taken.count
        Task { @MainActor in
            for old in taken {
                defer { preparing -= 1 }
                let copy = await Task.detached { Attachments.duplicate(old.file) }.value
                if let copy {
                    pictures.append(Attachment(file: copy, region: old.region, name: old.name))
                } else {
                    problem = "A file from that message is gone. Add it again if you need it."
                }
            }
        }
    }

    func dismissProblem() { problem = nil }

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

/// Steps through earlier requests with the Up and Down arrows, from an empty message box. It only fills the box.
struct RequestRecall {
    private var requests: [String] = []
    private var at: Int?

    /// The last 50 requests the user made, newest first and each once. Overheard ones may be someone else's words.
    static func requests(in turns: [ChatLog.Turn]) -> [String] {
        var seen: Set<String> = []
        return Array(turns.reversed().filter { $0.notice != true && $0.overheard != true && seen.insert($0.request).inserted }.map(\.request).prefix(50))
    }

    /// The text to show instead of `text`, or nil when Up is an ordinary key: the user wrote or changed something.
    mutating func older(than text: String, in list: () -> [String]) -> String? {
        if text.isEmpty {
            requests = list()
            at = requests.isEmpty ? nil : 0
        } else if let i = shown(text) {
            at = min(i + 1, requests.count - 1)
        } else {
            return nil
        }
        return at.map { requests[$0] }
    }

    /// Past the newest one comes the empty box again.
    mutating func newer(than text: String) -> String? {
        guard let i = shown(text) else { return nil }
        at = i > 0 ? i - 1 : nil
        return at.map { requests[$0] } ?? ""
    }

    private func shown(_ text: String) -> Int? {
        at.flatMap { requests.indices.contains($0) && requests[$0] == text ? $0 : nil }
    }
}

/// The saved tasks offered while the message is a slash and part of a name.
enum SlashTasks {
    static func matching(_ draft: String, in tasks: [SavedTask]) -> [SavedTask] {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isNewline) else { return [] }
        let words = draft.dropFirst().split(whereSeparator: \.isWhitespace)
        return Array(tasks.filter { task in words.allSatisfy { task.name.localizedCaseInsensitiveContains($0) } }.prefix(6))
    }
}

/// The text field in the message box. A TextEditor puts a dropped file's path in the text instead of letting the chat take it.
struct MessageField: NSViewRepresentable {
    @Binding var text: String
    var focusAsked = 0
    var submit: () -> Void
    var addFiles: ([URL]) -> Void
    var requests: () -> [String] = { [] }
    var listKey: (Field.ListKey) -> Bool = { _ in false }

    final class Field: NSTextView {
        enum Return { case send, ignore, type }
        enum ListKey { case up, down, choose, close }
        var submit: () -> Void = {}
        var addFiles: ([URL]) -> Void = { _ in }
        /// Earlier requests for the Up arrow, newest first.
        var requests: () -> [String] = { [] }
        /// The open list of saved tasks gets these keys first; true when it used one.
        var listKey: (ListKey) -> Bool = { _ in false }
        private var recall = RequestRecall()

        /// Text only, so a dragged file or picture falls through to the chat's own drop area.
        override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }

        /// For a file dragged from an app that also gives its name as text.
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            guard !files.isEmpty else { return super.performDragOperation(sender) }
            addFiles(files)
            return true
        }

        /// What a key press does when it is Return or keypad Enter; nil for any other key.
        func returnKey(_ event: NSEvent) -> Return? {
            guard [36, 76].contains(event.keyCode) else { return nil }
            // While an input method composes text, Return picks its candidate.
            if hasMarkedText() || event.modifierFlags.contains(.shift) { return .type }
            return event.isARepeat ? .ignore : .send
        }

        /// Arrows, Return and Esc without a modifier, unless an input method needs them.
        private func plainKey(_ event: NSEvent) -> ListKey? {
            guard !hasMarkedText(), event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command]) else { return nil }
            switch event.keyCode {
            case 126: return .up
            case 125: return .down
            case 36, 76: return event.isARepeat ? nil : .choose
            case 53: return .close
            default: return nil
            }
        }

        private func recalled(_ key: ListKey) -> String? {
            switch key {
            case .up: return recall.older(than: string, in: requests)
            case .down: return recall.newer(than: string)
            case .choose, .close: return nil
            }
        }

        override func keyDown(with event: NSEvent) {
            if let key = plainKey(event) {
                if listKey(key) { return }
                if let text = recalled(key) { return insertText(text, replacementRange: NSRange(location: 0, length: (string as NSString).length)) }
            }
            switch returnKey(event) {
            case .send: submit()
            case .ignore: break
            case .type, nil: super.keyDown(with: event)
            }
        }

        /// Ready to type when Chat opens and after "Type instead".
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            takeKeyboard()
        }

        func takeKeyboard() {
            // Not during SwiftUI's own update.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.window?.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        /// The text both sides last agreed on, so a redraw never overwrites text an input method is still composing.
        var synced = ""
        var focusAsked = 0
        /// The field's own, because clearing the text must also drop the undo steps that point into it.
        let undo = UndoManager()

        init(text: Binding<String>) { self.text = text }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, view.string != synced else { return }
            synced = view.string
            text.wrappedValue = view.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let field = Field(frame: .zero)
        field.isRichText = false
        field.allowsUndo = true
        field.font = .systemFont(ofSize: 13)
        field.textColor = .labelColor
        field.drawsBackground = false
        field.isVerticallyResizable = true
        field.autoresizingMask = .width
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        field.textContainer?.widthTracksTextView = true
        field.setAccessibilityLabel("Message")
        field.delegate = context.coordinator
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.documentView = field
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let field = scroll.documentView as? Field else { return }
        field.submit = submit
        field.addFiles = addFiles
        field.requests = requests
        field.listKey = listKey
        let coordinator = context.coordinator
        coordinator.text = $text
        if focusAsked != coordinator.focusAsked {
            coordinator.focusAsked = focusAsked
            field.takeKeyboard()
        }
        guard text != coordinator.synced else { return }
        coordinator.synced = text
        if field.hasMarkedText() { field.inputContext?.discardMarkedText() }
        field.string = text
        coordinator.undo.removeAllActions()
    }
}

/// Which links in a reply a click opens. The reply can repeat text from a web page, and a file or app link would act
/// outside the safety checks.
enum ReplyLink {
    static func opens(_ url: URL) -> Bool { ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") }

    static let action = OpenURLAction { opens($0) ? .systemAction : .discarded }
}

/// A reply in pieces, so a block of code gets a box and a Copy button of its own.
enum ReplyPart: Equatable {
    case text(String), code(String)

    static func split(_ reply: String) -> [ReplyPart] {
        guard reply.contains("```") else { return [.text(reply)] }
        var parts: [ReplyPart] = []
        var lines: [Substring] = []
        var inFence = false
        func flush() {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            lines = []
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            parts.append(inFence ? .code(body) : .text(body))
        }
        for line in reply.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            // The same test `markdown` uses: "```ls```" on one line is inline code, not a fence.
            let trimmed = line.drop(while: \.isWhitespace)
            if trimmed.hasPrefix("```"), !trimmed.drop(while: { $0 == "`" }).contains("`") {
                flush()
                inFence.toggle()
            } else {
                lines.append(line)
            }
        }
        flush()
        return parts
    }
}

/// Words from Glide, with each block of code in a box.
struct ReplyText: View {
    let text: String
    /// Still being written: every version is a new text, so none is kept in the cache.
    var streaming = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            ForEach(Array(ReplyPart.split(text).enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let words):
                    Text(streaming ? markdown(words) : MarkdownCache.shared.text(words)).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                case .code(let code):
                    HStack(alignment: .top, spacing: DS.Space.xs) {
                        Text(code).font(.system(size: 11, design: .monospaced)).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, DS.Space.xs)
                        CopyIconButton(text: code, label: "Copy code")
                    }
                    .padding(.leading, DS.Space.s)
                    .padding([.vertical, .trailing], DS.Space.xs)
                    .background(DS.tile, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                }
            }
        }
        .font(DS.Font.body)
        .foregroundStyle(DS.text)
    }
}

/// Copies `text` as it was written and shows a checkmark for a moment. One size in both states.
struct CopyIconButton: View {
    let text: String
    var label = "Copy reply"
    /// On the answer card, which is dark in both modes: drawn like the close button beside it.
    var onCard = false
    var copied: () -> Void = {}
    @State private var clicks = 0
    @State private var done = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            done = true
            clicks += 1
            copied()
        } label: {
            Image(systemName: done ? "checkmark" : "doc.on.doc")
                .font(.system(size: onCard ? 9 : 11, weight: onCard ? .bold : .medium))
                .foregroundStyle(onCard ? (done ? Look.light : Look.muted) : done ? DS.ok : DS.secondary)
                .frame(width: DS.Size.smallControl, height: DS.Size.smallControl)
                .background(Circle().fill(Color.white.opacity(onCard ? 0.13 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .help(done ? "Copied" : label)
        .accessibilityLabel(done ? "Copied" : label)
        .task(id: clicks) {
            guard clicks > 0, (try? await Task.sleep(nanoseconds: 1_200_000_000)) != nil else { return }
            done = false
        }
    }
}

/// What may be done with a file a task wrote. Only plain documents and pictures open; anything that could run, and
/// anything Glide does not know, is only shown in Finder.
enum MadeFile {
    enum Offer { case missing, reveal, open }

    private static let opens: Set<String> = [
        "pdf", "txt", "md", "rtf", "csv", "tsv", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
        "png", "jpg", "jpeg", "gif", "heic", "tiff", "webp",
    ]

    /// Reads the disk, so not for the main thread.
    static func offer(_ path: String, neverTouch: [String: String] = NeverTouch.apps) -> Offer {
        // What a link points at decides, not its name.
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]) else { return .missing }
        guard values.isRegularFile == true, opens.contains(url.pathExtension.lowercased()),
              !FileManager.default.isExecutableFile(atPath: url.path) else { return .reveal }
        guard !neverTouch.isEmpty else { return .open }
        return NeverTouch.blocks(appAt: NSWorkspace.shared.urlForApplication(toOpen: url), in: neverTouch) ? .reveal : .open
    }
}

/// One file a task wrote, under its reply. The same height and buttons whatever the check finds.
private struct MadeFileRow: View {
    let path: String
    @State private var offer: MadeFile.Offer?

    private var name: String { (path as NSString).lastPathComponent }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "doc").font(DS.Font.label).foregroundStyle(DS.secondary).accessibilityHidden(true)
            Text(name).font(DS.Font.label).lineLimit(1).truncationMode(.middle).help(path)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Show in Finder") { act(open: false) }
                .disabled(offer == nil || offer == .missing)
                .help(offer == .missing ? "This file is no longer there" : "Show in Finder")
            Button("Open") { act(open: true) }
                .disabled(offer != .open)
                .help(offer == .reveal ? "Glide opens only documents and pictures. Use Show in Finder" : "Open")
        }
        .buttonStyle(.glideSecondary)
        .controlSize(.small)
        .padding(.horizontal, DS.Space.s)
        .frame(height: 36)
        .background(DS.tile, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .task(id: path) { offer = await look() }
    }

    private func look() async -> MadeFile.Offer {
        await Task.detached(priority: .userInitiated) { [path] in MadeFile.offer(path) }.value
    }

    /// Checked again at the click: the file may have changed since it was drawn.
    private func act(open: Bool) {
        Task { @MainActor in
            let now = await look()
            offer = now
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            if open, now == .open {
                // No app on this Mac opens it: Finder at least shows where it is.
                if !NSWorkspace.shared.open(url) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            } else if !open, now != .missing {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        }
    }
}

/// What the app does for Chat besides sending a message. The app sets these once.
@MainActor
final class ChatHooks {
    /// Sends a request again that may be partly done, with a note that says so. Without it, it is sent as it was.
    var resend: ((String, [Attachment]) -> Bool)?
    /// Runs a saved task chosen in Chat, the way the menu does. False when it was not taken.
    var runSaved: ((SavedTask) -> Bool)?
    var removeWaiting: ((TaskQueue.Item.ID) -> Void)?
    var openAISettings: (() -> Void)?
    /// Adds the front window of the app the user came from.
    var addWindow: (() -> Void)?
    /// A past chat is the current one again, so the AI needs its last messages.
    var resumed: (([ChatLog.Turn]) -> Void)?
}

private extension View {
    /// The round 28 pt buttons of the header and the message box.
    func iconCircle(_ fill: Color = DS.tile) -> some View {
        frame(width: DS.Size.iconButton, height: DS.Size.iconButton)
            .background(fill, in: Circle())
            .contentShape(Circle())
    }

    /// The model menu and the examples.
    func chip() -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        return background(DS.button, in: shape).overlay(shape.strokeBorder(DS.controlStroke)).contentShape(shape)
    }
}

struct ChatView: View {
    @ObservedObject var log: ChatLog
    /// Returns false when the message could not be taken, so the draft is kept.
    var send: (String, [Attachment]) -> Bool
    var newConversation: () -> Void
    /// Called with the new model's name once the choice is saved.
    var modelChanged: (String) -> Void = { _ in }
    // Voice and draft are watched only by ChatInput, so typing does not redraw the whole chat.
    let voice: ChatVoice
    var stop: () -> Void = {}
    /// Docks the window down the side of the screen, or puts it back.
    var toggleSide: () -> Void = {}
    var draft = ChatDraft()
    var markArea: () -> Void = {}
    var hooks = ChatHooks()
    /// The user has scrolled up from the newest message.
    @State private var away = false
    @State private var showsPast = false
    @State private var antigravityInstalled = false
    @State private var codexInstalled = false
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
        let options = ChatModel.options(current: current, antigravityInstalled: antigravityInstalled,
                                        customReady: !customURL.isEmpty && !customModel.isEmpty,
                                        codexReady: codexInstalled)
        return Picker("Model", selection: Binding(get: { current }, set: choose)) {
            ForEach(options, id: \.id) { Text($0.title).tag($0.id) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    /// Off the main thread: a command installed through nvm is only on the login shell's PATH, which can take seconds to read.
    private func findCommands() async {
        antigravityInstalled = await Self.installed("agy")
        codexInstalled = await Self.installed("codex")
    }

    private static func installed(_ command: String) async -> Bool {
        await Task.detached(priority: .utility) { Providers.installedInUsualPlace(command) || Providers.find(command) != nil }.value
    }

    private var modelPicker: some View {
        Menu {
            modelChoices
        } label: {
            HStack(spacing: DS.Space.xs) {
                Text("Model: \(ChatModel.title(of: currentModel))").font(DS.Font.label.weight(.medium)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(DS.secondary)
            }
            .foregroundStyle(DS.text)
            .padding(.horizontal, DS.Space.m)
            .frame(width: 168, height: DS.Size.control)
            .chip()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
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
            HStack(spacing: DS.Space.s) {
                modelPicker
                Spacer(minLength: 0)
                headerButton("clock", "Past chats") { showsPast = true }
                    .popover(isPresented: $showsPast, arrowEdge: .bottom) { PastChatsView(log: log, resume: resume) }
                headerButton(onSide ? "sidebar.right" : "rectangle.righthalf.inset.filled",
                             onSide ? "Stop keeping Chat on the side" : "Keep on the side", action: toggleSide)
                headerButton("square.and.pencil", "New chat", hint: "New chat (⌘N)") {
                    // While a task runs, newConversation asks its own question.
                    if log.turns.count > 1, !log.stoppable { confirmingClear = true } else { newConversation() }
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(log.turns.isEmpty)
                .opacity(log.turns.isEmpty ? 0.4 : 1)
            }
            .padding(.horizontal, DS.Space.m)
            .frame(height: 44)
            .overlay(alignment: .bottom) { Rectangle().fill(DS.stroke).frame(height: 1) }
            if log.turns.isEmpty {
                VStack(spacing: DS.Space.s) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(theme.onInk)
                        .frame(width: 48, height: 48)
                        .background(theme.fill, in: Circle())
                        .padding(.bottom, DS.Space.xs)
                    Text("What should Glide do?").font(DS.Font.title)
                    Text("Hold \(Shortcuts.spelled(Prefs.shortcutLabel)) and talk, or type below. Everything Glide does shows up here.")
                        .font(DS.Font.label).foregroundStyle(DS.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 270)
                    exampleChips.padding(.top, 10)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Built once per update, not once per turn.
                let choices = AnyView(modelChoices)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: DS.Space.xl) {
                            ForEach(log.turns) { turn in
                                let newest = turn.id == log.turns.last?.id
                                TurnView(turn: turn, newest: newest, retry: { retry(turn) },
                                         edit: { edit(turn) }, draft: draft, openAISettings: hooks.openAISettings,
                                         modelChoices: choices, working: log.isWorking,
                                         live: newest && turn.outcome == .working ? log.live : nil, shell: log.shell).id(turn.id)
                                    .transition(Motion.bubbleTransition(reduceMotion: reduceMotion))
                            }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .animation(Motion.bubble(reduceMotion: reduceMotion), value: log.turns.count)
                        .padding(DS.Space.m)
                        .background(ScrollWatcher(pin: pin))
                        // Runs only when the answer changes, so scrolling does not redraw the messages. Growing text can
                        // leave the bottom for a moment too, but then the view is still pinned.
                        .onGeometryChange(for: Bool.self) { page in
                            guard let seen = page.bounds(of: .scrollView) else { return true }
                            return ChatFollow.atBottom(distance: page.size.height - seen.maxY)
                        } action: { atBottom in
                            // AppKit tells the pin about a scroll in the same turn of the run loop.
                            DispatchQueue.main.async { away = !atBottom && !pin.pinned }
                        }
                    }
                    .overlayScrollbar()
                    .overlay(alignment: .bottom) {
                        if away { jumpButton(proxy).transition(.opacity) }
                    }
                    .animation(Motion.row(reduceMotion: reduceMotion), value: away)
                    .onAppear { proxy.scrollTo("end") }
                    // The list gets shorter when the message box grows, and rewraps when the window narrows.
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                        if pin.shouldFollow { proxy.scrollTo("end") }
                    }
                    // A new request always pulls the view down. Steps and streamed text follow only while the user is
                    // already at the bottom, so scrolling up to read is never undone. The last item is watched, not the
                    // count, which stands still once the list is full.
                    .onChange(of: log.turns.last?.id) {
                        pin.pin()
                        scrollToEnd(proxy)
                    }
                    .onChange(of: log.live.text) { follow(proxy) }
                    .onChange(of: log.live.thinking) { follow(proxy) }
                    .onChange(of: log.turns.last?.steps.last) { follow(proxy) }
                    .onChange(of: log.turns.last?.outcome) { follow(proxy) }
                }
            }
            if examples.shown, !log.turns.isEmpty { examplesStrip }
            if let plan = log.plan, let current = plan.current { PlanChecklist(plan: plan, current: current, working: log.isWorking) }
            if !log.waiting.isEmpty { WaitingRequests(items: log.waiting) { hooks.removeWaiting?($0) } }
            ChatInput(log: log, voice: voice, draft: draft, send: send, stop: stop, markArea: markArea, hooks: hooks)
                // The list of saved tasks reaches up over the messages.
                .zIndex(1)
        }
        .frame(minWidth: 340, minHeight: 360)
        .foregroundStyle(DS.text)
        .background(DS.window)
        .tint(theme.accent ?? .gray)
        .environment(\.openURL, ReplyLink.action)
        .task { await findCommands() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await findCommands() }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropping) { providers in
            draft.add(providers)
            return true
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous)
                    .strokeBorder(theme.ink, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(DS.window.opacity(0.9), in: RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous))
                    .overlay(Text(draft.room > 0 ? "Drop to add to your message" : "This message already has \(Attachments.limit) files")
                        .font(DS.Font.heading))
                    .padding(DS.Space.s)
                    .allowsHitTesting(false)
            }
        }
        .confirmationDialog("Start a new chat?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("New chat") { newConversation() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This chat moves to Past chats.")
        }
    }

    private func retry(_ turn: ChatLog.Turn) {
        // The second click of a double-click can arrive before the button is disabled.
        guard !log.isWorking else { return }
        let again = turn.mayBePartlyDone ? hooks.resend ?? send : send
        _ = again(turn.resent, turn.attachments ?? [])
    }

    private func edit(_ turn: ChatLog.Turn) {
        // Typing while the microphone is open would strand it.
        guard !voice.listening else { return }
        voice.on = false
        draft.edit(turn.request, turn.attachments ?? [])
    }

    private func resume(_ past: PastChat) {
        showsPast = false
        guard !log.isWorking else { return }
        // Starting a new chat is what gives the AI an empty memory, and moves this chat to the past ones.
        log.reopening = past.id
        defer { log.reopening = nil }
        if !log.turns.isEmpty { newConversation() }
        guard log.turns.isEmpty else { return }
        log.resume(past)
        hooks.resumed?(past.turns)
    }

    private func jumpButton(_ proxy: ScrollViewProxy) -> some View {
        Button {
            pin.pin()
            away = false
            scrollToEnd(proxy)
        } label: {
            Image(systemName: "arrow.down").font(.system(size: 12, weight: .semibold))
                .iconCircle(DS.button)
                .overlay(Circle().strokeBorder(DS.controlStroke))
        }
        .buttonStyle(.press)
        .help("Jump to latest")
        .accessibilityLabel("Jump to latest")
        .padding(.bottom, DS.Space.s)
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

    static let examples = ["Open Calculator", "Find the weather for this weekend","Summarise the page I'm on"]

    private var exampleChips: some View {
        VStack(spacing: 6) {
            ForEach(ChatView.examples, id: \.self) { example in
                Button {
                    if send(example, []) { examples.shown = false }
                } label: {
                    Text(example)
                        .font(DS.Font.label)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, DS.Space.m)
                        .frame(maxWidth: 280)
                        .frame(height: DS.Size.control)
                        .chip()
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
                Text("Things to try").font(DS.Font.heading)
                Spacer()
                Button { examples.shown = false } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.press)
                    .foregroundStyle(.secondary)
                    .help("Hide")
                    .accessibilityLabel("Hide things to try")
            }
            exampleChips
        }
        .padding(DS.Space.m)
        .background(DS.tile, in: RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous))
        .padding(.horizontal, DS.Space.m)
    }

    private func headerButton(_ icon: String, _ label: String, hint: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 13, weight: .medium)).iconCircle() }
            .buttonStyle(.press)
            .help(hint ?? label)
            .accessibilityLabel(label)
    }
}

/// Requests that run once the current one is done. Three rows show; the rest scroll.
private struct WaitingRequests: View {
    let items: [TaskQueue.Item]
    let remove: (TaskQueue.Item.ID) -> Void
    private static let rowHeight: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text("Up next").font(DS.Font.label.weight(.semibold))
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        let words = spokenText(item.text)
                        HStack(spacing: DS.Space.s) {
                            Text(words).font(DS.Font.label).foregroundStyle(DS.secondary).lineLimit(1).truncationMode(.tail).help(words)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button { remove(item.id) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(DS.secondary)
                                    .frame(width: DS.Size.smallControl, height: DS.Size.smallControl)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.press)
                            .help("Don't do this one")
                            .accessibilityLabel("Don't do this: \(words)")
                        }
                        .frame(height: Self.rowHeight)
                    }
                }
            }
            .overlayScrollbar()
            .frame(height: CGFloat(min(items.count, 3)) * Self.rowHeight)
        }
        .padding(.leading, DS.Space.m)
        .padding(.trailing, DS.Space.s)
        .padding(.vertical, DS.Space.s)
        .cardSurface(radius: DS.Radius.tile)
        .padding(.horizontal, DS.Space.m)
        .padding(.top, DS.Space.s)
    }
}

/// The bottom of the chat: the files waiting to be sent, and the message box or the voice bar.
private struct ChatInput: View {
    @ObservedObject var log: ChatLog
    @ObservedObject var voice: ChatVoice
    @ObservedObject var draft: ChatDraft
    let send: (String, [Attachment]) -> Bool
    let stop: () -> Void
    let markArea: () -> Void
    let hooks: ChatHooks
    @ObservedObject private var tasks = SavedTasks.shared
    /// The row of the saved tasks list that Return runs.
    @State private var chosen = 0
    /// Esc closed the list; it opens again with the next slash.
    @State private var listClosed = false
    @AppStorage(Theme.key) private var theme = Theme.standard

    var body: some View {
        VStack(spacing: 0) {
            if !draft.pictures.isEmpty || draft.preparing > 0 || draft.problem != nil { picturesStrip }
            if voice.on { voiceBar } else { composer }
        }
        .onChange(of: draft.text) {
            chosen = 0
            if !draft.text.hasPrefix("/") { listClosed = false }
        }
    }

    private var offered: [SavedTask] { listClosed ? [] : SlashTasks.matching(draft.text, in: tasks.all) }

    private func listKey(_ key: MessageField.Field.ListKey) -> Bool {
        let offered = offered
        guard !offered.isEmpty else { return false }
        switch key {
        case .up: chosen = max(0, chosen - 1)
        case .down: chosen = min(offered.count - 1, chosen + 1)
        case .choose: run(offered[min(chosen, offered.count - 1)])
        case .close: listClosed = true
        }
        return true
    }

    /// The task goes by its name, as from the menu, so it passes the same checks. Files in the box stay there.
    private func run(_ task: SavedTask) {
        if hooks.runSaved?(task) ?? send(task.name, []) { draft.text = "" }
    }

    private var taskList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(offered.enumerated()), id: \.element.id) { index, task in
                Button { run(task) } label: {
                    Text(task.name).font(DS.Font.label).foregroundStyle(DS.text).lineLimit(1).truncationMode(.tail)
                        .padding(.horizontal, DS.Space.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: DS.Size.control)
                        .background(index == chosen ? DS.selected : .clear, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Run “\(task.name)”")
                .accessibilityAddTraits(index == chosen ? .isSelected : [])
            }
        }
        .padding(DS.Space.xs)
        .cardSurface()
        .accessibilityLabel("Saved tasks")
    }

    private var voiceBar: some View {
        let stopping = log.live.stopping && !voice.listening
        // What was said would leave without the file still being added.
        let off = stopping || voice.listening && draft.preparing > 0
        return VStack(spacing: DS.Space.xl) {
            VStack(spacing: DS.Space.xs) {
                Text(voice.listening && !voice.partial.isEmpty ? voice.partial : " ")
                    .foregroundStyle(DS.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .truncationMode(.head)
                // The spinner in the chat already says "Stopping".
                Text(voice.listening ? "Listening. Tap to send" : stopping ? " " : "Tap and talk").foregroundStyle(DS.secondary)
            }
            .font(DS.Font.label)
            .frame(maxWidth: .infinity)
            ZStack {
                Button(action: voice.toggle) {
                    Image(systemName: voice.listening ? "arrow.up" : "mic.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(off ? DS.secondary : theme.onInk)
                        .frame(width: 60, height: 60)
                        .background(off ? DS.selected : theme.fill, in: Circle())
                        .overlay(Circle().strokeBorder(theme.ink.opacity(voice.listening ? 0.35 : 0), lineWidth: 6).padding(-6))
                        .contentShape(Circle())
                }
                .buttonStyle(.press)
                .disabled(off)
                .accessibilityLabel(voice.listening ? "Send what you said" : "Start talking")
                HStack {
                    if voice.listening { modeButton("xmark", "Cancel, send nothing") { voice.cancel() } } else { stopButton }
                    Spacer()
                    modeButton("keyboard", "Type instead") { voice.on = false }
                        // Leaving mid-sentence would strand an open microphone.
                        .disabled(voice.listening)
                        .opacity(voice.listening ? 0.6 : 1)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 18)
    }

    private func modeButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 13, weight: .medium)).iconCircle() }
            .buttonStyle(.press)
            .help(label)
            .accessibilityLabel(label)
    }

    private var composer: some View {
            HStack(alignment: .bottom, spacing: DS.Space.s) {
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
                                 : log.turns.last?.outcome == .working && !log.live.stopping ? "Add or change" : "Type a request")
                                .font(DS.Font.body).foregroundStyle(DS.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        MessageField(text: $draft.text, focusAsked: draft.focusAsked, submit: submit, addFiles: { draft.add($0.map { .file($0) }) },
                                     requests: { [log] in RequestRecall.requests(in: log.turns) }, listKey: listKey)
                    }
                    .padding(.vertical, 6)
                    // One line is as high as the buttons, so typing the first letter moves nothing.
                    .frame(minHeight: DS.Size.iconButton)
                modeButton("mic.fill", "Talk instead") { voice.on = true }
                stopButton
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(empty ? DS.disabled : theme.onInk)
                        .iconCircle(empty ? DS.tile : theme.fill)
                }
                .buttonStyle(.press)
                .disabled(empty)
                .help("Send")
                .accessibilityLabel("Send")
            }
            .padding(DS.Space.s)
            .cardSurface(radius: DS.Radius.tile)
            // Laid over the messages, so nothing moves when it opens.
            .overlay(alignment: .top) {
                if !offered.isEmpty {
                    Color.clear.frame(height: 0).overlay(alignment: .bottom) { taskList.padding(.bottom, DS.Space.xs) }
                }
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.bottom, DS.Space.m)
            .padding(.top, DS.Space.s)
    }

    /// Always in place, so the composer keeps its width; it works only while a task runs, and says when it is stopping.
    private var stopButton: some View {
        let stopping = log.live.stopping
        let active = log.stoppable && log.isWorking && !stopping
        return Button(action: stop) {
            Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                .foregroundStyle(active ? DS.text : DS.disabled)
                .iconCircle(active ? DS.selected : DS.tile)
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
            if let addWindow = hooks.addWindow { Button("Add the window you were using", action: addWindow).disabled(draft.room == 0) }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .semibold))
                .iconCircle()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(draft.room == 0 ? "You can add up to \(Attachments.limit) files" : "Add a file, or mark an area on screen")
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
                                    .background(theme.fill, in: Circle())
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
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(problem)
                        .font(DS.Font.caption).foregroundStyle(DS.warn)
                        .lineLimit(3)
                        .help(problem)
                    Spacer(minLength: 0)
                    Button(action: draft.dismissProblem) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                        .buttonStyle(.press)
                        .foregroundStyle(.secondary)
                        .help("Hide")
                        .accessibilityLabel("Hide this message")
                }
            }
        }
        .padding(.horizontal, DS.Space.m)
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
    private static let fade: CGFloat = 10

    /// The list has its full height and scrolls; a shorter plan shows every row.
    private var scrolls: Bool { CGFloat(plan.steps.count) * Self.rowHeight > Self.listHeight }
    private var notes: Int { plan.steps.filter { $0.state == .blocked && $0.note != nil }.count }

    private var fades: some View {
        VStack(spacing: 0) {
            edge(from: .top, to: .bottom)
            Color.black
            edge(from: .bottom, to: .top)
        }
    }

    /// Fully clear over the part of a row that sticks out, which would show as specks.
    private func edge(from start: UnitPoint, to end: UnitPoint) -> some View {
        LinearGradient(stops: [.init(color: .black.opacity(scrolls ? 0 : 1), location: 0.65), .init(color: .black, location: 1)], startPoint: start, endPoint: end)
            .frame(height: Self.fade)
    }

    /// The current step in the middle, with a whole row at the top edge.
    private func showCurrent(_ proxy: ScrollViewProxy) {
        guard scrolls else { return }
        proxy.scrollTo(max(0, current - 3), anchor: UnitPoint(x: 0.5, y: Self.fade / (Self.listHeight - Self.rowHeight)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.disclosure(reduceMotion: reduceMotion)) { open.toggle() } } label: {
                HStack(spacing: DS.Space.s) {
                    Text("Step \(current + 1) of \(plan.steps.count)").font(DS.Font.label.weight(.semibold)).fixedSize()
                    Text(plan.goal).font(DS.Font.label).foregroundStyle(DS.secondary).lineLimit(1).truncationMode(.tail)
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
                        .padding(.vertical, scrolls ? Self.fade : 0)
                    }
                    .overlayScrollbar()
                    .frame(height: scrolls ? Self.listHeight : CGFloat(plan.steps.count + notes) * Self.rowHeight)
                    .mask(fades)
                    .onAppear { showCurrent(proxy) }
                    .onChange(of: current) { showCurrent(proxy) }
                }
            }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
        .cardSurface(radius: DS.Radius.tile)
        .padding(.horizontal, DS.Space.m)
        .padding(.top, DS.Space.s)
    }

    private func row(_ step: TaskPlan.Step, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                // The middle of the first line, not its baseline: the glyphs differ in size.
                icon(step, index: index).frame(width: 12).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text(step.text)
                    .font(DS.Font.caption)
                    .foregroundStyle(index == current ? DS.text : DS.secondary)
                    // Two lines only in a list that scrolls, so a short plan never changes height.
                    .lineLimit(index == current && scrolls ? 2 : 1).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // The room a one-line row has, so a wrapped one is not squeezed.
            .padding(.vertical, 3)
            .frame(minHeight: Self.rowHeight)
            if step.state == .blocked, let note = step.note {
                Text(note).font(DS.Font.caption).foregroundStyle(DS.warn).lineLimit(1).truncationMode(.tail)
                    .padding(.leading, 21)
                    .frame(height: Self.rowHeight, alignment: .top)
            }
        }
        .help(step.note.map { "\(step.text)\n\($0)" } ?? step.text)
    }

    /// One symbol view for every state, so a step that finishes swaps its glyph in place.
    private func icon(_ step: TaskPlan.Step, index: Int) -> some View {
        let glyph: (name: String, size: CGFloat, weight: Font.Weight, tint: Color, label: String) = switch step.state {
        case .done: ("checkmark", 8.5, .bold, theme.accent ?? Color.secondary, "Done")
        case .blocked: ("exclamationmark", 9, .heavy, DS.warn, "Needs you")
        case .todo where index == current: ("circle", 9, .bold, theme.accent ?? Color.secondary, working ? "Now" : "Next")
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

/// Beside each request. It watches the draft itself, so typing does not redraw the messages.
private struct EditButton: View {
    @ObservedObject var draft: ChatDraft
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "pencil").font(.system(size: 11, weight: .medium)).foregroundStyle(draft.isEmpty ? DS.secondary : DS.disabled)
                .frame(width: DS.Size.smallControl, height: DS.Size.smallControl)
                .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .disabled(!draft.isEmpty)
        .help(draft.isEmpty ? "Edit and send again" : "Send or clear your message first")
        .accessibilityLabel("Edit and send again")
    }
}

private struct TurnView: View {
    let turn: ChatLog.Turn
    let newest: Bool
    var retry: () -> Void
    var edit: () -> Void
    let draft: ChatDraft
    let openAISettings: (() -> Void)?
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
        HStack(spacing: DS.Space.s) {
            switch FriendlyError.fix(for: why) {
            case .signIn:
                Button("Sign in") {
                    // Only these two run on a Claude sign-in; another account may have been chosen since.
                    let now = ConnectionMemory.shared.claudeNow
                    Connections.shared.fix(now == .terminalSetup ? now : .claudeCode, "Sign in") { ClaudeTerminal.run([]) }
                }
                tryAgain
            case .signInCodex:
                Button("Sign in") { Connections.shared.fix(.codex, "Sign in", otherwise: CodexTerminal.signIn) }
                tryAgain
            case .update:
                Button("Update now") {
                    let memory = ConnectionMemory.shared
                    Connections.shared.fix(memory.provider == Provider.custom.rawValue ? .custom : memory.claudeNow, "Update") { ClaudeTerminal.run(["update"]) }
                }
                tryAgain
            case .changeModel:
                Menu {
                    modelChoices
                } label: {
                    HStack(spacing: DS.Space.xs) {
                        Text("Change model")
                        Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                    }
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .fixedSize()
                // Changing the model under a running task would restart it, as in the header.
                .disabled(working)
            case .tryAgain:
                tryAgain
            }
            if let openAISettings, why.contains("Settings > AI") { Button("Open AI settings", action: openAISettings) }
        }
        .buttonStyle(.glideSecondary)
        .controlSize(.small)
    }

    /// Off while a task runs: the request would join that task.
    private var tryAgain: some View {
        Button("Try again", action: retry).disabled(working)
    }

    var body: some View {
        if turn.notice == true {
            Text(turn.request)
                .font(DS.Font.caption).foregroundStyle(DS.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, DS.Space.xxl)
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
                .font(DS.Font.label).foregroundStyle(DS.secondary)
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
                    Text(live?.plan.isEmpty == false ? "Plan and thinking" : "Thinking").font(DS.Font.caption)
                }
                .foregroundStyle(DS.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsThinking ? "Hide thinking" : "Show thinking")
            if showsThinking, let live {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(live.plan.enumerated()), id: \.offset) { _, entry in
                        Text("• \(entry)").font(DS.Font.caption)
                    }
                    if !live.thinking.isEmpty {
                        Text(live.thinking).font(DS.Font.caption).italic()
                    }
                }
                .foregroundStyle(DS.secondary)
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
            Text(step.text).font(DS.Font.caption).foregroundStyle(current || step.state == .running ? DS.text : DS.secondary)
                .lineLimit(2).truncationMode(.tail).help(step.text)
        }
    }

    /// The icon keeps one width in every state, so a step that finishes does not move its text.
    /// One symbol view for every state, so a step that finishes swaps its glyph in place and bounces once.
    private func stateIcon(_ step: ChatLog.Step, current: Bool) -> some View {
        let accent = theme.accent ?? Color.secondary
        let glyph: (name: String, size: CGFloat, weight: Font.Weight, tint: Color) = switch step.state {
        case .running: ("circle", 9, .bold, accent)
        case .done: ("checkmark", 8.5, .bold, accent)
        case .failed: ("exclamationmark", 9, .heavy, DS.warn)
        case .stopped: ("minus", 8.5, .bold, .secondary)
        case nil: current ? ("circle", 9, .bold, accent) : ("checkmark", 8.5, .bold, accent)
        }
        return StateSymbol(name: glyph.name, key: step.state)
            .font(.system(size: glyph.size, weight: glyph.weight))
            .foregroundStyle(glyph.tint)
            .accessibilityLabel(step.state?.label ?? "")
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
                    Text(step.text).font(DS.Font.caption)
                        .foregroundStyle(step.state == .running ? DS.text : DS.secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(open ? "Hide the command" : "Show the command and what it printed")
            .accessibilityLabel(step.text)
            .accessibilityValue(step.state?.label ?? "")
            .accessibilityHint(open ? "Hide the command" : "Show the command and what it printed")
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
                .padding(DS.Space.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.tile, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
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
            HStack(alignment: .top, spacing: DS.Space.xs) {
                Spacer(minLength: DS.Space.xl)
                EditButton(draft: draft, action: edit).padding(.top, 6)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if turn.spoken {
                        Image(systemName: "waveform").font(.system(size: 10)).opacity(0.75).accessibilityLabel("Spoken")
                    }
                    // Only the bubble is clipped: laying out a huge text would stall the window.
                    Text(spokenText(turn.request, limit: 4000)).textSelection(.enabled)
                }
                .font(DS.Font.body)
                .lineSpacing(2)
                .foregroundStyle(theme.accent == nil ? DS.text : theme.onInk)
                .padding(.horizontal, DS.Space.m)
                .padding(.vertical, DS.Space.s)
                .background(theme.accent == nil ? Color.primary.opacity(0.12) : theme.fill,
                            in: RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous))
            }
            if waitingForReply {
                ThinkingPlaceholder(animating: live?.stopping != true)
            } else if hasThoughts || !boxed.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    if hasThoughts { thinking }
                    ForEach(Array(boxed.enumerated()), id: \.offset) { index, step in
                        let current = newest && turn.outcome == .working && index == turn.steps.count - 1
                        Group {
                            if step.said {
                                ReplyText(text: step.text).textSelection(.enabled).padding(.vertical, 3)
                            } else if let id = step.id, let command = shell[id], !command.command.isEmpty {
                                commandCard(step, id: id, command)
                            } else {
                                stepRow(step, current: current)
                            }
                        }
                        .transition(Motion.rowTransition(reduceMotion: reduceMotion))
                    }
                }
                .activityBox()
            }
            // Drawn where the finished reply goes, so the text does not move or change shape when the task ends.
            if let text = saying {
                ReplyText(text: text, streaming: live?.text.isEmpty == false)
                    .padding(.horizontal, DS.Space.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }
            switch turn.outcome {
            case .working:
                // A follow-up joins the running task, so only the newest message shows the spinner.
                if newest {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.small)
                        Text(live?.stopping == true ? "Stopping" : live?.status ?? "Working")
                            .font(DS.Font.label).foregroundStyle(DS.secondary)
                            .lineLimit(1).truncationMode(.tail)
                        // Beside a retry or "Stopping" it would read as how long that takes.
                        if live?.stopping != true, live?.status == nil { elapsed }
                    }
                    .padding(.leading, DS.Space.m)
                }
            case .replied(let text):
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    ReplyText(text: text).textSelection(.enabled)
                    // Glide's own short lines are not worth a Copy button.
                    if !["", "Stopped.", "Continued below", "Done"].contains(text) {
                        CopyIconButton(text: text).padding(.leading, -5)
                    }
                }
                .padding(.horizontal, DS.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
            case .failed(let why):
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Image(systemName: "exclamationmark.circle").font(DS.Font.label.weight(.medium)).foregroundStyle(DS.error)
                        .accessibilityLabel("Problem")
                    VStack(alignment: .leading, spacing: DS.Space.s) {
                        Text(FriendlyError.inChat(why)).font(DS.Font.label).lineSpacing(2).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        fixes(why)
                    }
                }
                .padding(.horizontal, DS.Space.m)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.errorFill, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            }
            if turn.outcome != .working, let files = turn.files {
                VStack(spacing: DS.Space.xs) { ForEach(files, id: \.self) { MadeFileRow(path: $0) } }
            }
        }
        // Only the newest running turn animates, so reading or scrolling old turns never moves anything.
        .animation(newest && turn.outcome == .working ? Motion.row(reduceMotion: reduceMotion) : nil, value: turn.steps.count)
        .animation(newest && turn.outcome == .working ? Motion.row(reduceMotion: reduceMotion) : nil, value: live?.text.isEmpty ?? true)
    }

    /// Glide's last words while it works, streaming or just whole: they may be the answer, which stands under the steps.
    private var saying: String? {
        guard newest, turn.outcome == .working else { return nil }
        if let text = live?.text, !text.isEmpty { return text }
        return turn.steps.last.flatMap { $0.said ? $0.text : nil }
    }

    /// The steps in the box: all but the words that `saying` shows.
    private var boxed: [ChatLog.Step] {
        let shownBelow = saying != nil && live?.text.isEmpty != false && turn.steps.last?.said == true
        return shownBelow ? turn.steps.dropLast() : turn.steps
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
    let hooks = ChatHooks()
    private var pasteMonitor: Any?

    var isVisible: Bool { window?.isVisible == true }

    /// A marked area or a window, added to the message being written. `text`: what the window says, when it could be read.
    func attach(_ image: CGImage, region: CGRect, text: String? = nil, name: String? = nil) {
        // The picture comes first: with one place left, it goes alone.
        let words = text.flatMap { $0.isEmpty || draft.room < 2 ? nil : Attachments.Source.text($0, name: name ?? "Window text") }
        draft.add([.image(image)] + (words.map { [$0] } ?? []), region: region)
        show()
    }

    /// ⌘V alone, also with Caps Lock on. The V key without ⌘ types another letter on Russian, Greek or Hindi layouts.
    static func isPaste(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
            && [event.charactersIgnoringModifiers, event.characters(byApplyingModifiers: .command)].contains { $0?.lowercased() == "v" }
    }

    /// ⌘V with a picture, or a picture, PDF, Word or text file, on the clipboard adds it; anything else pastes as usual.
    /// True when the key press was such a paste and has been handled.
    private func pasted(_ event: NSEvent) -> Bool {
        guard event.window === window, Self.isPaste(event) else { return false }
        let board = NSPasteboard.general
        let files = board.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier, UTType.pdf.identifier, UTType.text.identifier,
                                                 "org.openxmlformats.wordprocessingml.document"],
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
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func screensChanged() {
        if isVisible, Prefs.chatOnSide { dock(on: window?.screen ?? NSScreen.main) }
    }

    private static let frameName = "GlideChat"
    private static let sideWidthKey = "chatSideWidth"

    func windowDidMove(_ notification: Notification) { keepFrame() }

    func windowDidEndLiveResize(_ notification: Notification) {
        keepFrame()
        if Prefs.chatOnSide, let window { UserDefaults.standard.set(Double(window.frame.width), forKey: Self.sideWidthKey) }
    }

    /// The place and size of the ordinary window. On the side it has its own.
    private func keepFrame() {
        if !Prefs.chatOnSide { window?.saveFrame(usingName: Self.frameName) }
    }

    /// Back to where the user last had it, or centred when that is on no screen now.
    private func restoreFrame(_ window: NSWindow) {
        if window.setFrameUsingName(Self.frameName), Self.reachable(window.frame, on: NSScreen.screens.map(\.visibleFrame)) { return }
        window.setContentSize(NSSize(width: 400, height: 560))
        window.center()
    }

    /// Enough of the title bar is on a screen to drag the window by.
    static func reachable(_ frame: NSRect, on screens: [NSRect]) -> Bool {
        let bar = NSRect(x: frame.minX, y: frame.maxY - 28, width: frame.width, height: 28)
        return screens.contains {
            let seen = $0.intersection(bar)
            return seen.width >= 80 && seen.height >= 14
        }
    }

    /// The side window's frame: the width the user gave it, within what fits.
    static func sideFrame(in area: NSRect, width: CGFloat) -> NSRect {
        let width = min(max(width > 0 ? width : 380, 340), max(340, area.width - 16))
        return NSRect(x: area.maxX - width - 8, y: area.minY + 8, width: width, height: area.height - 16)
    }

    func hide() {
        window?.orderOut(nil)
    }

    /// While Glide clicks, its clicks must reach the app underneath the panel.
    func setPassThrough(_ on: Bool) {
        window?.ignoresMouseEvents = on
    }

    /// Down the right edge of the screen, on top of the work.
    private func dock(on screen: NSScreen? = nil) {
        guard let window, let area = (screen ?? NSScreen.main ?? window.screen)?.visibleFrame else { return }
        window.level = .floating
        window.setFrame(Self.sideFrame(in: area, width: UserDefaults.standard.double(forKey: Self.sideWidthKey)), display: true)
    }

    /// The user's choice, from the chat header: on the side and on top, or an ordinary window.
    private func toggleSide() {
        Prefs.chatOnSide.toggle()
        guard let window else { return }
        if Prefs.chatOnSide { return dock() }
        window.level = .normal
        restoreFrame(window)
    }

    /// Shows the current conversation. Changes nothing else, and leaves the window where it is if already open.
    func show() {
        if window == nil {
            let size = NSRect(x: 0, y: 0, width: 400, height: 560)
            let w = NSWindow(contentRect: size, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: ChatView(log: .shared, send: send, newConversation: newConversation, modelChanged: modelChanged, voice: voice, stop: stop,
                                                        toggleSide: { [weak self] in self?.toggleSide() }, draft: draft,
                                                        markArea: { [weak self] in self?.markArea() }, hooks: hooks))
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
            w.makeSolid()
            restoreFrame(w)
            window = w
        }
        if !isVisible, Prefs.chatOnSide { dock() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
