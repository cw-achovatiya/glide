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
        /// The last two characters before the cursor; nil when the app does not say.
        var before: String?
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

    /// Nil also when the app does not answer within a second.
    @MainActor static func currentFocus() async -> Focus? {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // Glide's own fields can be read on the main thread only, and answer at once.
        if MacDesktop.keysGoToGlide(front: front, glideIsKey: NSApplication.shared.keyWindow != nil) { return focus(in: getpid()) }
        return try? await within(1, "Reading the focused field took too long.") {
            await Task.detached(priority: .userInitiated) { focus(in: AXAccess.focusedAppPID() ?? front) }.value
        }
    }

    private static func focus(in pid: pid_t?) -> Focus? {
        guard let element = AXAccess.focusedElement(of: pid, timeout: 0.3) else { return nil }
        func string(_ name: String) -> String? {
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(element, name as CFString, &v)
            return v as? String
        }
        var settable = DarwinBoolean(false)
        AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable)
        var focus = Focus(role: string(kAXRoleAttribute),
                          secure: string(kAXSubroleAttribute) == kAXSecureTextFieldSubrole as String,
                          editable: settable.boolValue)
        // An app that did not even give the role would only cost two more timeouts.
        if !focus.secure, let role = focus.role, textRoles.contains(role) || focus.editable { focus.before = textBeforeCursor(element) }
        return focus
    }

    private static func textBeforeCursor(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var cursor = CFRange()
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self),.cfRange, &cursor), cursor.location >= 0 else { return nil }
        guard cursor.location > 0 else { return "" }
        let length = min(2, cursor.location)
        var range = CFRange(location: cursor.location - length, length: length)
        guard let wanted = AXValueCreate(.cfRange, &range) else { return nil }
        var text: CFTypeRef?
        AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, wanted, &text)
        return text as? String
    }

    /// Returns what was done. `target` is only replaced in tests.
    @MainActor @discardableResult
    static func insert(_ text: String, plan: Plan, pasteboard: NSPasteboard = .general,
                       pressPaste: () -> Bool = pressCommandV) async -> Plan {
        let saved = plan == .paste ? await Clipboard.snapshot(pasteboard) : nil
        Clipboard.write(text, to: pasteboard, temporary: saved != nil)
        guard plan != .copy else { return .copy }
        guard pressPaste() else {
            if saved != nil { Clipboard.write(text, to: pasteboard, temporary: false) }
            return .copy
        }
        guard let saved else { return .pasteAndKeep }
        Clipboard.giveBack(saved, to: pasteboard)
        return .paste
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

/// What happens to dictated words before they are typed, all on this Mac.
enum DictatedText {
    /// Scripts written without spaces between words.
    private static let unspaced = #"[\p{Han}\p{Hiragana}\p{Katakana}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}]"#

    private static func has(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// A spoken "new line" or "new paragraph" as a real break. Only where it stands on its own, between the marks the
    /// recogniser puts around a phrase or at the end: "a new line of products" stays.
    static func withBreaks(_ text: String) -> String {
        let phrase = #"new ?(line|paragraph)"#
        // "I bought a new line": the word before makes it part of the sentence.
        let ownPhraseAtEnd = #"(?<!\b(?:a|an|the|this|that|my|your|his|her|our|their|its|of|in|on|for|with|and|or|to|by|per|each|every|another|one|whole|entire|brand)) +"#
        let patterns = [
            #"(^|[.!?,;:\n])[ \t]*"# + phrase + #"(?:[.,;:!?]+[ \t]*|[ \t]*$)"#,
            "()" + ownPhraseAtEnd + phrase + #"[.,;:!?]*[ \t]*$"#,
        ]
        var out = text
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            var from = 0
            // Each part is judged with the words before it in view, and only the real start counts as one.
            while let match = regex.firstMatch(in: out, options: [.withTransparentBounds, .withoutAnchoringBounds], range: NSRange(location: from, length: (out as NSString).length - from)) {
                let whole = out as NSString
                let mark = whole.substring(with: match.range(at: 1))
                let isLine = whole.substring(with: match.range(at: 2)).lowercased() == "line"
                let put = (".!?\n".contains(mark) ? mark : "") + (isLine ? "\n" : "\n\n")
                let rest = whole.substring(from: match.range.location + match.range.length)
                out = whole.substring(to: match.range.location) + put + rest.prefix(1).uppercased() + rest.dropFirst()
                // The break itself may stand before the next one.
                from = match.range.location + (put as NSString).length - 1
            }
        }
        return out
    }

    /// The user's own "heard one, heard two => Written" lines from Words to know.
    struct Rule: Equatable {
        var heard: String
        var written: String
    }

    static func rules(in text: String) -> [Rule] {
        text.split(whereSeparator: \.isNewline).flatMap { line -> [Rule] in
            guard let arrow = line.range(of: "=>") else { return [] }
            let written = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !written.isEmpty else { return [] }
            return line[..<arrow.lowerBound].split(separator: ",")
                .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() }
                .filter { !$0.isEmpty }.map { Rule(heard: $0, written: written) }
        }
    }

    /// In one pass, so what was put in is not replaced again. The longest phrase wins.
    static func replacing(_ rules: [Rule], in text: String) -> String {
        guard !rules.isEmpty else { return text }
        let parts = rules.sorted { $0.heard.count > $1.heard.count }.map { rule in
            let phrase = NSRegularExpression.escapedPattern(for: rule.heard).replacingOccurrences(of: " ", with: #"\s+"#)
            return has(unspaced, in: rule.heard) ? phrase : #"(?<![\p{L}\p{M}\p{N}])"# + phrase + #"(?![\p{L}\p{M}\p{N}])"#
        }
        guard let regex = try? NSRegularExpression(pattern: parts.joined(separator: "|"), options: .caseInsensitive) else { return text }
        let written = Dictionary(rules.map { ($0.heard, $0.written) }, uniquingKeysWith: { first, _ in first })
        let whole = text as NSString
        var out = "", from = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            let found = whole.substring(with: match.range)
            let key = found.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            out += whole.substring(with: NSRange(location: from, length: match.range.location - from)) + (written[key] ?? found)
            from = match.range.location + match.range.length
        }
        return out + whole.substring(from: from)
    }

    /// Words that never need a capital inside a sentence. Any other word may be a name, so it is left as heard.
    private static let small: Set<String> = [
        "a", "an", "the", "and", "or", "but", "so", "because", "if", "when", "then", "than", "that", "this", "these", "those", "which", "who",
        "what", "where", "how", "to", "in", "on", "at", "for", "with", "of", "from", "by", "as", "about", "into", "is", "are", "was", "were",
        "be", "it", "we", "you", "he", "she", "they", "my", "your", "his", "her", "our", "their", "not", "also", "just", "please", "there",
        "it's", "that's", "we're", "you're", "they're",
    ]

    /// The text made to fit what stands before the cursor: a space after a word, and no capital inside a sentence.
    static func joined(_ text: String, before: String?) -> String {
        guard let last = before?.last, let first = text.first, !has("^" + unspaced, in: text), !has(unspaced, in: String(last)) else { return text }
        var out = text
        if let word = before?.last(where: { !$0.isWhitespace }), before?.contains(where: \.isNewline) == false,
           word.isLetter || word.isNumber || word == ",",
           small.contains(text.prefix { !$0.isWhitespace && !",.!?;:".contains($0) }.lowercased().replacingOccurrences(of: "’", with: "'")) {
            out = first.lowercased() + text.dropFirst()
        }
        let needsSpace = (last.isLetter || last.isNumber || ".,!?;:)".contains(last)) && !first.isPunctuation && !first.isWhitespace
        return needsSpace ? " " + out : out
    }
}

/// The clipboard, borrowed for one paste and then given back to the user.
enum Clipboard {
    /// Every type of one copied item, not just text: a copied image or file must survive too.
    typealias Item = [(type: NSPasteboard.PasteboardType, data: Data)]

    /// Clipboard managers leave out what carries this (nspasteboard.org).
    static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let generated = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")

    private static let lock = NSLock()
    /// What is still to be given back, and the change count that shows nobody has copied anything since.
    private static var pending: [NSPasteboard.Name: (changeCount: Int, items: [Item])] = [:]

    /// What the user has copied. While an earlier paste has not been given back yet, that is what they had before it.
    /// Nil when the app that owns the clipboard does not hand its data over in time.
    static func snapshot(_ board: NSPasteboard, within seconds: Double = 0.5) async -> [Item]? {
        let count = board.changeCount
        if let earlier = lock.withLock({ pending[board.name] }), earlier.changeCount == count { return earlier.items }
        nonisolated(unsafe) let board = board
        return await SavedSpeech.firstAnswer(within: seconds) { finish in
            // The owner makes promised data while this waits, so never on the main thread or a Swift concurrency one.
            DispatchQueue.global(qos: .userInitiated).async {
                let items: [Item] = (board.pasteboardItems ?? []).map { item in
                    item.types.compactMap { type in item.data(forType: type).map { (type: type, data: $0) } }
                }
                finish(items)
            }
            return {}
        }
    }

    static func write(_ text: String, to board: NSPasteboard, temporary: Bool) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if temporary {
            item.setData(Data(), forType: transient)
            item.setData(Data(), forType: generated)
        }
        board.clearContents()
        board.writeObjects([item])
    }

    /// Restores `saved` a little later, unless something else has been copied by then.
    /// The app reads the clipboard when it handles the keystroke, and a busy app can take a while.
    static func giveBack(_ saved: [Item], to board: NSPasteboard) {
        let ours = board.changeCount
        lock.withLock { pending[board.name] = (ours, saved) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if board.changeCount == ours {
                board.clearContents()
                let items = saved.map { types in
                    let item = NSPasteboardItem()
                    for (type, data) in types { item.setData(data, forType: type) }
                    item.setData(Data(), forType: transient)
                    return item
                }
                if !items.isEmpty { board.writeObjects(items) }
            }
            lock.withLock { if pending[board.name]?.changeCount == ours { pending[board.name] = nil } }
        }
    }

    /// Returns once the user's own clipboard is back, for a paste meant to use it.
    static func settled(_ board: NSPasteboard = .general) async {
        for _ in 0..<30 where lock.withLock({ pending[board.name]?.changeCount == board.changeCount }) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}
