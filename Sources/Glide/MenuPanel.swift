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
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .shadow(color: .black.opacity(0.25), radius: 0, x: 0, y: 1)
            )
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
}

/// What opens from the menu bar: the three ways to use Glide, each with its switch and its key.
struct MenuPanel: View {
    @ObservedObject var model: MenuModel
    @ObservedObject var store: SpeechModelStore
    var power: () -> Power = { Power.saved }

    var body: some View {
        let p = power()
        let paused = p.paused()
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(LinearGradient(colors: [.teal, Color(red: 0.05, green: 0.42, blue: 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .saturation(on(p) ? 1 : 0)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Glide").font(.system(size: 14, weight: .semibold))
                    Text(status(p)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Toggle("Glide", isOn: Binding(get: { on(p) }, set: { _ in model.setPower(p.toggledAll()) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            .padding(14)

            VStack(spacing: 6) {
                mode("Assistant", "Does tasks on your screen", icon: "sparkles", key: Prefs.shortcutLabel,
                     isOn: p.assistant, enabled: !paused) { value in
                    var next = p
                    next.assistant = value
                    model.setPower(next)
                }
                mode("Voice typing", "Types where your cursor is", icon: "keyboard", key: Prefs.dictationKey.short,
                     isOn: p.dictation, enabled: !paused) { value in
                    var next = p
                    next.dictation = value
                    model.setPower(next)
                }
                mode("Hands-free", "Assistant without holding a key", icon: "waveform", key: nil,
                     isOn: Prefs.handsFree, enabled: p.assistantActive()) { model.setHandsFree($0) }
            }
            .padding(.horizontal, 10)

            HStack(spacing: 8) {
                Text("Voice model").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Menu(store.selected.name) {
                    ForEach(SpeechModel.listening.filter { store.state($0) == .installed }) { m in
                        Button(m.name) { store.select(m) }
                    }
                }
                .menuStyle(.borderlessButton)
                .font(.system(size: 12))
                .fixedSize()
            }
            .padding(.horizontal, 16)
            .frame(height: 38)

            Divider()
            VStack(spacing: 1) {
                row("Chat", icon: "bubble.left.and.bubble.right") { model.openChat() }
                row("Type a request", icon: "text.cursor", enabled: p.assistantActive()) { model.typeRequest() }
                row("New conversation", icon: "square.and.pencil") { model.newConversation() }
                if paused {
                    row("Resume Glide", icon: "play") { model.setPower(Power(assistant: p.assistant, dictation: p.dictation)) }
                } else {
                    row("Pause for 1 hour", icon: "pause", enabled: on(p)) {
                        model.setPower(Power(assistant: p.assistant, dictation: p.dictation, pausedUntil: Date().addingTimeInterval(3600)))
                    }
                }
            }
            .padding(6)
            Divider()
            VStack(spacing: 1) {
                row("Settings", icon: "gearshape") { model.openSettings() }
                row("Quit Glide", icon: "power") { model.quit() }
            }
            .padding(6)
        }
        .frame(width: 320)
        .tint(.teal)
    }

    private func on(_ p: Power) -> Bool { p.assistantActive() || p.dictationActive() }

    private func status(_ p: Power) -> String {
        if let until = p.pausedUntil, p.paused() {
            return "Paused until \(until.formatted(date: .omitted, time: .shortened))"
        }
        return on(p) ? "On. ⌃⌥G turns it off" : "Off. ⌃⌥G turns it on"
    }

    private func mode(_ title: String, _ detail: String, icon: String, key: String?, isOn: Bool, enabled: Bool,
                      set: @escaping (Bool) -> Void) -> some View {
        let lit = isOn && enabled
        return HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(lit ? Color.white : Color.secondary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(lit ? Color.teal : Color.primary.opacity(0.07)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 12.5, weight: .medium))
                    if let key { Keycap(text: key) }
                }
                Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: Binding(get: { isOn }, set: set))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .disabled(!enabled)
        }
        .padding(.horizontal, 8)
        .frame(height: 50)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(lit ? Color.teal.opacity(0.10) : Color.primary.opacity(0.035)))
    }

    private func row(_ title: String, icon: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(.secondary)
                Text(title)
                Spacer()
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
        .disabled(!enabled)
    }
}

private struct MenuRowStyle: ButtonStyle {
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
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(enabled && (hover.on || configuration.isPressed) ? 0.08 : 0)))
                .onHover { hover.on = $0 }
        }
    }
}
