import Carbon.HIToolbox
import Foundation

/// Things the user can do from anywhere with a key combination they choose.
enum GlideAction: String, CaseIterable, Identifiable {
    case toggleGlide, stopTask, pauseTask, openChat, typeRequest, newChat, toggleHandsFree, toggleAssistant, toggleVoiceTyping, pauseHour
    case stopSpeaking, skipSpeech, markArea, toggleDoNotInterrupt

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggleGlide: return "Turn Glide off or on"
        case .stopTask: return "Stop what Glide is doing"
        case .pauseTask: return "Pause or resume what Glide is doing"
        case .openChat: return "Open the chat"
        case .typeRequest: return "Type a request"
        case .newChat: return "New chat"
        case .toggleHandsFree: return "Hands-free on or off"
        case .toggleAssistant: return "Assistant on or off"
        case .toggleVoiceTyping: return "Voice typing on or off"
        case .pauseHour: return "Pause Glide for an hour"
        case .stopSpeaking: return "Stop Glide talking"
        case .skipSpeech: return "Skip to the next sentence"
        case .markArea: return "Mark an area on screen"
        case .toggleDoNotInterrupt: return "Don't interrupt on or off"
        }
    }

    /// Each action's place in the hot key ids. New actions go last; a removed one leaves a gap (nil), so
    /// no other action changes its id. Slot 6 was Complex mode.
    private static let slots: [GlideAction?] = [
        .toggleGlide, .stopTask, .pauseTask, .openChat, .typeRequest, .newChat, nil, .toggleHandsFree, .toggleAssistant,
        .toggleVoiceTyping, .pauseHour, .stopSpeaking, .skipSpeech, .markArea, .toggleDoNotInterrupt,
    ]

    /// What Carbon calls this key. The Ask Glide key is 1; actions start at 10.
    var hotKeyID: UInt32 { 10 + UInt32(Self.slots.firstIndex(of: self) ?? 0) }

    static func from(hotKeyID id: UInt32) -> GlideAction? {
        let i = Int(id) - 10
        return slots.indices.contains(i) ? slots[i] : nil
    }

    var standard: Shortcut? {
        switch self {
        case .toggleGlide: return Shortcut(code: UInt32(kVK_ANSI_G), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥" + Self.keyName(kVK_ANSI_G, "G"))
        case .stopTask: return Shortcut(code: UInt32(kVK_ANSI_Period), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥" + Self.keyName(kVK_ANSI_Period, "."))
        // The menu bar icon can sit behind the notch, so Chat needs a way in that doesn't use it.
        case .openChat: return Shortcut(code: UInt32(kVK_ANSI_C), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥" + Self.keyName(kVK_ANSI_C, "C"))
        case .markArea: return Shortcut(code: UInt32(kVK_ANSI_M), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥" + Self.keyName(kVK_ANSI_M, "M"))
        case .toggleDoNotInterrupt: return Shortcut(code: UInt32(kVK_ANSI_D), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥" + Self.keyName(kVK_ANSI_D, "D"))
        default: return nil
        }
    }

    /// Hot keys are physical, so the label names what that key types on this layout (⌃⌥. is ⌃⌥: on AZERTY).
    private static func keyName(_ code: Int, _ us: String, layout: KeyboardLayout.Layout? = KeyboardLayout.current) -> String {
        layout?.character(for: UInt16(code)).map { String($0).uppercased() } ?? us
    }
}

enum Shortcuts {
    private static func key(_ action: GlideAction) -> String { "shortcut.\(action.rawValue)" }

    /// The user's choice, else the standard one. Clearing a key is a choice too.
    static func shortcut(for action: GlideAction, _ d: UserDefaults = .standard) -> Shortcut? {
        guard let saved = d.dictionary(forKey: key(action)) else {
            // A standard key added in an update must not take a combination the user already gave another action.
            guard let standard = action.standard else { return nil }
            let taken = GlideAction.allCases.contains { other in
                guard other != action, let mine = d.dictionary(forKey: key(other)) else { return false }
                return mine["code"] as? Int == Int(standard.code) && mine["modifiers"] as? Int == Int(standard.modifiers)
            }
            return taken ? nil : standard
        }
        guard let code = saved["code"] as? Int, let modifiers = saved["modifiers"] as? Int, let label = saved["label"] as? String else { return nil }
        return Shortcut(code: UInt32(code), modifiers: UInt32(modifiers), label: label)
    }

    static func set(_ shortcut: Shortcut?, for action: GlideAction, _ d: UserDefaults = .standard) {
        guard let shortcut else { return d.set(["cleared": true], forKey: key(action)) }
        d.set(["code": Int(shortcut.code), "modifiers": Int(shortcut.modifiers), "label": shortcut.label], forKey: key(action))
    }

    static func label(_ action: GlideAction) -> String? { shortcut(for: action)?.label }

    /// Another action, or the Ask Glide key, that already uses this combination.
    static func owner(of shortcut: Shortcut, besides action: GlideAction?, askKey: Shortcut) -> String? {
        if action != nil, askKey.code == shortcut.code, askKey.modifiers == shortcut.modifiers { return "Ask Glide" }
        return GlideAction.allCases.first { other in
            other != action && Self.shortcut(for: other).map { $0.code == shortcut.code && $0.modifiers == shortcut.modifiers } == true
        }?.title
    }

    /// For messages: how to turn Glide back on.
    static var turnOnHint: String {
        label(.toggleGlide).map { "\($0) turns it back on" } ?? "Turn it on from the menu bar"
    }
}
