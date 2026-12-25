import Foundation

/// The last scroll Glide did, so "again" and "a little more" can repeat it for a short while.
struct ScrollMemory: Sendable {
    static let window: TimeInterval = 15

    private(set) var last: (dy: Double, at: Date)?
    var now: @Sendable () -> Date = { Date() }

    mutating func note(_ dy: Double) { last = (dy, now()) }
    mutating func clear() { last = nil }

    /// The last scroll, only while it is recent. A clock that moved backwards counts as too old.
    var recent: Double? {
        guard let last else { return nil }
        let age = now().timeIntervalSince(last.at)
        return age >= 0 && age <= Self.window ? last.dy : nil
    }
}

/// The scroll memory the app shares. The parser reads it and the executor writes it, from different tasks.
final class ScrollMemoryStore: @unchecked Sendable {
    static let shared = ScrollMemoryStore()

    private let lock = NSLock()
    private var memory = ScrollMemory()

    var value: ScrollMemory { lock.withLock { memory } }
    func note(_ dy: Double) { lock.withLock { memory.note(dy) } }
    func clear() { lock.withLock { memory.clear() } }
}

/// The closed vocabulary of "press <keys>" and the fixed key phrases. Nothing outside it becomes a key press.
enum NativeKeys {
    static let fixed: [String: String] = [
        "next tab": "ctrl+tab", "previous tab": "ctrl+shift+tab", "new tab": "cmd+t",
        "zoom in": "cmd+=", "zoom out": "cmd+-",
        "copy": "cmd+c", "paste": "cmd+v", "undo": "cmd+z", "redo": "cmd+shift+z", "select all": "cmd+a",
    ]

    private static let modifiers: [String: String] = [
        "command": "cmd", "cmd": "cmd", "control": "ctrl", "ctrl": "ctrl", "option": "alt", "alt": "alt", "shift": "shift",
    ]
    private static let named: [String: String] = [
        "enter": "return", "return": "return", "escape": "escape", "esc": "escape", "tab": "tab", "space": "space",
        "up": "up", "down": "down", "left": "left", "right": "right", "home": "home", "end": "end",
        "pageup": "pageup", "pagedown": "pagedown",
    ]
    private static let functionKeys = Set((1...12).map { "f\($0)" })

    /// A combo for the words after "press", or nil when any word is outside the vocabulary.
    static func combo(_ words: [String]) -> String? {
        var tokens: [String] = []
        for word in words {
            for part in word.split(separator: "+").map(String.init) where part != "plus" {
                if part == "up" || part == "down", tokens.last == "page" {
                    tokens[tokens.count - 1] = "page" + part
                } else {
                    tokens.append(part)
                }
            }
        }
        var mods: [String] = []
        var rest = tokens[...]
        while let first = rest.first, let mod = modifiers[first] {
            guard !mods.contains(mod) else { return nil }
            mods.append(mod)
            rest = rest.dropFirst()
        }
        guard rest.count == 1, let token = rest.first else { return nil }
        let key: String
        if let name = named[token] {
            key = name
        } else if functionKeys.contains(token) {
            key = token
        } else if token.count == 1, let c = token.first, c.isASCII, c.isLetter || c.isNumber {
            // A bare letter is typing, not a shortcut, and a misheard word could type it anywhere.
            guard !mods.isEmpty, !mods.contains("ctrl") else { return nil }
            key = token
        } else {
            return nil
        }
        // Quit, close, force quit and log out are never one spoken key away.
        if mods.contains("cmd"), key == "q" || key == "w" || key == "escape" { return nil }
        return (mods + [key]).joined(separator: "+")
    }

    /// Keys that can send, paste or press a focused button must pass the safety gate; without one they do not run.
    static func needsGate(_ combo: String) -> Bool {
        let parts = combo.split(separator: "+").map(String.init)
        guard let key = parts.last else { return true }
        return key == "return" || key == "space" || (key == "v" && parts.contains("cmd"))
    }
}

extension NativeParser {
    // MARK: Scroll

    private static let scrollSizes: [[String]: Double] = [
        []: 400, ["a", "little"]: 150, ["a", "bit"]: 150, ["a", "little", "bit"]: 150, ["a", "lot"]: 900,
    ]
    private static let scrollAgain: [[String]] = [["again"], ["more"], ["scroll", "again"], ["scroll", "more"]]
    private static let scrollMore: [[String]: Double] = [
        ["a", "little", "more"]: 150, ["a", "bit", "more"]: 150, ["a", "little", "bit", "more"]: 150, ["a", "lot", "more"]: 900,
    ]

    static func scroll(_ words: [String], memory: ScrollMemory) -> NativeAction? {
        if let last = memory.recent {
            if scrollAgain.contains(words) { return .scroll(dy: last) }
            if let size = scrollMore[words] { return .scroll(dy: last < 0 ? -size : size) }
        }
        guard words.first == "scroll", words.count > 1 else { return nil }
        var rest = Array(words.dropFirst())
        var sign = 1.0
        if let direction = rest.first, direction == "up" || direction == "down" {
            sign = direction == "up" ? -1 : 1
            rest.removeFirst()
        }
        if let pages = pages(rest) { return .scrollPages(sign * pages) }
        return scrollSizes[rest].map { .scroll(dy: sign * $0) }
    }

    /// "a page", "half a page", "one page" to "5 pages".
    private static func pages(_ words: [String]) -> Double? {
        if [["half", "a", "page"], ["half", "page"]].contains(words) { return 0.5 }
        guard words.count == 2, ["page", "pages"].contains(words[1]) else { return nil }
        let counts = ["a": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5]
        return (counts[words[0]] ?? Int(words[0])).flatMap { (1...5).contains($0) ? Double($0) : nil }
    }

    // MARK: Keys

    static func keys(_ words: [String], front: @autoclosure () -> String?) -> NativeAction? {
        if let combo = NativeKeys.fixed[words.joined(separator: " ")] { return Instant.allowed(combo, front: front()) ? .key(combo: combo) : nil }
        guard words.first == "press", words.count > 1 else { return nil }
        return NativeKeys.combo(Array(words.dropFirst())).map { .key(combo: $0) }
    }

    // MARK: Notification Center

    static func notifications(_ words: [String]) -> NativeAction? {
        let verbs: Set<String> = ["open", "show"]
        guard let verb = words.first, verbs.contains(verb) else { return nil }
        let rest = words.dropFirst().filter { $0 != "the" }
        let names: [[String]] = [["notifications"], ["notification", "center"], ["notification", "centre"]]
        return names.contains(Array(rest)) ? .notificationCenter : nil
    }

    // MARK: Click by label

    private static let notALabel: Set<String> = [
        "here", "there", "somewhere", "anywhere", "something", "anything", "everything", "all", "every", "double", "twice",
        "right", "left", "middle", "again", "more",
    ]

    /// "click <label>": 1 to 4 words. Whether exactly one element carries it is decided on the live screen, not here.
    static func clickLabel(_ words: [String]) -> NativeAction? {
        guard words.first == "click", words.count > 1 else { return nil }
        var label = Array(words.dropFirst())
        while let first = label.first, first == "on" || first == "the" { label.removeFirst() }
        while let last = label.last, label.count > 1, last == "button" || last == "link" { label.removeLast() }
        guard (1...4).contains(label.count), Set(label).isDisjoint(with: notALabel) else { return nil }
        return .clickLabel(label.joined(separator: " "))
    }

    /// `label` as whole words in a row inside `name`: "ok" is not in "Bookmarks".
    private static func hasWords(_ label: String, in name: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.lowercased().filter { $0 != "'" && $0 != "’" }.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let wanted = words(label), all = words(name)
        guard !wanted.isEmpty, all.count >= wanted.count else { return false }
        return (0...(all.count - wanted.count)).contains { Array(all[$0..<($0 + wanted.count)]) == wanted }
    }

    /// The one actionable, enabled element named `label`: an exact name first, then whole words of one. Two or more,
    /// none, or a list that was cut short mean the words were not enough, and the model decides.
    static func uniqueElement(named label: String, in table: ElementTable) -> UIElement? {
        guard !table.truncated else { return nil }
        let wanted = label.trimmingCharacters(in: .whitespaces)
        let named = table.elements.filter { $0.isActionable && $0.enabled && !$0.name.isEmpty }
        let exact = named.filter { $0.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(wanted) == .orderedSame }
        let matches = exact.isEmpty ? named.filter { hasWords(wanted, in: $0.name) } : exact
        return matches.count == 1 ? matches[0] : nil
    }
}
