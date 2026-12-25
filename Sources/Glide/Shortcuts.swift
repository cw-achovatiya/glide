import Carbon.HIToolbox
import Foundation

/// Things the user can do from anywhere with a key combination they choose.
enum GlideAction: String, CaseIterable, Identifiable {
    case toggleGlide, stopTask, pauseTask, openChat, typeRequest, newChat, toggleHandsFree, toggleAssistant, toggleVoiceTyping, pauseHour
    case stopSpeaking, skipSpeech, markArea, toggleDoNotInterrupt, attachWindow, pasteLast, editSelection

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
        case .attachWindow: return "Add the window in front to Chat"
        case .pasteLast: return "Type my last dictation again"
        case .editSelection: return "Change the selected text by voice"
        }
    }

    /// Each action's place in the hot key ids. New actions go last; a removed one leaves a gap (nil), so
    /// no other action changes its id. Slot 6 was Complex mode.
    private static let slots: [GlideAction?] = [
        .toggleGlide, .stopTask, .pauseTask, .openChat, .typeRequest, .newChat, nil, .toggleHandsFree, .toggleAssistant,
        .toggleVoiceTyping, .pauseHour, .stopSpeaking, .skipSpeech, .markArea, .toggleDoNotInterrupt,
        .attachWindow, .pasteLast, .editSelection,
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

    /// "⌃⌥G" as "Control + Option + G", for people who do not know the symbols.
    /// `withSymbols` keeps them too, as "Option (⌥) + Space", where they are met for the first time.
    static func spelled(_ label: String, withSymbols: Bool = false) -> String {
        let names: [Character: String] = ["⌃": "Control", "⌥": "Option", "⇧": "Shift", "⌘": "Command"]
        var out = ""
        for (index, symbol) in label.enumerated() {
            guard let name = names[symbol] else { out.append(symbol); continue }
            out += withSymbols ? "\(name) (\(symbol))" : name
            if index < label.count - 1 { out += " + " }
        }
        return out
    }

    /// "⌃⌥G" as its keys, "⌃", "⌥" and "G", each to be drawn as a cap of its own.
    static func caps(_ label: String) -> [String] {
        let modifiers = label.prefix { "⌃⌥⇧⌘".contains($0) }
        return modifiers.map(String.init) + [String(label.dropFirst(modifiers.count))].filter { !$0.isEmpty }
    }

    /// Another action, or the Ask Glide key, that already uses this combination.
    static func owner(of shortcut: Shortcut, besides action: GlideAction?, askKey: Shortcut) -> String? {
        if action != nil, askKey.code == shortcut.code, askKey.modifiers == shortcut.modifiers { return "Ask Glide" }
        return GlideAction.allCases.first { other in
            other != action && Self.shortcut(for: other).map { $0.code == shortcut.code && $0.modifiers == shortcut.modifiers } == true
        }?.title
    }

    /// Whether the standard key was changed or removed, so there is one to go back to.
    static func isCustom(_ action: GlideAction, _ d: UserDefaults = .standard) -> Bool {
        guard let standard = action.standard, let saved = d.dictionary(forKey: key(action)) else { return false }
        return saved["code"] as? Int != Int(standard.code) || saved["modifiers"] as? Int != Int(standard.modifiers)
    }

    /// Back to the standard key.
    static func reset(_ action: GlideAction, _ d: UserDefaults = .standard) { d.removeObject(forKey: key(action)) }

    /// Why macOS or the app in front must keep this combination; nil when Glide may take it. macOS lets an app register
    /// most of these: Copy would then stop working everywhere, and a key macOS uses itself would never reach Glide.
    static func refusal(_ s: Shortcut, system: @autoclosure () -> [(code: UInt32, modifiers: UInt32)] = systemKeys()) -> String? {
        let command = UInt32(cmdKey), option = UInt32(optionKey), control = UInt32(controlKey), shift = UInt32(shiftKey)
        // The character, not the key code, so it is right on every keyboard layout.
        let key = String(s.label.drop { "⌃⌥⇧⌘".contains($0) })
        let types = key.count == 1 && key.allSatisfy { $0.isLetter || $0.isNumber }
        let arrow = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(Int(s.code))
        let use: String?
        switch s.modifiers {
        case command: use = commandKeys[key].map { "is \($0) in every app" } ?? (types ? "is a shortcut in many apps" : nil)
        case command | shift where key == "Z": use = "is Redo in every app"
        case command | shift where key == "Q": use = "logs you out of your Mac"
        // Shift changes the character of a number key, so these go by code.
        case command | shift where [kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5].contains(Int(s.code)): use = "takes a screenshot"
        case control | command where key == "Q": use = "locks your Mac"
        case control where types || arrow: use = "is used while typing"
        case option where arrow: use = "moves the cursor"
        case option where types, option | shift where types: use = "types a character"
        default: use = nil
        }
        if let use { return "\(s.label) \(use). Pick another." }
        guard system().contains(where: { $0.code == s.code && $0.modifiers == s.modifiers }) else { return nil }
        return "\(s.label) is a macOS shortcut. Pick another."
    }

    private static let commandKeys = [
        "C": "Copy", "V": "Paste", "X": "Cut", "Z": "Undo", "A": "Select All", "S": "Save", "Q": "Quit", "W": "Close", "H": "Hide",
        "M": "Minimise", "N": "New", "T": "New Tab", "F": "Find", "P": "Print", "Tab": "Switch App", "Space": "Spotlight",
        ",": "Settings", "`": "Next Window",
    ]

    /// The shortcuts switched on in System Settings > Keyboard > Keyboard Shortcuts.
    static func systemKeys() -> [(code: UInt32, modifiers: UInt32)] {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        let fn = 1 << 17, ours = cmdKey | optionKey | controlKey | shiftKey
        return all.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int, (0..<0xFFFF).contains(code),
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int
            else { return nil }
            // F keys and arrows always carry the fn mark; with any other key it means fn is held too, which is another shortcut.
            let marked = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
                          kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12].contains(code)
            guard modifiers & fn == 0 || marked else { return nil }
            return (UInt32(code), UInt32(modifiers & ours))
        }
    }

    /// For messages: how to turn Glide back on.
    static var turnOnHint: String {
        label(.toggleGlide).map { "\($0) turns it back on" } ?? "Turn it on from the menu bar"
    }
}
