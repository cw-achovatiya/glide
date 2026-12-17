import AppKit
import SwiftUI

/// What has happened in the current session: each request, the steps Glide took for it, and how it ended.
/// Kept in memory only, and cleared by "New conversation".
@MainActor
final class ChatLog: ObservableObject {
    struct Turn: Identifiable, Equatable {
        enum Outcome: Equatable {
            case working, replied(String), failed(String)
        }
        let id = UUID()
        let request: String
        let spoken: Bool
        var steps: [String] = []
        var outcome = Outcome.working
    }

    static let shared = ChatLog()
    @Published private(set) var turns: [Turn] = []

    func asked(_ request: String) {
        let text = spokenText(request, limit: 4000)
        turns.append(Turn(request: text, spoken: request.hasPrefix("(spoken)") || request.hasPrefix("(heard hands-free)")))
        if turns.count > 200 { turns.removeFirst() }
    }

    func step(_ what: String) {
        guard let i = open, turns[i].steps.last != what else { return }
        turns[i].steps.append(what)
    }

    func ended(_ outcome: Turn.Outcome) {
        guard let last = open else { return }
        // A follow-up sent while a task runs joins that task, so one ending closes them all.
        for i in turns.indices where i != last && turns[i].outcome == .working { turns[i].outcome = .replied("Continued below") }
        turns[last].outcome = outcome
    }

    func clear() { turns = [] }

    private var open: Int? { turns.lastIndex { $0.outcome == .working } }
}

struct ChatView: View {
    @ObservedObject var log: ChatLog
    var send: (String) -> Void
    var newConversation: () -> Void
    @StateObject private var draft = Draft()
    @AppStorage(Theme.key) private var theme = Theme.graphite

    final class Draft: ObservableObject { @Published var text = "" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("This session").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("New conversation", action: newConversation).disabled(log.turns.isEmpty)
            }
            .padding(.leading, 78)
            .padding(.trailing, 12)
            .frame(height: 38)
            Divider()
            if log.turns.isEmpty {
                VStack(spacing: 6) {
                    Text("Nothing yet").font(.system(size: 14, weight: .medium))
                    Text("Ask Glide something, by voice or below. What it does will show up here.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            ForEach(log.turns) { turn in
                                TurnView(turn: turn).id(turn.id)
                            }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .padding(16)
                    }
                    .onAppear { proxy.scrollTo("end") }
                    .onChange(of: log.turns) { proxy.scrollTo("end") }
                }
            }
            Divider()
            HStack(spacing: 8) {
                TextField("Ask Glide to do something", text: $draft.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .onSubmit(submit)
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 26))
                }
                .buttonStyle(.plain)
                .foregroundStyle(empty ? Color.secondary : theme.ink)
                .disabled(empty)
                .accessibilityLabel("Send")
            }
            .padding(12)
        }
        .frame(minWidth: 340, minHeight: 360)
        .tint(.gray)
    }

    private var empty: Bool { draft.text.trimmingCharacters(in: .whitespaces).isEmpty }

    private func submit() {
        guard !empty else { return }
        let text = draft.text
        draft.text = ""
        send(text)
    }
}

private struct TurnView: View {
    let turn: ChatLog.Turn
    @AppStorage(Theme.key) private var theme = Theme.graphite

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
                .foregroundStyle(theme.accent == nil ? Color.primary : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(theme.accent ?? Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            if !turn.steps.isEmpty {
                // The path Glide took: a line, because these happened one after another.
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(turn.steps.enumerated()), id: \.offset) { _, step in
                        Text(step).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Capsule().fill(theme.ink.opacity(0.3)).frame(width: 2)
                }
                .padding(.leading, 4)
            }
            switch turn.outcome {
            case .working:
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("Working").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            case .replied(let text):
                Text(text).font(.system(size: 13)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .failed(let why):
                Label(why, systemImage: "exclamationmark.circle").font(.system(size: 12.5)).foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
    }
}

@MainActor
final class ChatWindow {
    private var window: NSWindow?
    private let send: (String) -> Void
    private let newConversation: () -> Void

    init(send: @escaping (String) -> Void, newConversation: @escaping () -> Void) {
        self.send = send
        self.newConversation = newConversation
    }

    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: ChatView(log: .shared, send: send, newConversation: newConversation)))
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "Glide Chat"
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 400, height: 560))
            w.center()
            w.setFrameAutosaveName("GlideChat")
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
