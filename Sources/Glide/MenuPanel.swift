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
    var setComplex: (Bool) -> Void = { _ in }
    var openChat: () -> Void = {}
    var typeRequest: () -> Void = {}
    var newConversation: () -> Void = {}
    var openSettings: () -> Void = {}
    var quit: () -> Void = {}
    var report: () -> Void = {}
    var status: () -> String? = { nil }
    var stop: () -> Void = {}
}

/// What opens from the menu bar, laid out like Control Center: tap a tile to switch that mode.
struct MenuPanel: View {
    @ObservedObject var model: MenuModel
    @ObservedObject var store: SpeechModelStore
    @AppStorage(Theme.key) private var theme = Theme.standard
    var power: () -> Power = { Power.saved }
    var missing: () -> [Permission] = { Permission.missing }

    var body: some View {
        let blocked = missing()
        let p = power()
        let paused = p.paused()
        let running = p.main && !paused
        VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Glide").font(.system(size: 15, weight: .semibold))
                    if let note = note(p) {
                        Text(note).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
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

            if !blocked.isEmpty { setup(blocked) }

            HStack(spacing: 8) {
                tile("Assistant", p.assistant ? "On, \(Prefs.shortcutLabel)" : "Off", icon: "sparkles", isOn: p.assistant, enabled: running,
                     help: "Does tasks on your screen") {
                    var next = p
                    next.assistant.toggle()
                    model.setPower(next)
                }
                tile("Voice typing", p.dictation ? "On, \(Prefs.dictationKey.short)" : "Off", icon: "keyboard", isOn: p.dictation, enabled: running,
                     help: "Types what you say, where your cursor is") {
                    var next = p
                    next.dictation.toggle()
                    model.setPower(next)
                }
                tile("Hands-free", Prefs.handsFree ? "On" : "Off", icon: "waveform", isOn: Prefs.handsFree, enabled: p.assistantActive(),
                     help: "The assistant, without holding a key") {
                    model.setHandsFree(!Prefs.handsFree)
                }
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Complex mode").font(.system(size: 12, weight: .semibold))
                    Text(ComplexMode.on ? "On" : "For long jobs, with a chat beside your work").font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if ComplexMode.on {
                    Button("Open window") { model.openChat() }
                        .controlSize(.small)
                        .disabled(!p.assistantActive())
                }
                Toggle("Complex mode", isOn: Binding(get: { ComplexMode.on }, set: { model.setComplex($0) }))
                    .toggleStyle(ThemedSwitch())
                    .labelsHidden()
                    .fixedSize()
                    .disabled(!p.assistantActive())
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
            .background(card(14))

            HStack(spacing: 8) {
                Text("Voice model").foregroundStyle(.secondary)
                Spacer()
                Menu(store.selected.name) {
                    ForEach(SpeechModel.listening.filter { store.state($0) == .installed }) { m in
                        Button(m.name) { store.select(m) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(card(14))

            HStack(spacing: 8) {
                action("Chat", icon: "bubble.left", key: .openChat) { model.openChat() }
                action("Type", icon: "character.cursor.ibeam", enabled: p.assistantActive(), key: .typeRequest) { model.typeRequest() }
                action("New chat", icon: "square.and.pencil", key: .newChat) { model.newConversation() }
                if paused {
                    action("Resume", icon: "play") { model.setPower(Power(assistant: p.assistant, dictation: p.dictation)) }
                } else {
                    action("Pause 1h", icon: "pause", enabled: on(p), key: .pauseHour) {
                        model.setPower(Power(assistant: p.assistant, dictation: p.dictation, pausedUntil: Date().addingTimeInterval(3600)))
                    }
                }
            }

            HStack {
                footer("Settings", icon: "gearshape") { model.openSettings() }
                Spacer()
                footer("Report a problem", icon: "ladybug") { model.report() }
                Spacer()
                footer("Quit", icon: "power") { model.quit() }
            }
            .frame(height: 28)
        }
        .padding(10)
        .frame(width: 320)
        .tint(.primary)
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
                    Button("Turn on") { permission.request() }
                        .controlSize(.small)
                        .accessibilityLabel("Turn on \(permission.title)")
                }
                .help(permission.why)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.orange.opacity(0.12)))
    }

    private func on(_ p: Power) -> Bool { p.assistantActive() || p.dictationActive() }

    /// Only said when something is unusual; "on" needs no words.
    private func note(_ p: Power) -> String? {
        if let until = p.pausedUntil, p.paused() {
            return "Paused until \(until.formatted(date: .omitted, time: .shortened))"
        }
        return on(p) ? nil : "Off. " + (Shortcuts.label(.toggleGlide).map { "\($0) turns it on" } ?? "Turn it on here")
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
                    .foregroundStyle(lit ? theme.onInk : Color.primary.opacity(0.85))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(lit ? theme.ink : Color.primary.opacity(0.12)))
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

    private func action(_ title: String, icon: String, enabled: Bool = true, key: GlideAction? = nil, action: @escaping () -> Void) -> some View {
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
        .help(key.flatMap { Shortcuts.label($0) }.map { "\(title) (\($0))" } ?? title)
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
                .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
                .brightness(enabled && hover.on ? 0.05 : 0)
                .onHover { hover.on = $0 }
        }
    }
}
