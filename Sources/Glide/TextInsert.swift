import AppKit
import ApplicationServices

/// Puts dictated text where the user is typing, and on the clipboard when that isn't possible.
enum TextInsert {
    enum Plan: Equatable {
        /// A text field is focused: paste, then give the user their clipboard back.
        case paste
        /// Can't tell whether anything takes text (many apps don't say): paste, and leave the text on the clipboard too.
        case pasteAndKeep
        /// Nowhere to put it: clipboard only.
        case copy
    }

    struct Focus {
        var role: String?
        var secure = false
        var editable = false
    }

    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    private static let notTextRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXImage", "AXStaticText", "AXMenuItem", "AXMenuButton",
        "AXPopUpButton", "AXSlider", "AXLink", "AXList", "AXTable", "AXOutline", "AXToolbar",
    ]

    static func plan(for focus: Focus?, glideIsWorking: Bool) -> Plan {
        // While a task runs, Glide owns the keyboard; a paste could land in the middle of it.
        if glideIsWorking { return .copy }
        guard let focus else { return .pasteAndKeep }
        if focus.secure { return .copy }
        if let role = focus.role {
            if textRoles.contains(role) || focus.editable { return .paste }
            if notTextRoles.contains(role) { return .copy }
        }
        return .pasteAndKeep
    }

    static func currentFocus() -> Focus? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        let element = value as! AXUIElement
        func string(_ name: String) -> String? {
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(element, name as CFString, &v)
            return v as? String
        }
        var settable = DarwinBoolean(false)
        AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable)
        return Focus(role: string(kAXRoleAttribute),
                     secure: string(kAXSubroleAttribute) == kAXSecureTextFieldSubrole as String,
                     editable: settable.boolValue)
    }

    /// Returns what was done. `target` is only replaced in tests.
    @MainActor @discardableResult
    static func insert(_ text: String, plan: Plan, pasteboard: NSPasteboard = .general,
                       pressPaste: () -> Bool = pressCommandV) -> Plan {
        let saved = plan == .paste ? snapshot(pasteboard) : []
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        guard plan != .copy else { return .copy }
        guard pressPaste() else { return .copy }
        guard plan == .paste else { return plan }
        let ours = pasteboard.changeCount
        // The app reads the clipboard when it handles the keystroke, and a busy app can take a while.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard pasteboard.changeCount == ours else { return }
            pasteboard.clearContents()
            if !saved.isEmpty { pasteboard.writeObjects(saved) }
        }
        return .paste
    }

    private static func snapshot(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    static func pressCommandV() -> Bool {
        // V is not the same physical key on every layout (Dvorak, AZERTY variants).
        let v = (try? Keys.parse("cmd+v"))?.0 ?? 9
        guard AXIsProcessTrusted(), let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}
