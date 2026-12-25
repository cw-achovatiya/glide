import AppKit
import SwiftUI

extension TaskStep.Kind {
    var title: String {
        switch self {
        case .command: return "Command"
        case .open: return "Open"
        case .ask: return "Ask Glide"
        }
    }

    var symbol: String {
        switch self {
        case .command: return "terminal"
        case .open: return "arrow.up.forward.app"
        case .ask: return "sparkles"
        }
    }
}

extension SavedTask {
    /// One line for a list: what kind of steps there are, or the words of a task that only asks.
    var summary: String {
        steps.map(\.kind) == [.ask] ? request : steps.map { $0.kind.title }.joined(separator: ", ")
    }
}

/// The sheet that writes a saved task: its name, then its steps in the order they run.
struct TaskEditor: View {
    private struct Draft: Identifiable {
        let id = UUID()
        var step: TaskStep
    }

    let store: SavedTasks
    var height = TaskEditor.size.height
    /// The task being changed; nil for a new one.
    let original: SavedTask?
    /// Worked out once: checking it again on every keystroke would sign the whole task each time.
    private let changedOutside: Bool
    /// The steps the sheet opened with.
    private let start: [TaskStep]
    @State private var name: String
    @State private var drafts: [Draft]
    @State private var problem: String?
    @State private var discarding = false
    @Environment(\.dismiss) private var dismiss

    static let size = CGSize(width: 520, height: 560)
    /// One line of the box for what to ask.
    private static let askLine: CGFloat = 16

    /// Leaves a margin inside the window the sheet hangs from, which can be as short as 420 points.
    @MainActor static func height(inside window: NSWindow?) -> CGFloat {
        guard let window = window?.sheetParent ?? window else { return size.height }
        return min(size.height, window.frame.height - 64)
    }

    /// `request` starts a new task with something already asked. Nothing is kept until the user presses Save.
    init(store: SavedTasks, original: SavedTask? = nil, request: String = "", height: CGFloat = TaskEditor.size.height) {
        self.store = store
        self.height = height
        self.original = original
        changedOutside = original.map { !store.locked && !store.isTrusted($0) } ?? false
        start = original?.steps ?? [TaskStep(kind: .ask, text: request)]
        _name = State(initialValue: original?.name ?? "")
        _drafts = State(initialValue: start.map { Draft(step: $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.xl) {
                    if changedOutside {
                        Label("This task was changed outside Glide. Check every step before you save.", systemImage: "exclamationmark.triangle.fill")
                            .font(DS.Font.label).foregroundStyle(DS.warn)
                            .padding(DS.Space.m)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DS.warnFill, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                    }
                    SettingsCard(footer: "Say \"run\" and this name, or pick it from the menu bar.") {
                        SettingsRow("Name") { GlideField("Name", text: $name, prompt: "Start my day").frame(width: 360) }
                    }
                    ForEach($drafts) { $draft in
                        section($draft)
                    }
                    HStack(spacing: DS.Space.m) {
                        Menu {
                            ForEach([TaskStep.Kind.command, .open, .ask], id: \.self) { kind in
                                Button { drafts.append(Draft(step: TaskStep(kind: kind, text: ""))) } label: {
                                    Label(kind.title, systemImage: kind.symbol)
                                }
                            }
                        } label: {
                            Label("Add step", systemImage: "plus")
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        Text("Steps run in order and stop if one fails.").font(DS.Font.caption).foregroundStyle(DS.secondary)
                    }
                }
                .padding(DS.Space.xl)
            }
            .overlayScrollbar()
            Rectangle().fill(DS.stroke).frame(height: 1)
            HStack(spacing: DS.Space.s) {
                Text(problem ?? " ").font(DS.Font.caption).foregroundStyle(DS.error).lineLimit(2)
                    .help(problem ?? "")
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Esc is this button too, and must not throw away a long script unasked.
                Button("Cancel") { if changed { discarding = true } else { dismiss() } }
                    .keyboardShortcut(.cancelAction)
                    .confirmationDialog("Discard your changes?", isPresented: $discarding) {
                        Button("Discard", role: .destructive) { dismiss() }
                        Button("Keep editing", role: .cancel) {}
                    }
                // Not Return alone, which starts a new line in a command.
                Button(original == nil ? "Save task" : "Save changes", action: save)
                    .buttonStyle(.glidePrimary(minWidth: 104))
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("⌘Return")
            }
            .padding(.horizontal, DS.Space.xl)
            .frame(height: 56)
        }
        .buttonStyle(.glideSecondary)
        .frame(width: Self.size.width, height: height)
        .background(DS.window)
        .onChange(of: name) { problem = nil }
        .onChange(of: drafts.map(\.step)) { problem = nil }
    }

    private var changed: Bool {
        name != (original?.name ?? "") || drafts.map(\.step) != start
    }

    private func section(_ draft: Binding<Draft>) -> some View {
        let id = draft.wrappedValue.id
        let index = drafts.firstIndex { $0.id == id } ?? 0
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.xs) {
                HStack(spacing: DS.Space.xs) {
                    // The symbols differ in width; the titles still line up.
                    Image(systemName: draft.wrappedValue.step.kind.symbol).frame(width: 20).accessibilityHidden(true)
                    Text("Step \(index + 1)")
                }
                .font(DS.Font.heading).foregroundStyle(DS.text)
                Spacer()
                stepButton("arrow.up", "Move step \(index + 1) up", disabled: index == 0) { move(id, by: -1) }
                stepButton("arrow.down", "Move step \(index + 1) down", disabled: index == drafts.count - 1) { move(id, by: 1) }
                stepButton("trash", "Remove step \(index + 1)", disabled: drafts.count == 1) { drafts.removeAll { $0.id == id } }
            }
            .padding(.leading, DS.Space.m)
            SettingsCard {
                SettingsRow("This step will") {
                    Picker("This step will", selection: draft.step.kind) {
                        ForEach([TaskStep.Kind.command, .open, .ask], id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).menuWidth(260)
                }
                CardDivider()
                fields(draft.step, afterCommand: drafts.prefix(index).contains { $0.step.kind == .command })
                CardDivider()
                Toggle(isOn: draft.step.asksFirst) { SettingsLabel("Ask me before this step") }
            }
        }
    }

    /// Looks the step up again: its number may have changed since the button was drawn.
    private func move(_ id: UUID, by step: Int) {
        guard let from = drafts.firstIndex(where: { $0.id == id }), drafts.indices.contains(from + step) else { return }
        drafts.swapAt(from, from + step)
    }

    private func stepButton(_ symbol: String, _ label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        RowIconButton(symbol, label) {
            // A field still being typed in would write into whichever step takes its place.
            NSApp.keyWindow?.makeFirstResponder(nil)
            action()
        }
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }

    /// Only near the limit: a count from zero says nothing.
    private static func counter(_ text: String) -> String? {
        let count = text.count, limit = SavedTasks.requestLimit
        return count > limit * 9 / 10 ? "\(count.formatted()) of \(limit.formatted()) characters." : nil
    }

    @ViewBuilder private func fields(_ step: Binding<TaskStep>, afterCommand: Bool) -> some View {
        switch step.wrappedValue.kind {
        case .command:
            VStack(alignment: .leading, spacing: DS.Space.s) {
                SettingsLabel("Command", more: "Something you would type in Terminal. It can be a whole script. Later lines run even if one fails, unless the script begins with `set\u{A0}-e`.")
                CommandBox(text: step.text, prompt: "open -a Calendar")
                Text("Runs on this Mac with the same access as Glide.").font(DS.Font.caption).foregroundStyle(DS.secondary)
            }
            .padding(DS.Space.m)
            CardDivider()
            chosen("Folder", text: step.folder, prompt: "Home folder", folders: true, files: false)
            CardDivider()
            Toggle(isOn: step.keepRunning) {
                SettingsLabel("Keeps running", detail: "For a server or anything that doesn't finish. It opens in Terminal.")
            }
            if !step.wrappedValue.keepRunning {
                CardDivider()
                SettingsRow("Give up after (seconds)") {
                    // Empty, not 0, when the step uses the usual limit.
                    GlideField("Give up after (seconds)", text: Binding(
                        get: { step.wrappedValue.timeout > 0 ? String(step.wrappedValue.timeout) : "" },
                        set: { step.wrappedValue.timeout = Int($0.filter(\.isNumber).prefix(6)) ?? 0 }),
                        prompt: String(TaskRunner.defaultTimeout))
                        .frame(width: 88)
                }
            }
        case .open:
            chosen("Open", text: step.text, prompt: "Notes, ~/Projects or example.com", folders: true, files: true)
        case .ask:
            let hint = [Self.counter(step.wrappedValue.text), afterCommand ? "Output from earlier commands is passed along." : nil].compactMap { $0 }.joined(separator: " ")
            // Whole lines, so the last one is never cut through.
            let lines = max(4, min(8, Int((height - 428) / Self.askLine)))
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text("What to ask").font(DS.Font.body).foregroundStyle(DS.text)
                // Without a hint the box takes its place, so nothing below moves when there is something to say.
                VStack(alignment: .leading, spacing: 6) {
                    GlideTextBox("What to ask", text: step.text, height: CGFloat(hint.isEmpty ? lines + 1 : lines) * Self.askLine, prompt: "Open my calendar, then read me today's meetings")
                    if !hint.isEmpty { Text(hint).font(DS.Font.caption).foregroundStyle(DS.secondary).lineLimit(1) }
                }
                .frame(height: CGFloat(lines) * Self.askLine + 2 * DS.Space.s + 20, alignment: .top)
            }
            .padding(DS.Space.m)
        }
    }

    private func chosen(_ label: String, text: Binding<String>, prompt: String, folders: Bool, files: Bool) -> some View {
        SettingsRow(label) {
            HStack(spacing: DS.Space.s) {
                // The whole path as a tooltip: what is saved must be readable.
                GlideField(label, text: text, prompt: prompt).help(text.wrappedValue)
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = folders
                    panel.canChooseFiles = files
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    text.wrappedValue = (url.path as NSString).abbreviatingWithTildeInPath
                }
            }
            .frame(width: 360)
        }
    }

    private func save() {
        let steps = drafts.map { draft -> TaskStep in
            var step = draft.step
            // Settings of another kind of step must not come along, unseen.
            if step.kind != .command { (step.folder, step.keepRunning, step.timeout) = ("", false, 0) }
            step.timeout = max(0, step.timeout)
            return step
        }
        problem = store.save(name: name, steps: steps, replacing: original)
        if problem == nil { dismiss() }
    }
}

/// A command or script. It grows until every line shows, because saving allows whatever it says.
struct CommandBox: View {
    @Binding var text: String
    let prompt: String
    @State private var focused = false

    var body: some View {
        CommandText(text: $text, focused: $focused)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(prompt).font(.system(size: 12, design: .monospaced)).foregroundStyle(DS.secondary).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .padding(DS.Space.s)
            .fieldSurface(focused: focused)
    }
}

/// Not a `TextEditor`: that one turns straight quotes and double dashes into typographic ones, which breaks commands.
struct CommandText: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool

    final class Box: NSTextView {
        var focusChanged: (Bool) -> Void = { _ in }

        override func becomeFirstResponder() -> Bool {
            let done = super.becomeFirstResponder()
            if done { focusChanged(true) }
            return done
        }

        override func resignFirstResponder() -> Bool {
            let done = super.resignFirstResponder()
            if done { focusChanged(false) }
            return done
        }

        /// Tab goes to the next field, as in the rest of the sheet.
        override func insertTab(_ sender: Any?) { window?.selectNextKeyView(sender) }
        override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(sender) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CommandText
        init(_ parent: CommandText) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Box {
        let view = Box()
        view.delegate = context.coordinator
        view.string = text
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textColor = NSColor(DS.text)
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityLabel("Command")
        return view
    }

    func updateNSView(_ view: Box, context: Context) {
        context.coordinator.parent = self
        // After the current turn: focus can move while SwiftUI is updating.
        view.focusChanged = { on in DispatchQueue.main.async { focused = on } }
        if view.string != text { view.string = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Box, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let font = nsView.font ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
        return CGSize(width: width, height: Self.height(of: nsView.string, font: font, width: width))
    }

    /// The height every line needs, a last empty one included.
    static func height(of text: String, font: NSFont, width: CGFloat) -> CGFloat {
        let shown = text.isEmpty || text.hasSuffix("\n") ? text + " " : text
        let box = (shown as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return ceil(box.height)
    }
}
