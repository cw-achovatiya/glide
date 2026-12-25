import Foundation

/// Turns a short, whole request into a `NativeAction`. Anything longer, compound, unclear or destructive
/// returns nil, and the model handles it.
enum NativeParser {
    static func parse(
        _ text: String, apps: @autoclosure () -> [String] = InstalledApps.names,
        scroll memory: @autoclosure () -> ScrollMemory = ScrollMemoryStore.shared.value,
        autoScrolling: @autoclosure () -> Bool = AutoScroller.shared.running,
        front: @autoclosure () -> String? = TabbedApps.front()
    ) -> NativeAction? {
        let raw = normalized(text)
        let words = raw.map { $0.lowercased() }
        guard !words.isEmpty, words.count <= 8 else { return nil }
        if words.contains(where: joiners.contains) || words.contains(where: pronouns.contains) || destructive(words) { return nil }
        let system = volume(words) ?? mute(words) ?? darkMode(words) ?? lock(words) ?? sleepDisplay(words)
            ?? screenshot(words) ?? findFiles(words) ?? settings(words)
        if let system { return system }
        let input = autoScroll(words, running: autoScrolling()) ?? mediaKeys[words.joined(separator: " ")].map(NativeAction.media) ?? windowByPlace(words) ?? scroll(words, memory: memory()) ?? keys(words, front: front()) ?? notifications(words) ?? clickLabel(words)
        return input ?? open(words, raw: raw, apps: apps)
    }

    /// The words without the spoken prefix, a greeting or politeness, in their original case (URLs and paths need it).
    static func normalized(_ text: String) -> [String] {
        let edges = CharacterSet(charactersIn: ",.!?;:\"“”'‘’()")
        let cleaned = text
            .replacingOccurrences(of: #"^\s*\((spoken|heard hands-free)\)"#, with: "", options: [.regularExpression, .caseInsensitive])
            // Speech gives "youtube dot com".
            .replacingOccurrences(of: #"\s+dot\s+"#, with: ".", options: [.regularExpression, .caseInsensitive])
        var words = cleaned.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: edges) }
            .filter { !$0.isEmpty }
        func first(_ options: [String]) -> Bool { words.first.map { options.contains($0.lowercased()) } ?? false }
        for lead in ["hey", "ok", "okay", "glide", "please", "zara"] where first([lead]) { words.removeFirst() }
        if words.count >= 2, first(["can", "could", "will", "would"]), words[1].lowercased() == "you" { words.removeFirst(2) }
        if first(["please"]) { words.removeFirst() }
        if words.last?.lowercased() == "please" { words.removeLast() }
        return words
    }

    // MARK: Guards

    private static let joiners: Set<String> = ["and", "then", "also", "after", "before", "when", "if", "or", "but", "aur", "phir", "fir", "baad", "with"]
    private static let pronouns: Set<String> = ["it", "this", "that", "these", "those", "them", "i", "yeh", "ye", "woh", "wo", "isko", "usko"]
    private static let destructiveWords: Set<String> = [
        "delete", "remove", "erase", "empty", "wipe", "shutdown", "restart", "reboot", "logout", "quit", "uninstall",
        "format", "kill", "close", "clear", "hatao", "mitao",
    ]

    static func destructive(_ words: [String]) -> Bool {
        if words.contains(where: destructiveWords.contains) { return true }
        let pairs: [(String, String)] = [("shut", "down"), ("log", "out"), ("sign", "out"), ("power", "off")]
        return zip(words, words.dropFirst()).contains { pair in pairs.contains { $0 == pair } }
    }

    /// Every word is one of these, so nothing in the request is left unhandled.
    private static func only(_ words: [String], _ allowed: Set<String>) -> Bool { words.allSatisfy(allowed.contains) }

    // MARK: Sound and display

    private static func number(_ word: String) -> Int? {
        Int(word.trimmingCharacters(in: CharacterSet(charactersIn: "%")))
    }

    private static func volume(_ words: [String]) -> NativeAction? {
        guard words.contains("volume") else { return nil }
        let numbers = words.compactMap(number)
        let rest = words.filter { number($0) == nil }
        let allowed: Set<String> = [
            "turn", "the", "volume", "up", "down", "set", "to", "percent", "a", "bit", "little", "by", "increase", "decrease",
            "raise", "lower", "reduce", "change", "make", "max", "maximum", "full", "badhao", "badha", "kam", "ghatao",
            "thoda", "karo", "kar", "do", "zyada",
        ]
        guard only(rest, allowed), numbers.count <= 1 else { return nil }
        let up = !Set(rest).isDisjoint(with: ["up", "increase", "raise", "badhao", "badha", "zyada"])
        let down = !Set(rest).isDisjoint(with: ["down", "decrease", "lower", "reduce", "kam", "ghatao"])
        guard !(up && down) else { return nil }
        if let n = numbers.first {
            // "Up to 50" is where to stop; "up by 50" is how far to go.
            if zip(words, words.dropFirst()).contains(where: { $0 == "to" && number($1) != nil }) { return .setVolume(percent: n) }
            return up ? .changeVolume(delta: n) : down ? .changeVolume(delta: -n) : .setVolume(percent: n)
        }
        if !Set(rest).isDisjoint(with: ["max", "maximum", "full"]) { return .setVolume(percent: 100) }
        return up ? .changeVolume(delta: 10) : down ? .changeVolume(delta: -10) : nil
    }

    private static func mute(_ words: [String]) -> NativeAction? {
        let allowed: Set<String> = ["mute", "unmute", "the", "sound", "volume", "audio", "mac", "speaker", "speakers", "karo", "kar", "do"]
        guard only(words, allowed) else { return nil }
        let on = words.contains("mute"), off = words.contains("unmute")
        guard on != off else { return nil }
        return .mute(on)
    }

    /// Whole phrases only: "play" with a name after it is a search, which needs the model. "resume" alone may mean the last task.
    private static let mediaKeys: [String: MediaKey] = [
        "pause": .playPause, "pause the music": .playPause, "pause music": .playPause, "pause the song": .playPause,
        "resume the music": .playPause, "resume music": .playPause, "resume the song": .playPause,
        "gaana roko": .playPause, "gana roko": .playPause, "music band karo": .playPause,
        "next song": .next, "next track": .next, "play the next song": .next, "skip this song": .next, "skip the song": .next,
        "agla gaana": .next, "agla gana": .next,
        "previous song": .previous, "previous track": .previous, "play the previous song": .previous,
        "pichla gaana": .previous, "pichla gana": .previous,
    ]

    private static func darkMode(_ words: [String]) -> NativeAction? {
        let allowed: Set<String> = [
            "turn", "on", "off", "dark", "light", "mode", "enable", "disable", "switch", "to", "toggle", "the", "use", "set",
            "activate", "deactivate", "chalu", "band", "karo", "kar", "do",
        ]
        guard words.contains("mode"), only(words, allowed) else { return nil }
        let dark = words.contains("dark"), light = words.contains("light")
        guard dark != light else { return nil }
        let off = !Set(words).isDisjoint(with: ["off", "disable", "deactivate", "band"])
        let on = !Set(words).isDisjoint(with: ["on", "enable", "activate", "switch", "use", "set", "chalu"])
        if off { return .darkMode(!dark) }
        if on || light { return .darkMode(dark) }
        return .darkMode(nil)
    }

    private static func lock(_ words: [String]) -> NativeAction? {
        let allowed: Set<String> = ["lock", "the", "screen", "my", "mac", "computer", "laptop", "karo", "kar", "do"]
        guard words.contains("lock"), only(words, allowed), !Set(words).isDisjoint(with: ["screen", "mac", "computer", "laptop"]) else { return nil }
        return .lockScreen
    }

    private static func sleepDisplay(_ words: [String]) -> NativeAction? {
        let allowed: Set<String> = [
            "turn", "switch", "off", "the", "display", "displays", "screen", "monitor", "sleep", "put", "to", "my", "band", "karo", "kar", "do",
        ]
        guard only(words, allowed), !Set(words).isDisjoint(with: ["display", "displays", "screen", "monitor"]),
              !Set(words).isDisjoint(with: ["sleep", "off", "band"]) else { return nil }
        return .sleepDisplay
    }

    private static func screenshot(_ words: [String]) -> NativeAction? {
        let spoken = words.contains("screenshot") || zip(words, words.dropFirst()).contains { $0 == ("screen", "shot") }
        let allowed: Set<String> = [
            "take", "a", "an", "screenshot", "screen", "shot", "of", "the", "part", "area", "region", "selection", "selected",
            "portion", "select", "whole", "full", "entire", "capture", "grab", "my", "lo", "le", "lelo", "karo", "kar", "do",
        ]
        guard spoken, only(words, allowed) else { return nil }
        return .screenshot(selection: !Set(words).isDisjoint(with: ["part", "area", "region", "selection", "selected", "portion", "select"]))
    }

    // MARK: Files and settings

    private static func findFiles(_ words: [String]) -> NativeAction? {
        let verbs: Set<String> = ["find", "search", "locate", "where", "where's", "wheres", "look", "dhundo", "dhoondo", "dhundho", "kahan", "kaha"]
        guard words.contains(where: verbs.contains), !Set(words).isDisjoint(with: ["file", "files", "spotlight"]) else { return nil }
        let fillers: Set<String> = [
            "is", "are", "for", "the", "a", "my", "file", "files", "named", "called", "spotlight", "in", "on", "using", "up", "me",
            "hai", "mera", "meri", "wala", "wali", "ki", "ka",
        ]
        // These say when, where or how big, which a search by name cannot answer.
        let qualifiers: Set<String> = [
            "recent", "latest", "last", "new", "old", "large", "big", "biggest", "duplicate", "downloaded", "desktop", "downloads",
            "documents", "today", "yesterday",
        ]
        let query = words.filter { !verbs.contains($0) && !fillers.contains($0) }
        guard (1...3).contains(query.count), !query.contains(where: qualifiers.contains) else { return nil }
        return .findFiles(query: query.joined(separator: " "))
    }

    private static func settings(_ words: [String]) -> NativeAction? {
        guard !Set(words).isDisjoint(with: ["settings", "setting", "preferences", "preference"]) else { return nil }
        let fillers: Set<String> = [
            "open", "show", "go", "to", "the", "settings", "setting", "preferences", "preference", "system", "page", "pane",
            "me", "my", "mac", "mac's", "launch", "kholo", "khol", "do", "karo",
        ]
        let rest = words.filter { !fillers.contains($0) }
        if rest.isEmpty { return .open(target: "System Settings") }
        return SettingsPanes.pane(for: rest.joined(separator: " ")).map(NativeAction.settingsPane)
    }

    // MARK: Open

    private static let leadingVerbs: [[String]] = [["take", "me", "to"], ["go", "to"], ["show", "me"], ["open"], ["launch"], ["start"], ["kholo"], ["show"]]
    private static let trailingVerbs: [[String]] = [
        ["open", "kar", "do"], ["open", "karo"], ["open", "kar"], ["khol", "do"], ["chalu", "karo"], ["launch", "karo"],
        ["start", "karo"], ["kholo"],
    ]
    /// Folder names and their paths (the folders keep English names on disk in every language).
    /// Names an app could share, like music or home, need the word "folder".
    private static let folders: [String: String] = [
        "downloads": "~/Downloads", "download": "~/Downloads", "documents": "~/Documents", "document": "~/Documents",
        "docs": "~/Documents", "desktop": "~/Desktop", "home": "~", "applications": "/Applications", "apps": "/Applications",
        "pictures": "~/Pictures", "movies": "~/Movies", "videos": "~/Movies", "music": "~/Music",
    ]
    private static let clearFolders: Set<String> = ["downloads", "download", "documents", "document", "docs", "desktop"]

    private static func open(_ words: [String], raw: [String], apps: () -> [String]) -> NativeAction? {
        var target: [String]
        var verb: [String] = []
        if let lead = leadingVerbs.first(where: { words.starts(with: $0) }) {
            verb = lead
            target = Array(words.dropFirst(lead.count))
        } else if let tail = trailingVerbs.first(where: { words.reversed().starts(with: $0.reversed()) }) {
            target = Array(words.dropLast(tail.count))
        } else {
            return nil
        }
        while let first = target.first, ["the", "my", "up"].contains(first) { target.removeFirst() }
        guard !target.isEmpty else { return nil }
        if [["trash"], ["bin"], ["recycle", "bin"]].contains(target) { return .openTrashFolder }
        let saidFolder = target.count > 1 && target.last == "folder"
        if saidFolder { target.removeLast() }
        let name = target.joined(separator: " ")
        // "Show desktop" is the macOS name for moving the windows aside.
        if verb.first == "show", name == "desktop", !saidFolder { return nil }
        if let folder = folders[name], saidFolder || clearFolders.contains(name) { return .open(target: folder) }
        // "show" is only for folders: "show orbit" could mean many things.
        if verb.first == "show" || saidFolder { return nil }
        if target.count == 1, isURL(target[0]) || isDomain(target[0]) || isPath(target[0]) {
            return .open(target: raw.first { $0.lowercased() == target[0] } ?? target[0])
        }
        if target.count > 1, ["app", "application"].contains(target.last!) { target.removeLast() }
        let spoken = target.joined(separator: " ").split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return InstalledApps.match(spoken, in: apps()).map { NativeAction.open(target: $0) }
    }

    // MARK: Targets

    private static let tlds: Set<String> = [
        "com", "org", "net", "io", "ai", "dev", "app", "co", "in", "edu", "gov", "me", "tv", "us", "uk", "ca", "au", "de",
        "fr", "es", "it", "nl", "jp", "xyz", "info", "so", "gg", "ly", "news", "site", "online", "tech",
    ]

    /// Strict: labels, a dot and a known top-level domain, so "notes.txt" is not a website.
    static func isDomain(_ text: String) -> Bool {
        let pattern = #"^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+([a-z]{2,})(?:[/?#]\S*)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return false }
        return tlds.contains(String(text[range]))
    }

    static func isURL(_ text: String) -> Bool {
        text.range(of: #"^https?://\S+$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isPath(_ text: String) -> Bool { text.hasPrefix("/") || text.hasPrefix("~/") }
}
