import Foundation

/// What the executor needs from the Mac, so its logic can be tested with a fake.
protocol NativeSystem: AnyObject {
    /// An app name, URL or file path, opened the way the `act` tool's open does it.
    func open(_ target: String) async throws
    func openURL(_ url: URL) async -> Bool
    func frontmostBundleID() async -> String?
    /// The tool's trimmed output, or nil when it failed or ran past the timeout (it is killed then).
    func run(_ tool: String, _ arguments: [String], timeout: Double) async -> String?
    /// A key combo posted to the system, not to an app. Layout-aware combos are matched by character.
    func press(_ combo: String, layoutAware: Bool) async throws
    /// Paths of files in the user's home whose names contain every word, most recently used first.
    func spotlight(_ words: [String], limit: Int, within seconds: Double) async -> [String]
    func fileExists(_ path: String) -> Bool
    /// Scrolls the pointer's display; positive is down. False when nothing on it moved.
    func scroll(dy: Double) async throws -> Bool
    /// The height of the pointer's display, in what `scroll` counts in.
    func pageHeight() async throws -> Double
    func press(_ key: MediaKey) async throws
    /// A key press that goes through the safety gate first. Throws where there is no gate and the key needs one.
    func pressChecked(_ combo: String) async throws
    /// The numbered elements of the app in front, read now. Nil where nothing can be read.
    func elements() async -> ElementTable?
    /// Clicks an element of the table `elements()` just returned, through the safety gate.
    func clickChecked(_ element: UIElement) async throws
    /// Starts, adjusts or stops the slow scroll of the front window. Returns what to tell the user.
    func autoScroll(_ command: AutoScrollCommand) async throws -> String
    /// Ordinary windows on displays Glide may use, front to back. Geometry only.
    func placedWindows() async -> [PlacedWindow]
    /// Brings one of the windows `placedWindows()` just returned to the front. Closes and moves nothing.
    func raise(_ window: PlacedWindow) async throws
    /// False when the clock in the menu bar was not found, so another way may be tried.
    func openNotificationCenter() async -> Bool
}

extension NativeSystem {
    func openNotificationCenter() async -> Bool { false }
    func autoScroll(_ command: AutoScrollCommand) async throws -> String { throw GlideError("scrolling is not available here") }
    func placedWindows() async -> [PlacedWindow] { [] }
    func raise(_ window: PlacedWindow) async throws { throw GlideError("switching windows is not available here") }
    func scroll(dy: Double) async throws -> Bool { throw GlideError("scrolling is not available here") }
    func pageHeight() async throws -> Double { throw GlideError("scrolling is not available here") }
    func press(_ key: MediaKey) async throws { throw GlideError("keys are not available here") }
    func pressChecked(_ combo: String) async throws { throw GlideError("keys are not available here") }
    func elements() async -> ElementTable? { nil }
    func clickChecked(_ element: UIElement) async throws { throw GlideError("clicking is not available here") }
}

/// System Settings pages: the new extension id first, the legacy pane id second, since macOS versions differ.
enum SettingsPanes {
    static let bundleID = "com.apple.systempreferences"

    static let candidates: [String: [String]] = [
        "wifi": ["com.apple.wifi-settings-extension", "com.apple.preference.network"],
        "bluetooth": ["com.apple.BluetoothSettings", "com.apple.preferences.Bluetooth"],
        "network": ["com.apple.Network-Settings.extension", "com.apple.preference.network"],
        "sound": ["com.apple.Sound-Settings.extension", "com.apple.preference.sound"],
        "displays": ["com.apple.Displays-Settings.extension", "com.apple.preference.displays"],
        "keyboard": ["com.apple.Keyboard-Settings.extension", "com.apple.preference.keyboard"],
        "trackpad": ["com.apple.Trackpad-Settings.extension", "com.apple.preference.trackpad"],
        "mouse": ["com.apple.Mouse-Settings.extension", "com.apple.preference.mouse"],
        "battery": ["com.apple.Battery-Settings.extension", "com.apple.preference.battery"],
        "notifications": ["com.apple.Notifications-Settings.extension", "com.apple.preference.notifications"],
        "focus": ["com.apple.Focus-Settings.extension", "com.apple.preference.notifications"],
        "privacy": ["com.apple.settings.PrivacySecurity.extension", "com.apple.preference.security"],
        "general": ["com.apple.systempreferences.GeneralSettings", "com.apple.preference.general"],
        "appearance": ["com.apple.Appearance-Settings.extension", "com.apple.preference.general"],
        "wallpaper": ["com.apple.Wallpaper-Settings.extension", "com.apple.preference.desktopscreeneffect"],
        "accessibility": ["com.apple.Accessibility-Settings.extension", "com.apple.preference.universalaccess"],
        "software update": ["com.apple.Software-Update-Settings.extension", "com.apple.preferences.softwareupdate"],
        "date time": ["com.apple.Date-Time-Settings.extension", "com.apple.preference.datetime"],
        "storage": ["com.apple.settings.Storage"],
    ]

    private static let aliases: [String: String] = [
        "wi-fi": "wifi", "wi fi": "wifi", "wireless": "wifi", "internet": "network", "ethernet": "network",
        "audio": "sound", "volume": "sound", "display": "displays", "monitor": "displays", "screen": "displays",
        "brightness": "displays", "power": "battery", "energy": "battery", "notification": "notifications",
        "do not disturb": "focus", "security": "privacy", "privacy security": "privacy", "dark mode": "appearance",
        "background": "wallpaper", "desktop background": "wallpaper", "update": "software update", "updates": "software update",
        "date": "date time", "time": "date time", "date and time": "date time", "disk": "storage",
    ]

    static var names: [String] { candidates.keys.sorted() }

    static func pane(for spoken: String) -> String? {
        candidates[spoken] != nil ? spoken : aliases[spoken]
    }
}

struct NativeExecutor {
    let system: NativeSystem
    /// How long System Settings gets to come to the front before the next candidate page is tried.
    var settleTimeout: Double = 5
    var scrolls: ScrollMemoryStore = .shared
    var routines: Routines = .shared
    /// Controlling System Events makes macOS ask the user first, once; this is long enough to answer.
    private static let permissionTimeout: Double = 60

    private static let cgSession = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"

    func run(_ action: NativeAction) async -> NativeResult {
        // "again" means the scroll just before it, not one with other things done in between.
        switch action {
        case .scroll, .scrollPages: break
        default: scrolls.clear()
        }
        // An open is recorded by the desktop that does it; nothing else here is.
        if case .open = action {} else { routines.spoil() }
        // A scroll the person asked for, a key or a click would fight a slow scroll still running.
        switch action {
        case .scroll, .scrollPages, .key, .clickLabel: _ = try? await system.autoScroll(.stop)
        default: break
        }
        switch action {
        case .autoScroll(let command):
            do {
                return NativeResult(ok: true, message: try await system.autoScroll(command))
            } catch {
                return Self.failure(error)
            }
        case .focusWindow(let place):
            guard let window = WindowPlacement.resolve(place, in: await system.placedWindows()) else {
                return .failed("Could not tell which window you mean.")
            }
            do {
                try await system.raise(window)
                return NativeResult(ok: true, message: "Switched to \(window.app)")
            } catch {
                return Self.failure(error)
            }
        case .scroll(let dy):
            return await scroll { dy }
        case .scrollPages(let pages):
            // A little is kept from the page before, so the reader finds their place.
            return await scroll { try await system.pageHeight() * 0.85 * pages }
        case .media(let key):
            do {
                try await system.press(key)
                return NativeResult(ok: true, message: key.done)
            } catch {
                return Self.failure(error)
            }
        case .key(let combo):
            do {
                try await system.pressChecked(combo)
                return NativeResult(ok: true, message: "Pressed \(combo)")
            } catch {
                return Self.failure(error)
            }
        case .notificationCenter:
            if await system.openNotificationCenter() { return NativeResult(ok: true, message: "Opened Notification Center") }
            let source = """
                tell application "System Events"
                    click menu bar item "Clock" of menu bar 1 of application process "ControlCenter"
                end tell
                """
            return await script(source, timeout: Self.permissionTimeout, failed: "Could not open Notification Center. Click the clock at the top right of the screen.") { _ in
                "Opened Notification Center"
            }
        case .clickLabel(let label):
            guard let table = await system.elements() else { return .failed("Could not read the screen.") }
            guard let element = NativeParser.uniqueElement(named: label, in: table) else {
                return .failed("Not exactly one control is called “\(label)”.")
            }
            do {
                try await system.clickChecked(element)
                return NativeResult(ok: true, message: "Clicked \(ElementTable.clean(element.name, limit: 40))")
            } catch {
                return Self.failure(error)
            }
        case .open(let target):
            return await open(target)
        case .settingsPane(let pane):
            return await settings(pane)
        case .findFiles(let query):
            let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !words.isEmpty else { return .failed("Say what the file is called.") }
            return Self.found(query, paths: await system.spotlight(words, limit: 8, within: 2), home: NSHomeDirectory())
        case .setVolume(let percent):
            let value = Self.clamp(percent)
            return await script("set volume output volume \(value)", failed: Self.noVolume) { _ in "Volume \(value)%" }
        case .changeVolume(let delta):
            let step = max(-100, min(100, delta))
            let source = """
                set v to (output volume of (get volume settings)) + (\(step))
                if v > 100 then set v to 100
                if v < 0 then set v to 0
                set volume output volume v
                return v
                """
            return await script(source, failed: Self.noVolume) { "Volume \($0)%" }
        case .mute(let on):
            return await script("set volume output muted \(on)", failed: Self.noVolume) { _ in on ? "Muted" : "Unmuted" }
        case .darkMode(let on):
            let change = on.map { "set dark mode to \($0)" } ?? "set dark mode to not dark mode"
            let source = """
                tell application "System Events"
                    tell appearance preferences
                        \(change)
                        return dark mode
                    end tell
                end tell
                """
            let failed = "Could not change dark mode. Allow Glide to control System Events in System Settings > Privacy & Security > Automation, then try again."
            return await script(source, timeout: Self.permissionTimeout, failed: failed) { $0 == "true" ? "Dark mode on" : "Dark mode off" }
        case .lockScreen:
            if system.fileExists(Self.cgSession) {
                if await system.run(Self.cgSession, ["-suspend"], timeout: 3) != nil { return NativeResult(ok: true, message: "Locked") }
            }
            return await press("ctrl+cmd+q", layoutAware: true, done: "Locked")
        case .sleepDisplay:
            let out = await system.run("/usr/bin/pmset", ["displaysleepnow"], timeout: 3)
            return out == nil ? .failed("Could not put the display to sleep.") : NativeResult(ok: true, message: "Display asleep")
        case .screenshot(let selection):
            // The screenshot shortcuts are bound to the physical key, so the layout is not consulted.
            return await press(selection ? "cmd+shift+4" : "cmd+shift+3", layoutAware: false,
                               done: selection ? "Drag over the area to capture" : "Screenshot taken")
        case .openTrashFolder:
            do {
                try await system.open((NSHomeDirectory() as NSString).appendingPathComponent(".Trash"))
                return NativeResult(ok: true, message: "Opened the Trash")
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Steps

    private func scroll(_ amount: () async throws -> Double) async -> NativeResult {
        do {
            let dy = try await amount()
            guard try await system.scroll(dy: dy) else { return NativeResult(ok: true, message: Instant.nothingMoved) }
            scrolls.note(dy)
            return NativeResult(ok: true, message: dy < 0 ? "Scrolled up" : "Scrolled down")
        } catch {
            return Self.failure(error)
        }
    }

    private func open(_ raw: String) async -> NativeResult {
        let target = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return .failed("Nothing to open.") }
        let resolved = Self.resolve(target)
        let opened = "Opened " + (resolved.hasPrefix("/") ? (resolved as NSString).lastPathComponent : target)
        do {
            try await system.open(resolved)
        } catch let error as GlideError where error.opened {
            return NativeResult(ok: false, message: error.message, opened: opened)
        } catch {
            return .failed(error.localizedDescription)
        }
        return NativeResult(ok: true, message: opened)
    }

    private func settings(_ pane: String) async -> NativeResult {
        guard let ids = SettingsPanes.candidates[pane] else {
            return .failed("There is no Settings page called \(pane). Known pages: \(SettingsPanes.names.joined(separator: ", ")).")
        }
        for id in ids {
            guard let url = URL(string: "x-apple.systempreferences:\(id)"), await system.openURL(url) else { continue }
            if await cameToFront(SettingsPanes.bundleID) { return NativeResult(ok: true, message: "Opened \(pane) settings") }
        }
        return .failed("Could not open the \(pane) page of System Settings.")
    }

    private func cameToFront(_ bundle: String) async -> Bool {
        let end = Date().addingTimeInterval(settleTimeout)
        while true {
            if await system.frontmostBundleID() == bundle { return true }
            if Date() >= end { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private static let noVolume = "Could not change the volume. Some displays and speakers only have their own volume control."

    private func script(_ source: String, timeout: Double = 3, failed: String, done: (String) -> String) async -> NativeResult {
        guard let out = await system.run("/usr/bin/osascript", ["-e", source], timeout: timeout) else { return .failed(failed) }
        return NativeResult(ok: true, message: done(out))
    }

    private func press(_ combo: String, layoutAware: Bool, done: String) async -> NativeResult {
        do {
            try await system.press(combo, layoutAware: layoutAware)
            return NativeResult(ok: true, message: done)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Pure helpers

    static func clamp(_ percent: Int) -> Int { max(0, min(100, percent)) }

    /// A "no" to the safety prompt, or a stop, is an answer: handing the request to the model would ask again or restart it.
    static func failure(_ error: Error) -> NativeResult {
        if error is CancellationError { return NativeResult(ok: true, message: "Stopped") }
        if ConfirmAnswer.isRefusal(error.localizedDescription) { return NativeResult(ok: true, message: "Okay, not done") }
        return .failed(error.localizedDescription)
    }

    /// What to hand the system's open: URLs as they are, domains with https, ~ expanded. App names and
    /// paths pass through; the system's open tells them apart.
    static func resolve(_ target: String) -> String {
        let lower = target.lowercased()
        if target.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*://"#, options: .regularExpression) != nil || lower.hasPrefix("mailto:")
            || lower.hasPrefix("x-apple.systempreferences:") { return target }
        if NativeParser.isDomain(lower) { return "https://" + target }
        if target.hasPrefix("~") { return (target as NSString).expandingTildeInPath }
        return target
    }

    /// One line per file: its name and the folder it is in, with the home folder shown as ~.
    static func found(_ query: String, paths: [String], home: String) -> NativeResult {
        guard !paths.isEmpty else { return NativeResult(ok: true, message: "No files found for “\(query)”.") }
        let lines = paths.map { path -> String in
            let name = (path as NSString).lastPathComponent
            var folder = (path as NSString).deletingLastPathComponent
            if folder == home { folder = "~" } else if folder.hasPrefix(home + "/") { folder = "~" + folder.dropFirst(home.count) }
            return "\(name) in \(folder)"
        }
        let count = paths.count == 1 ? "1 file" : "\(paths.count) files"
        return NativeResult(ok: true, message: "Found \(count) for “\(query)”:", detail: lines)
    }
}
