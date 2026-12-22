import AppKit
import SwiftUI

/// A shortcut drawn the way it sits on the keyboard.
struct Keycap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 19)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
    }
}

extension DictationKey {
    var short: String {
        switch self {
        case .rightOption: return "right ⌥"
        case .rightCommand: return "right ⌘"
        case .rightControl: return "right ⌃"
        case .rightShift: return "right ⇧"
        case .fn: return "fn"
        }
    }
}

final class MenuModel: ObservableObject {
    @Published var tick = 0
    var setPower: (Power) -> Void = { _ in }
    var setHandsFree: (Bool) -> Void = { _ in }
    var openChat: () -> Void = {}
    var typeRequest: () -> Void = {}
    var newConversation: () -> Void = {}
    var openSettings: () -> Void = {}
    var quit: () -> Void = {}
    var report: () -> Void = {}
    var status: () -> String? = { nil }
    var stop: () -> Void = {}
    var showGuide: () -> Void = {}
    var thingsToTry: () -> Void = {}
    var shortcuts: () -> Void = {}
    var checkEverything: () -> Void = {}
    var doNotInterrupt: () -> Bool = { false }
    var setDoNotInterrupt: (Bool) -> Void = { _ in }
    var runSaved: (SavedTask) -> Void = { _ in }
    var editSaved: () -> Void = {}
}

/// What opens from the menu bar, laid out like Control Center: tap a tile to switch that mode.
struct MenuPanel: View {
    @ObservedObject var model: MenuModel
    @AppStorage(Theme.key) private var theme = Theme.standard
    @ObservedObject private var updater = Updater.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var power: () -> Power = { Power.saved }
    var missing: () -> [Permission] = { Permission.missing }
    var setupLeft: () -> Int? = { Guide.stepsLeft() }
    var saved: () -> [SavedTask] = { SavedTasks.shared.all }
    var updateState: (() -> Updater.State)?
    var ultraFree: () -> Bool = { Prefs.ultraFree }
    var unrestricted: () -> Bool = { Prefs.unrestricted }

    var body: some View {
        let blocked = missing()
        let p = power()
        let paused = p.paused()
        let running = p.main && !paused
        let off = running ? nil : "Turn Glide on first"
        VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Glide").font(.system(size: 15, weight: .semibold))
                    if let note = note(p) {
                        Text(note).font(.system(size: 10.5)).foregroundStyle(Self.isUltraNote(note) ? Color.orange : Color.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Toggle("Glide", isOn: Binding(get: { on(p) }, set: { _ in model.setPower(p.toggledAll()) }))
                    .toggleStyle(ThemedSwitch())
                    .labelsHidden()
                    .fixedSize()
                    .help("Turn Glide off or on" + (Shortcuts.label(.toggleGlide).map { " (\($0))" } ?? ""))
            }
            .padding(.horizontal, 6)
            .frame(height: 34)

            if let status = model.status() {
                HStack(spacing: 8) {
                    Text(status).font(.system(size: 11.5)).lineLimit(1)
                    Spacer()
                    Button("Stop") { model.stop() }.controlSize(.small)
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(card(14))
            }

            if let row = Self.updateRow(updateState?() ?? updater.state) {
                updateCard(row)
            }

            if let left = setupLeft() {
                finishSetup(left)
            } else if !blocked.isEmpty {
                setup(blocked)
            }

            HStack(spacing: 8) {
                tile("Assistant", p.assistant ? "On, \(Prefs.shortcutLabel)" : "Off", icon: "sparkles", isOn: p.assistant, enabled: running,
                     help: off ?? ["Does tasks on your screen", Self.onNote(ultraFree: ultraFree(), unrestricted: unrestricted())]
                         .compactMap { $0 }.joined(separator: ". ")) {
                    var next = p
                    next.assistant.toggle()
                    model.setPower(next)
                }
                tile("Voice typing", p.dictation ? "On, \(Prefs.dictationKey.short)" : "Off", icon: "keyboard", isOn: p.dictation, enabled: running,
                     help: off ?? "Types what you say, where your cursor is") {
                    var next = p
                    next.dictation.toggle()
                    model.setPower(next)
                }
                // Turning hands-free on also turns the assistant on, so it only needs Glide on.
                tile("Hands-free", Prefs.handsFree && p.assistantActive() ? "On" : "Off", icon: "waveform", isOn: Prefs.handsFree && p.assistantActive(), enabled: running,
                     help: off ?? "The assistant, without holding a key") {
                    model.setHandsFree(!(Prefs.handsFree && p.assistantActive()))
                }
            }

            HStack(spacing: 8) {
                action("Chat", icon: "bubble.left", key: .openChat) { model.openChat() }
                action("Type a task", icon: "character.cursor.ibeam", enabled: p.assistantActive(), key: .typeRequest,
                       why: off ?? "Turn the assistant on first") { model.typeRequest() }
                action("New chat", icon: "square.and.pencil", key: .newChat) { model.newConversation() }
                if paused {
                    action("Resume", icon: "play") { model.setPower(Power(assistant: p.assistant, dictation: p.dictation)) }
                } else {
                    action("Pause 1h", icon: "pause", enabled: on(p), key: .pauseHour, why: "Turn Glide on first") {
                        model.setPower(Power(assistant: p.assistant, dictation: p.dictation, pausedUntil: Date().addingTimeInterval(3600)))
                    }
                }
            }

            doNotInterrupt(enabled: p.assistantActive())
            savedTasks(enabled: p.assistantActive(), why: off ?? "Turn the assistant on first")

            HStack {
                footer("Settings", icon: "gearshape") { model.openSettings() }
                Spacer()
                Menu {
                    Button("Show the guide again", action: model.showGuide)
                    Button("Things to try", action: model.thingsToTry)
                    Button("Keyboard shortcuts", action: model.shortcuts)
                    Button("Check that everything works", action: model.checkEverything)
                    Divider()
                    Button("Report a problem", action: model.report)
                } label: {
                    Label("Help", systemImage: "questionmark.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 28)
                Spacer()
                footer("Quit", icon: "power") { model.quit() }
            }
            .frame(height: 28)
        }
        .padding(10)
        .frame(width: 320)
        .tint(.primary)
    }

    private func finishSetup(_ left: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("Finish setup").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.orange)
                Text(left == 1 ? "1 step left" : "\(left) steps left").font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer()
            Button("Continue setup", action: model.showGuide).controlSize(.small)
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.orange.opacity(0.12)))
    }

    private func setup(_ blocked: [Permission]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(blocked.count == 1 ? "Glide needs 1 more thing" : "Glide needs \(blocked.count) more things", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.orange)
            ForEach(blocked) { permission in
                HStack(spacing: 8) {
                    Image(systemName: permission.icon).font(.system(size: 12)).frame(width: 18)
                    Text(permission.title).font(.system(size: 12)).lineLimit(1)
                    Spacer()
                    Button("Allow") { permission.ask() }
                        .controlSize(.small)
                        .accessibilityLabel("Allow \(permission.title)")
                }
                .help(permission.why)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.orange.opacity(0.12)))
    }

    private func doNotInterrupt(enabled: Bool) -> some View {
        let on = model.doNotInterrupt()
        return HStack(spacing: 8) {
            Image(systemName: on ? "moon.fill" : "moon").font(.system(size: 12)).frame(width: 18)
                .foregroundStyle(on ? theme.ink : Color.primary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Don't interrupt").font(.system(size: 11.5))
                Text(!on ? "Keep going while you use the Mac" : model.status() == nil ? "On for your next task" : "On until this task ends")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer()
            Toggle("Don't interrupt", isOn: Binding(get: { on }, set: { model.setDoNotInterrupt($0) }))
                .toggleStyle(ThemedSwitch())
                .labelsHidden()
                .fixedSize()
                .disabled(!enabled && !on)
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(card(14))
        .help("While Glide works, your clicks, keys and hands-free talk won't pause it. Esc still does" + (Shortcuts.label(.toggleDoNotInterrupt).map { " (\($0))" } ?? ""))
    }

    private func savedTasks(enabled: Bool, why: String) -> some View {
        let tasks = saved()
        return HStack(spacing: 8) {
            Image(systemName: "bookmark").font(.system(size: 12)).frame(width: 18)
            Text("Saved tasks").font(.system(size: 11.5)).lineLimit(1)
            Spacer()
            Menu {
                ForEach(tasks) { task in
                    Button(task.name) { model.runSaved(task) }.disabled(!enabled)
                }
                if !tasks.isEmpty { Divider() }
                Button(tasks.isEmpty ? "Save a task…" : "Edit saved tasks…", action: model.editSaved)
            } label: {
                Text(tasks.isEmpty ? "Add" : "Run").font(.system(size: 11.5))
            }
            .menuStyle(.button)
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(card(14))
        .help(tasks.isEmpty ? "Name a request to run it again from here or by voice"
              : enabled ? "Or say \"run\" and its name" : why)
    }

    private func on(_ p: Power) -> Bool { p.assistantActive() || p.dictationActive() }

    static let ultraNote = "Ultra free: asks only before paying or deleting"

    static let unrestrictedNote = "Unrestricted: asks nothing"

    static func isUltraNote(_ note: String) -> Bool { note == ultraNote || note == unrestrictedNote }

    /// Said when Glide is on: only the modes that take questions away are worth a reminder.
    static func onNote(ultraFree: Bool, unrestricted: Bool = false) -> String? {
        unrestricted ? unrestrictedNote : ultraFree ? ultraNote : nil
    }

    /// The menu's update row: only when a new version waits; nothing otherwise.
    static func updateRow(_ state: Updater.State) -> (title: String, detail: String)? {
        switch state {
        case let .ready(version): return ("Update \(version) is ready", "Installs when you are idle")
        case let .confirm(version): return ("Update \(version) is ready", "Install it in Settings")
        default: return nil
        }
    }

    private func updateCard(_ row: (title: String, detail: String)) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle").foregroundStyle(theme.ink).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.system(size: 11.5, weight: .semibold))
                Text(row.detail).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer()
            Button("Settings", action: model.openSettings).controlSize(.small).accessibilityLabel("Open Settings")
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(card(14))
    }

    /// Only said when something is unusual; "on" needs no words.
    private func note(_ p: Power) -> String? {
        if let until = p.pausedUntil, p.paused() {
            return "Paused until \(until.formatted(date: .omitted, time: .shortened))"
        }
        return on(p) ? Self.onNote(ultraFree: ultraFree(), unrestricted: unrestricted()) : "Off. " + (Shortcuts.label(.toggleGlide).map { "\($0) turns it on" } ?? "Turn it on here")
    }

    private func card(_ radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.ultraThinMaterial)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
    }

    private func tile(_ title: String, _ detail: String, icon: String, isOn: Bool, enabled: Bool, help: String,
                      action: @escaping () -> Void) -> some View {
        let lit = isOn && enabled
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? false : lit)
                    .foregroundStyle(lit ? theme.onInk : Color.primary.opacity(0.85))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(lit ? theme.ink : Color.primary.opacity(0.12)))
                    .animation(Motion.tileColour(reduceMotion: reduceMotion), value: lit)
                Spacer(minLength: 10)
                Text(title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 104)
            .background(card(16))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .help(help)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityHint("Turns it on or off")
    }

    private func action(_ title: String, icon: String, enabled: Bool = true, key: GlideAction? = nil, why: String = "",
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 15)).frame(height: 18)
                Text(title).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 58)
            .background(card(14))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .help(!enabled ? why : key.flatMap { Shortcuts.label($0) }.map { "\(title) (\($0))" } ?? title)
    }

    private func footer(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hovering(configuration: configuration)
    }

    private struct Hovering: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @StateObject private var hover = HoverState()

        var body: some View {
            configuration.label
                .opacity(enabled ? 1 : 0.4)
                .brightness(enabled && hover.on ? 0.05 : 0)
                .animation(.easeOut(duration: 0.12), value: hover.on)
                .pressFeedback(configuration.isPressed)
                .onHover { hover.on = $0 }
        }
    }
}
