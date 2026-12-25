import Foundation

/// Common Mac actions the OS can do in one step, without the model or a screenshot.
/// Nothing here deletes, empties, quits or shuts down anything.
enum NativeAction: Equatable, Sendable {
    /// An app name, a URL, a domain like youtube.com, or a file or folder path (~ allowed).
    case open(target: String)
    /// A key of `SettingsPanes.candidates`, like "wifi" or "sound".
    case settingsPane(String)
    case findFiles(query: String)
    case setVolume(percent: Int)
    case changeVolume(delta: Int)
    case mute(Bool)
    /// Nil switches to the other appearance.
    case darkMode(Bool?)
    case lockScreen
    case sleepDisplay
    case screenshot(selection: Bool)
    case openTrashFolder
    /// Positive scrolls down. Only the spoken commands make this; the model has Instant and the screen tools.
    case scroll(dy: Double)
    /// Screenfuls instead of an amount; positive scrolls down.
    case scrollPages(Double)
    /// A media key. Play and pause are one key, so nobody knows which of the two it did.
    case media(MediaKey)
    /// A combo from `NativeKeys`, in `Keys.parse` form like "cmd+s".
    case key(combo: String)
    case notificationCenter
    /// Resolved against the live element table; anything but exactly one match fails so the model takes over.
    case clickLabel(String)
    /// Gentle continuous scrolling of the front window, until it is told to stop or something ends it.
    case autoScroll(AutoScrollCommand)
    /// Brings the open window that sits in a place on screen to the front. Never closes or moves anything.
    case focusWindow(WindowPlace)
}

/// The raw values are the `system` tool's.
enum MediaKey: String, Sendable {
    case playPause = "play_pause", next, previous

    /// NX_KEYTYPE_PLAY, NX_KEYTYPE_NEXT and NX_KEYTYPE_PREVIOUS.
    var code: Int {
        switch self {
        case .playPause: return 16
        case .next: return 17
        case .previous: return 18
        }
    }

    var done: String {
        switch self {
        case .playPause: return "Pressed play/pause"
        case .next: return "Pressed next track"
        case .previous: return "Pressed previous track"
        }
    }
}

struct NativeResult: Equatable {
    let ok: Bool
    let message: String
    var detail: [String] = []
    /// What to tell the user of an open that worked, though its app did not come to the front. Still a failure for the
    /// model, which has to look before it types.
    var opened: String?

    static func failed(_ message: String) -> NativeResult { NativeResult(ok: false, message: message) }

    var text: String { ([message] + detail).joined(separator: "\n") }
}

extension NativeAction {
    /// The model's `system` tool input, as described in `Tools.definitions`.
    static func fromTool(_ args: [String: Any]) throws -> NativeAction {
        func text(_ key: String) -> String? {
            let value = (args[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return value.isEmpty ? nil : value
        }
        switch args["do"] as? String ?? "" {
        case "open":
            guard let target = text("target") else { throw GlideError("'open' needs a target") }
            return .open(target: target)
        case "settings":
            guard let target = text("target")?.lowercased() else { return .open(target: "System Settings") }
            return .settingsPane(SettingsPanes.pane(for: target) ?? target)
        case "find":
            guard let query = text("query") ?? text("target") else { throw GlideError("'find' needs a query") }
            return .findFiles(query: query)
        case "volume":
            if let value = args["value"] as? NSNumber { return .setVolume(percent: value.intValue) }
            if let change = args["change"] as? NSNumber { return .changeVolume(delta: change.intValue) }
            throw GlideError("'volume' needs a value (0-100) or a change (like -10)")
        case "mute": return .mute(args["value"] as? Bool ?? true)
        case "dark_mode": return .darkMode(args["value"] as? Bool)
        case "lock": return .lockScreen
        case "sleep_display": return .sleepDisplay
        case "screenshot": return .screenshot(selection: args["selection"] as? Bool ?? false)
        case "trash": return .openTrashFolder
        case "media":
            guard let key = text("value").flatMap(MediaKey.init) else { throw GlideError("'media' needs a value: play_pause, next or previous") }
            return .media(key)
        case let other:
            throw GlideError("unknown 'do' '\(other)'; use open, settings, find, volume, mute, dark_mode, lock, sleep_display, screenshot, trash or media")
        }
    }
}
