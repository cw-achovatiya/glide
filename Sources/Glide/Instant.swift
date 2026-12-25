import AppKit
import CoreGraphics
import Foundation
import os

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
        case .key(let combo): return ["pagedown", "pageup", "ctrl+tab", "ctrl+shift+tab"].contains(combo)
        }
    }
}

/// The apps a "tab" or "reload" command is about, by bundle id.
enum TabbedApps {
    static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium", "com.apple.Safari",
        "com.apple.SafariTechnologyPreview", "org.mozilla.firefox", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.operasoftware.OperaGX",
        "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly", "org.mozilla.librewolf", "app.zen-browser.zen", "com.kagi.kagimacOS",
        "ai.perplexity.comet", "com.openai.atlas", "com.duckduckgo.macos.browser", "org.torproject.torbrowser",
    ]

    /// Also its beta and developer channels and the web apps it installs, which all add to the same id.
    static func isBrowser(_ bundle: String) -> Bool {
        browsers.contains(bundle) || browsers.contains { bundle.hasPrefix($0 + ".") }
    }

    /// A browser with tabs and an address bar of its own, which a web app installed from one has not.
    static func hasTabs(_ bundle: String) -> Bool {
        isBrowser(bundle) && !bundle.contains(".app.") && !bundle.contains(".WebApp.")
    }

    static let finder = "com.apple.finder"
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
    ]

    static func front() -> String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
}

/// The names of the apps on this computer, so "open <name>" works for whatever happens to be installed.
enum InstalledApps {
    private static var folders: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", "\(home)/Applications"]
    }

    private static var paths: [String] {
        folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.map { "\(folder)/\($0)" }
        }
    }

    /// The names of the files, and on a Mac in another language also the names it shows ("Rechner" for Calculator.app).
    static var names: [String] {
        let paths = Self.paths
        // Finder lives among system helper apps, whose names would make others ambiguous.
        return paths.map(plainName) + ["Finder"] + (showsFileNames ? [] : shownNamesReadSoFar(paths))
    }

    /// The bundle id of an app given by name or path; nil when it is not in the usual folders.
    static func bundleID(of name: String) -> String? {
        let file = name.lowercased().hasSuffix(".app") ? name : name + ".app"
        let paths = name.hasPrefix("/") ? [file] : folders.map { "\($0)/\(file)" }
        if let found = paths.lazy.compactMap({ Bundle(path: $0)?.bundleIdentifier }).first { return found }
        return path(shownAs: name).flatMap { Bundle(path: $0)?.bundleIdentifier }
    }

    // MARK: Names in the Mac's language

    private static let showsFileNames = Locale.preferredLanguages.first?.hasPrefix("en") ?? true
    /// By path. It only grows with the apps on this Mac.
    private static let shownNames = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    static func plainName(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.lowercased().hasSuffix(".app") ? String(last.dropLast(4)) : last
    }

    /// What `open` takes for an app named the way the Mac shows it. Anything that is not such a name comes back as it is.
    static func fileName(of target: String) -> String {
        guard !showsFileNames, !target.contains("/"), !target.contains(":"), bundleID(at: target) == nil else { return target }
        return path(shownAs: target).map(plainName) ?? target
    }

    private static func bundleID(at name: String) -> String? {
        folders.lazy.compactMap { Bundle(path: "\($0)/\(name).app")?.bundleIdentifier }.first
    }

    /// Reads every name not read before, so not for the main thread on a Mac in another language.
    private static func path(shownAs name: String) -> String? {
        guard !showsFileNames, !name.contains("/") else { return nil }
        let paths = Self.paths
        let known = shownNames.withLock { $0 }
        readShownNames(paths.filter { known[$0] == nil })
        return path(shownAs: name, in: shownNames.withLock { $0 })
    }

    static func path(shownAs name: String, in shown: [String: String]) -> String? {
        let want = plainName(name).lowercased()
        return shown.filter { $0.value.lowercased() == want }.keys.min()
    }

    /// The names already read. Those of new apps are read in the background, for the next request.
    private static func shownNamesReadSoFar(_ paths: [String]) -> [String] {
        let known = shownNames.withLock { $0 }
        let missing = paths.filter { known[$0] == nil }
        if !missing.isEmpty { DispatchQueue.global(qos: .utility).async { readShownNames(missing) } }
        return paths.compactMap { known[$0] }
    }

    private static func readShownNames(_ paths: [String]) {
        for path in paths {
            let name = plainName(FileManager.default.displayName(atPath: path))
            shownNames.withLock { $0[path] = name }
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

    /// Only with a browser in front: elsewhere these keys do something else, or the words mean something else.
    private static let pageCommands: [String: InstantCommand] = {
        var all: [String: InstantCommand] = [
            "reopen closed tab": .key("cmd+shift+t"), "reopen the closed tab": .key("cmd+shift+t"), "reopen the last tab": .key("cmd+shift+t"),
            "last tab": .key("cmd+9"), "go to the last tab": .key("cmd+9"), "switch to the last tab": .key("cmd+9"),
            "address bar": .key("cmd+l"), "select the address bar": .key("cmd+l"), "go to the address bar": .key("cmd+l"),
            "find on page": .key("cmd+f"), "find on the page": .key("cmd+f"), "find on this page": .key("cmd+f"),
            "scroll to the top": .key("cmd+up"), "scroll to top": .key("cmd+up"),
            "scroll to the bottom": .key("cmd+down"), "scroll to bottom": .key("cmd+down"),
        ]
        for (i, word) in ["one", "two", "three", "four", "five", "six", "seven", "eight"].enumerated() {
            for number in [word, "\(i + 1)"] {
                all["switch to tab \(number)"] = .key("cmd+\(i + 1)")
                all["go to tab \(number)"] = .key("cmd+\(i + 1)")
            }
        }
        return all
    }()

    /// Whether the key means what was said in the app in front: ⌘R is Reload in a browser, but Run in Xcode and Reply in Mail.
    static func allowed(_ combo: String, front: @autoclosure () -> String?) -> Bool {
        let extra: Set<String>
        switch combo {
        case "cmd+r": extra = []
        case "cmd+[", "cmd+]": extra = [TabbedApps.finder]
        case "cmd+t", "ctrl+tab", "ctrl+shift+tab": extra = TabbedApps.terminals.union([TabbedApps.finder])
        default: return true
        }
        guard let front = front() else { return false }
        return TabbedApps.hasTabs(front) || extra.contains(front)
    }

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
        // What "this" means is on the screen, which only the model looks at.
        let pointing: Set<String> = ["this", "that", "these", "those", "isko", "usko"]
        guard query.count <= 8, !query.contains(where: { joiners.contains($0) || pointing.contains($0) }), !["it", "them"].contains(query.joined(separator: " ")),
              let encoded = query.joined(separator: " ").addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { return nil }
        return .web(site + encoded)
    }

    /// `front` is the bundle id of the app in front.
    static func match(_ text: String, apps: @autoclosure () -> [String] = InstalledApps.names,
                      front: @autoclosure () -> String? = TabbedApps.front()) -> InstantCommand? {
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
        let phrase = words.joined(separator: " ")
        if let command = pageCommands[phrase] { return front().map(TabbedApps.hasTabs) == true ? command : nil }
        if case .key(let combo)? = commands[phrase], !allowed(combo, front: front()) { return nil }
        // The search words keep their symbols, so "c++" and "3.5mm" are searched as said.
        if let command = commands[phrase] ?? search(NativeParser.normalized(text).map { $0.lowercased() }, apps: apps) { return command }
        guard words.first == "open", words.count >= 2, words.count <= 5 else { return nil }
        var name = Array(words.dropFirst())
        if name.first == "the" { name.removeFirst() }
        if name.count > 1, name.last == "app" { name.removeLast() }
        return InstalledApps.match(name, in: apps()).map(InstantCommand.open)
    }

    /// What the user is told when `run` returns false.
    static let nothingMoved = "Nothing moved. Point at what you want to scroll."

    /// Keys, scrolling and windows. `.open` and `.web` run through `NativeExecutor` instead. False for a scroll that
    /// moved nothing: the page is at its end, or the pointer is over something that does not scroll.
    @discardableResult
    static func run(_ command: InstantCommand, on desktop: MacDesktop) async throws -> Bool {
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
            let before = await picture(of: desktop)
            try await scroll(dy: dy, on: desktop)
            // A picture that can't be taken is no sign that nothing moved.
            guard let before else { return true }
            return try await moved { await picture(of: desktop).map { $0.changedCells(from: before) >= 4 } ?? true }
        }
        return true
    }

    private static func picture(of desktop: MacDesktop) async -> Raster? {
        guard let frame = try? await desktop.capture() else { return nil }
        return try? Raster(jpeg: frame, width: 160, height: 100)
    }

    /// Asks `changed` every 0.1 s for half a second: a scroll shows a moment after it is posted.
    static func moved(_ changed: () async -> Bool) async throws -> Bool {
        for _ in 0..<5 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if await changed() { return true }
        }
        return false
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
        else { throw GlideError("Glide couldn't see the screen yet. Try again in a moment.") }
        guard let screen = Displays.start(await Displays.current(), pointer: mouse), screen.info.bounds.contains(mouse) else {
            throw GlideError("your pointer is on a display that is switched off for Glide")
        }
        // The desktop keeps a point inside the display it captures, so a pointer that moved away would scroll the wrong place.
        guard desktop.frameBounds()?.contains(mouse) == true else { throw GlideError("your pointer moved to another display") }
        try await desktop.perform(.scroll(x: (mouse.x - unit.minX) / unit.width, y: (mouse.y - unit.minY) / unit.height, dx: 0, dy: dy))
    }
}
