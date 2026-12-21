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
    @State private var name: String
    @State private var drafts: [Draft]
    @State private var problem: String?
    @State private var discarding = false
    @Environment(\.dismiss) private var dismiss

    static let size = CGSize(width: 520, height: 560)

    /// Leaves a margin inside the window the sheet hangs from, which can be as short as 420 points.
    @MainActor static func height(inside window: NSWindow?) -> CGFloat {
        guard let window = window?.sheetParent ?? window else { return size.height }
        return min(size.height, window.frame.height - 64)
    }

    init(store: SavedTasks, original: SavedTask? = nil, height: CGFloat = TaskEditor.size.height) {
        self.store = store
        self.height = height
        self.original = original
        changedOutside = original.map { !store.locked && !store.isTrusted($0) } ?? false
        _name = State(initialValue: original?.name ?? "")
        _drafts = State(initialValue: (original?.steps ?? [TaskStep(kind: .ask, text: "")]).map { Draft(step: $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if changedOutside {
                    Label("This task was changed outside Glide. Check every step before you save.", systemImage: "exclamationmark.triangle.fill")
                }
                Section {
                    TextField("Name", text: $name, prompt: Text("Start my day"))
                } footer: {
                    Text("Say \"run\" and this name, or pick it from the menu bar.")
                }
                ForEach($drafts) { $draft in
                    section($draft)
                }
                Section {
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
                } footer: {
                    Text("Steps run in order and stop if one fails.")
                }
            }
            .formStyle(.grouped)
            // Always-on scroll bars are a heavy grey strip on this dark sheet; scrolling works without them.
            .scrollIndicators(.never)
            Divider()
            HStack(spacing: 8) {
                Text(problem ?? " ").font(.caption).foregroundStyle(Color.red).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Esc is this button too, and must not throw away a long script unasked.
                Button("Cancel") { if changed { discarding = true } else { dismiss() } }
                    .keyboardShortcut(.cancelAction)
                    .confirmationDialog("Discard your changes?", isPresented: $discarding) {
                        Button("Discard", role: .destructive) { dismiss() }
                        Button("Keep editing", role: .cancel) {}
                    }
                Button(original == nil ? "Save task" : "Save changes", action: save)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .frame(height: 56)
        }
        .frame(width: Self.size.width, height: height)
    }

    private var changed: Bool {
        name != (original?.name ?? "") || drafts.map(\.step) != (original?.steps ?? [TaskStep(kind: .ask, text: "")])
    }

    private func section(_ draft: Binding<Draft>) -> some View {
        let id = draft.wrappedValue.id
        let index = drafts.firstIndex { $0.id == id } ?? 0
        return Section {
            Picker("Does", selection: draft.step.kind) {
                ForEach([TaskStep.Kind.command, .open, .ask], id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            fields(draft.step)
            Toggle("Ask me before this step", isOn: draft.step.asksFirst)
        } header: {
            HStack(spacing: 4) {
                Label("Step \(index + 1)", systemImage: draft.wrappedValue.step.kind.symbol)
                Spacer()
                stepButton("arrow.up", "Move step \(index + 1) up", disabled: index == 0) { drafts.swapAt(index, index - 1) }
                stepButton("arrow.down", "Move step \(index + 1) down", disabled: index == drafts.count - 1) { drafts.swapAt(index, index + 1) }
                stepButton("trash", "Remove step \(index + 1)", disabled: drafts.count == 1) { drafts.removeAll { $0.id == id } }
            }
        }
    }

    private func stepButton(_ symbol: String, _ label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            // A field still being typed in would write into whichever step takes its place.
            NSApp.keyWindow?.makeFirstResponder(nil)
            action()
        } label: { Image(systemName: symbol).frame(width: 22, height: 20).contentShape(Rectangle()) }
            .buttonStyle(.borderless)
            .disabled(disabled)
            .help(label)
            .accessibilityLabel(label)
    }

    @ViewBuilder private func fields(_ step: Binding<TaskStep>) -> some View {
        switch step.wrappedValue.kind {
        case .command:
            VStack(alignment: .leading, spacing: 6) {
                Text("Command")
                TextField("Command", text: step.text, prompt: Text("npm run dev"), axis: .vertical)
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .font(.system(size: 12, design: .monospaced))
                    // Every line shows: saving allows whatever the command says.
                    .lineLimit(nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Can be a whole script: Option-Return starts a new line. Later lines run even if one fails, unless the script begins with set -e.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            chosen("Folder", text: step.folder, prompt: "Home folder", folders: true, files: false)
            Toggle(isOn: step.keepRunning) {
                Text("Keeps running")
                Text("For a server or anything that doesn't finish. It opens in Terminal.")
            }
            if !step.wrappedValue.keepRunning {
                // Empty, not 0, when the step uses the usual limit.
                TextField("Give up after (seconds)", text: Binding(
                    get: { step.wrappedValue.timeout > 0 ? String(step.wrappedValue.timeout) : "" },
                    set: { step.wrappedValue.timeout = Int($0.filter(\.isNumber).prefix(6)) ?? 0 }),
                    prompt: Text(String(TaskRunner.defaultTimeout)))
            }
            Text("Runs on this Mac with the same access as Glide.").font(.caption).foregroundStyle(.secondary)
        case .open:
            chosen("Open", text: step.text, prompt: "Notes, ~/Projects or example.com", folders: true, files: true)
        case .ask:
            VStack(alignment: .leading, spacing: 6) {
                Text("What to ask")
                TextEditor(text: step.text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .frame(height: max(64, min(132, height - 428)))
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .accessibilityLabel("What to ask")
                Text("\(step.wrappedValue.text.count.formatted()) of \(SavedTasks.requestLimit.formatted()) characters. Output from earlier commands is passed along.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func chosen(_ label: String, text: Binding<String>, prompt: String, folders: Bool, files: Bool) -> some View {
        HStack {
            TextField(label, text: text, prompt: Text(prompt), axis: .vertical)
                .lineLimit(nil)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = folders
                panel.canChooseFiles = files
                guard panel.runModal() == .OK, let url = panel.url else { return }
                text.wrappedValue = (url.path as NSString).abbreviatingWithTildeInPath
            }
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
