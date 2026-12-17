import AppKit
import SwiftUI

/// What has happened in the current session: each request, the steps Glide took for it, and how it ended.
/// The shared log is saved to disk so a restart keeps the chat; "New conversation" clears it.
@MainActor
final class ChatLog: ObservableObject {
    struct Turn: Identifiable, Equatable, Codable {
        enum Outcome: Equatable, Codable {
            case working, replied(String), failed(String)
        }
        let id = UUID()
        let request: String
        let spoken: Bool
        var steps: [Step] = []
        var outcome = Outcome.working

        private enum CodingKeys: String, CodingKey { case request, spoken, steps, outcome }
    }

    struct Step: Equatable, Codable {
        let text: String
        /// Written by Glide to the user, as opposed to something it did.
        let said: Bool
    }

    static let shared = ChatLog(persistent: true)
    @Published private(set) var turns: [Turn] = [] {
        didSet { save() }
    }

    private static let keep = 100
    private let persistent: Bool
    private var saving: Task<Void, Never>?
    private static var file: URL { Journal.home.appendingPathComponent("chat.json") }

    init(persistent: Bool = false) {
        self.persistent = persistent
        guard persistent, let data = try? Data(contentsOf: Self.file),
              var saved = try? JSONDecoder().decode([Turn].self, from: data) else { return }
        // The task did not survive the restart.
        for i in saved.indices where saved[i].outcome == .working { saved[i].outcome = .replied("Interrupted") }
        turns = Array(saved.suffix(Self.keep))
    }

    private func save() {
        guard persistent else { return }
        saving?.cancel()
        let snapshot = Array(turns.suffix(Self.keep))
        saving = Task { [snapshot] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            let url = Self.file
            if snapshot.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else if let data = try? JSONEncoder().encode(snapshot) {
                try? FileManager.default.createDirectory(at: Journal.home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func asked(_ request: String) {
        let text = spokenText(request, limit: 4000)
        turns.append(Turn(request: text, spoken: request.hasPrefix("(spoken)") || request.hasPrefix("(heard hands-free)")))
        if turns.count > 200 { turns.removeFirst() }
    }

    func step(_ what: String, said: Bool = false) {
        let step = Step(text: what, said: said)
        guard let i = open, turns[i].steps.last != step else { return }
        turns[i].steps.append(step)
    }

    func ended(_ outcome: Turn.Outcome) {
        guard let last = open else { return }
        // The final message also arrives as the last thing said.
        if case .replied(let text) = outcome, turns[last].steps.last == Step(text: text.trimmingCharacters(in: .whitespacesAndNewlines), said: true) {
            turns[last].steps.removeLast()
        }
        // A follow-up sent while a task runs joins that task, so one ending closes them all.
        for i in turns.indices where i != last && turns[i].outcome == .working { turns[i].outcome = .replied("Continued below") }
        turns[last].outcome = outcome
    }

    func clear() { turns = [] }

    private var open: Int? { turns.lastIndex { $0.outcome == .working } }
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

struct ChatView: View {
    @ObservedObject var log: ChatLog
    /// Returns false when the message could not be taken, so the draft is kept.
    var send: (String) -> Bool
    var newConversation: () -> Void
    var setComplex: (Bool) -> Void = { _ in }
    @ObservedObject var voice: ChatVoice
    @StateObject private var draft = Draft()
    @State private var confirmingClear = false
    @AppStorage(Theme.key) private var theme = Theme.standard
    @AppStorage("complexMode") private var complex = false

    final class Draft: ObservableObject { @Published var text = "" }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Picker("Mode", selection: Binding(get: { complex }, set: { setComplex($0) })) {
                    Text("Quick").tag(false)
                    Text("Complex").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)
                // Changing the model under a running task would restart it.
                .disabled(log.turns.last?.outcome == .working)
                .help("Complex is for long jobs: a stronger model, file access, and you can guide it as it works")
                HStack {
                    Spacer()
                    Button(action: { if log.turns.count > 1 { confirmingClear = true } else { newConversation() } }) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 30, height: 30)
                            .background(Color.primary.opacity(0.07), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(log.turns.isEmpty)
                    .opacity(log.turns.isEmpty ? 0.4 : 1)
                    .help("New conversation")
                    .accessibilityLabel("New conversation")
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
                    Text(complex ? "What's the job?" : "What can I do for you?").font(.system(size: 15, weight: .semibold))
                    Text(complex
                         ? "Give me all of it in one go: what you want, any files to use and anything to avoid. I'll keep you posted here, and you can change things as I work."
                         : "Ask by voice or type below. Everything Glide does shows up here.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 270)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 26) {
                            ForEach(log.turns) { turn in
                                TurnView(turn: turn, retry: { _ = send(turn.request) }).id(turn.id)
                            }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    .onAppear { proxy.scrollTo("end") }
                    // Only a new request pulls the view down, so scrolling up to read is not undone by every step.
                    .onChange(of: log.turns.count) { proxy.scrollTo("end") }
                }
            }
            if voice.on { voiceBar } else { composer }
        }
        .frame(minWidth: 340, minHeight: 360)
        .tint(theme.accent ?? .gray)
        .confirmationDialog("Clear this conversation?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { newConversation() }
            Button("Cancel", role: .cancel) {}
        }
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
                .buttonStyle(.plain)
                .accessibilityLabel(voice.listening ? "Send what you said" : "Start talking")
                HStack {
                    if voice.listening { modeButton("xmark", "Cancel, send nothing") { voice.cancel() } }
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
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private var composer: some View {
            HStack(alignment: .bottom, spacing: 8) {
                // Not a multi-line TextField: that keeps its old wrapping width when the window is resized and cuts text off.
                Text(draft.text.isEmpty ? " " : draft.text + " ")
                    .font(.system(size: 13))
                    .lineLimit(6)
                    .padding(.horizontal, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hidden()
                    .overlay(alignment: .topLeading) {
                        if draft.text.isEmpty {
                            Text(log.turns.last?.outcome == .working ? "Add or change something" : "Ask Glide to do something")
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
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(empty ? Color.primary.opacity(0.4) : theme.onInk)
                        .frame(width: 30, height: 30)
                        .background(empty ? Color.primary.opacity(0.08) : theme.ink, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(empty)
                .accessibilityLabel("Send")
            }
            .padding(6)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 21, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .padding(.top, 6)
    }

    private var empty: Bool { draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func submit() {
        guard !empty, send(draft.text) else { return }
        draft.text = ""
    }
}

private struct TurnView: View {
    let turn: ChatLog.Turn
    var retry: () -> Void
    @AppStorage(Theme.key) private var theme = Theme.standard

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Spacer(minLength: 48)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if turn.spoken {
                        Image(systemName: "waveform").font(.system(size: 10)).opacity(0.75).accessibilityLabel("Spoken")
                    }
                    Text(turn.request).textSelection(.enabled)
                }
                .font(.system(size: 13))
                .lineSpacing(2)
                .foregroundStyle(theme.accent == nil ? Color.primary : .white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(theme.accent ?? Color.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            if !turn.steps.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(turn.steps.enumerated()), id: \.offset) { index, step in
                        let current = turn.outcome == .working && index == turn.steps.count - 1
                        if step.said {
                            Text(markdown(step.text))
                                .font(.system(size: 12.5)).lineSpacing(3).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 3)
                        } else {
                            HStack(alignment: .firstTextBaseline, spacing: 9) {
                                Image(systemName: current ? "circle.dotted" : "circle.fill")
                                    .font(.system(size: current ? 10 : 5, weight: .bold))
                                    .foregroundStyle(theme.accent ?? Color.secondary)
                                    .frame(width: 12)
                                Text(step.text).font(.system(size: 11.5)).foregroundStyle(current ? Color.primary : .secondary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            switch turn.outcome {
            case .working:
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("Working").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .padding(.leading, 4)
            case .replied(let text):
                Text(markdown(text)).font(.system(size: 13)).lineSpacing(3).textSelection(.enabled)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .failed(let why):
                VStack(alignment: .leading, spacing: 8) {
                    Label(why, systemImage: "exclamationmark.circle").font(.system(size: 12.5)).foregroundStyle(.red)
                        .textSelection(.enabled)
                    Button("Try again", action: retry).controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }
}

@MainActor
final class ChatWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard ComplexMode.on else { return true }
        let working = ChatLog.shared.turns.last?.outcome == .working
        let alert = NSAlert()
        alert.messageText = "Close the Complex mode window?"
        alert.informativeText = (working ? "Glide will keep working on your task. " : "Complex mode stays on. ")
            + "You can open this window again from Glide in the menu bar."
        alert.addButton(withTitle: "Keep it open")
        alert.addButton(withTitle: "Close")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        if voice.listening { voice.cancel() }
    }
    private let send: (String) -> Bool
    private let newConversation: () -> Void
    private let setComplex: (Bool) -> Void
    private let voice: ChatVoice

    var isVisible: Bool { window?.isVisible == true }

    init(voice: ChatVoice, send: @escaping (String) -> Bool, newConversation: @escaping () -> Void, setComplex: @escaping (Bool) -> Void) {
        self.voice = voice
        self.send = send
        self.newConversation = newConversation
        self.setComplex = setComplex
        super.init()
    }

    /// While Glide clicks, its clicks must reach the app underneath the panel.
    func setPassThrough(_ on: Bool) {
        window?.ignoresMouseEvents = on
    }

    /// Complex mode keeps the chat down the right edge of the screen, on top of the work.
    func dock(_ on: Bool) {
        guard let window else { return }
        window.level = on ? .floating : .normal
        guard on, let area = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        window.setFrame(NSRect(x: area.maxX - 388, y: area.minY + 8, width: 380, height: area.height - 16), display: true, animate: true)
    }

    func show() {
        if window == nil {
            let size = NSRect(x: 0, y: 0, width: 400, height: 560)
            let w = NSWindow(contentRect: size, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: ChatView(log: .shared, send: send, newConversation: newConversation, setComplex: setComplex, voice: voice))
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
            w.setContentSize(NSSize(width: 400, height: 560))
            w.center()
            w.setFrameAutosaveName("GlideChat")
            w.makeTranslucent(.underWindowBackground)
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
