import CoreGraphics
import Foundation

enum InstantCommand: Equatable {
    case scroll(dy: Double)
    case key(String)
    case open(String)
    case window(WindowGoal)
    /// A search results page, opened like any URL.
    case web(String)

    /// Safe to run on overheard speech before anything has decided the words were meant for Glide.
    var needsNoCheck: Bool {
        switch self {
        case .scroll: return true
        case .open, .window, .web: return false
        case .key(let combo): return ["pagedown", "pageup", "ctrl+tab", "ctrl+shift+tab", "cmd+t", "cmd+r"].contains(combo)
        }
    }
}

/// The names of the apps on this computer, so "open <name>" works for whatever happens to be installed.
enum InstalledApps {
    static var names: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", "\(home)/Applications"]
        return folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
                .filter { $0.hasSuffix(".app") }
                .map { String($0.dropLast(4)) }
        }
    }

    /// The app a spoken name means: its whole name, or one word of it that no other app shares.
    /// Nil when nothing or more than one thing fits; that is for the model to work out.
    static func match(_ spoken: [String], in names: [String]) -> String? {
        guard !spoken.isEmpty else { return nil }
        func words(_ name: String) -> [String] {
            name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let whole = Set(names.filter { words($0) == spoken })
        if whole.count == 1 { return whole.first }
        guard whole.isEmpty, spoken.count == 1, spoken[0].count >= 4 else { return nil }
        let partial = Set(names.filter { words($0).contains(spoken[0]) })
        return partial.count == 1 ? partial.first : nil
    }
}

/// Requests simple enough to do without asking the model. Only a whole utterance matches; anything longer is a task.
enum Instant {
    private static let commands: [String: InstantCommand] = [
        "scroll down": .scroll(dy: 400), "scroll up": .scroll(dy: -400),
        "scroll down a bit": .scroll(dy: 150), "scroll up a bit": .scroll(dy: -150),
        "scroll down a little": .scroll(dy: 150), "scroll up a little": .scroll(dy: -150),
        "scroll down a little bit": .scroll(dy: 150), "scroll up a little bit": .scroll(dy: -150),
        "scroll a little": .scroll(dy: 150), "scroll a little bit": .scroll(dy: 150), "scroll a bit": .scroll(dy: 150),
        "go back": .key("cmd+["), "go forward": .key("cmd+]"),
        "zoom in": .key("cmd+="), "zoom out": .key("cmd+-"),
        "page down": .key("pagedown"), "page up": .key("pageup"),
        "next tab": .key("ctrl+tab"), "go to the next tab": .key("ctrl+tab"),
        "previous tab": .key("ctrl+shift+tab"), "go to the previous tab": .key("ctrl+shift+tab"),
        "new tab": .key("cmd+t"), "open a new tab": .key("cmd+t"),
        "reload the page": .key("cmd+r"), "refresh the page": .key("cmd+r"),
        // "minimise this tab" is left to the model: a tab cannot be minimised, and guessing could close it.
        "minimise this": .window(.minimized), "minimize this": .window(.minimized),
        "minimise this window": .window(.minimized), "minimize this window": .window(.minimized),
        "minimise the window": .window(.minimized), "minimize the window": .window(.minimized),
        "minimise window": .window(.minimized), "minimize window": .window(.minimized),
        "minimise it": .window(.minimized), "minimize it": .window(.minimized),
    ]

    private static let searchSites: [String: String] = [
        "youtube": "https://www.youtube.com/results?search_query=", "google": "https://www.google.com/search?q=",
    ]

    /// "search youtube for X", "search google for X" or "google X", with nothing else in the request.
    /// "google X" that is an app's whole name ("google chrome") is not a search.
    private static func search(_ words: [String], apps: () -> [String]) -> InstantCommand? {
        var site: String, query: ArraySlice<String>
        if words.count >= 4, words[0] == "search", words[2] == "for", let base = searchSites[words[1]] {
            (site, query) = (base, words.dropFirst(3))
        } else if words.count >= 2, words[0] == "google", let base = searchSites["google"], InstalledApps.match(words, in: apps()) == nil {
            (site, query) = (base, words.dropFirst())
        } else {
            return nil
        }
        let joiners: Set<String> = ["and", "then", "also", "aur", "phir"]
        guard query.count <= 8, !query.contains(where: joiners.contains),
              let encoded = query.joined(separator: " ").addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { return nil }
        return .web(site + encoded)
    }

    static func match(_ text: String, apps: @autoclosure () -> [String] = InstalledApps.names) -> InstantCommand? {
        var words = text.lowercased()
            .replacingOccurrences(of: #"^\((spoken|heard hands-free)\)"#, with: "", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }
            .map(String.init)
        if words.first == "hey" { words.removeFirst() }
        if words.first == "glide" { words.removeFirst() }
        if words.first == "please" { words.removeFirst() }
        if words.starts(with: ["can", "you"]) || words.starts(with: ["could", "you"]) { words.removeFirst(2) }
        if words.first == "please" { words.removeFirst() }
        if words.last == "please" { words.removeLast() }
        if let command = commands[words.joined(separator: " ")] ?? search(words, apps: apps) { return command }
        guard words.first == "open", words.count >= 2, words.count <= 5 else { return nil }
        var name = Array(words.dropFirst())
        if name.first == "the" { name.removeFirst() }
        if name.count > 1, name.last == "app" { name.removeLast() }
        return InstalledApps.match(name, in: apps()).map(InstantCommand.open)
    }

    /// Keys, scrolling and windows. `.open` and `.web` run through `NativeExecutor` instead.
    static func run(_ command: InstantCommand, on desktop: MacDesktop) async throws {
        if case .open = command { throw GlideError("open runs through NativeExecutor") }
        if case .web = command { throw GlideError("web runs through NativeExecutor") }
        // A slow scroll in progress must not fight whatever this is.
        AutoScroller.shared.stop()
        try await prepare(on: desktop)
        switch command {
        case .open, .web:
            break
        case .window(let goal):
            try await desktop.perform(.window(goal, app: nil))
        case .key(let combo):
            try await desktop.perform(.key(combo, times: 1))
        case .scroll(let dy):
            try await scroll(dy: dy, on: desktop)
        }
    }

    /// Puts the desktop on the pointer's display and makes the app in front the target for keys.
    static func prepare(on desktop: MacDesktop) async throws {
        try await desktop.followPointer()
        _ = try await desktop.frame()
    }

    /// One scroll step at the pointer, through the desktop's own checks. A slow scroll calls this once per tick.
    static func scroll(dy: Double, on desktop: MacDesktop) async throws {
        guard let unit = desktop.screenRect(x: 0, y: 0, width: 1, height: 1),
              let mouse = CGEvent(source: nil)?.location
        else { throw GlideError("no screen frame yet") }
        guard let screen = Displays.start(await Displays.current(), pointer: mouse), screen.info.bounds.contains(mouse) else {
            throw GlideError("your pointer is on a display that is switched off for Glide")
        }
        // The desktop keeps a point inside the display it captures, so a pointer that moved away would scroll the wrong place.
        guard desktop.frameBounds()?.contains(mouse) == true else { throw GlideError("your pointer moved to another display") }
        try await desktop.perform(.scroll(x: (mouse.x - unit.minX) / unit.width, y: (mouse.y - unit.minY) / unit.height, dx: 0, dy: dy))
    }
}
