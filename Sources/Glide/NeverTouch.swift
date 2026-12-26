import AppKit

/// Apps the user has said Glide must never touch, and password managers unless the user allowed them. Checked before every action and before anything on screen is read;
/// their windows are left out of every picture Glide takes. When Glide cannot tell, it refuses.
enum NeverTouch {
    private static let key = "neverTouch"
    typealias Windows = [[String: Any]]

    /// Bundle id to the name shown in Settings.
    static var apps: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Password managers, listed from the start so an open one is never in a picture sent to an AI.
    static let passwordManagers = [
        "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7", "com.bitwarden.desktop": "Bitwarden",
        "com.apple.Passwords": "Passwords", "com.apple.keychainaccess": "Keychain Access", "org.keepassxc.keepassxc": "KeePassXC",
        "com.dashlane.dashlanephonefinal": "Dashlane", "com.lastpass.LastPass": "LastPass", "me.proton.pass.electron": "Proton Pass",
    ]

    /// Adds the password managers once in the life of these settings, so one the user takes off the list stays off.
    static func addPasswordManagers(to defaults: UserDefaults = .standard) {
        let done = "neverTouchSeeded"
        guard !defaults.bool(forKey: done) else { return }
        let own = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        defaults.set(own.merging(passwordManagers.filter { !blocks(bundle: $0.key, in: own) }) { mine, _ in mine }, forKey: key)
        defaults.set(true, forKey: done)
    }

    /// Listed by Glide, not by the user, and not on this Mac: still protected, but not worth naming anywhere.
    static func isAbsent(_ bundle: String, installed: (String) -> Bool = isInstalled) -> Bool {
        passwordManagers[bundle] != nil && !installed(bundle)
    }

    static let isInstalled: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }

    /// Adds the app at `url` to `list`. False for something that is not an app, or Glide itself.
    @discardableResult
    static func add(appAt url: URL, to list: inout [String: String]) -> Bool {
        guard let bundle = Bundle(url: url)?.bundleIdentifier, bundle != Bundle.main.bundleIdentifier else { return false }
        let shown = FileManager.default.displayName(atPath: url.path)
        list[bundle] = shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
        return true
    }

    static func blocks(bundle: String?, in list: [String: String] = apps) -> Bool {
        guard let bundle = bundle?.lowercased(), !bundle.isEmpty else { return false }
        return list.keys.contains { covers($0, bundle) }
    }

    /// A password manager's helpers have ids under its own, like the Passwords menu bar panel. Not so for other apps:
    /// Chrome's id is also the start of Chrome Canary's.
    private static func covers(_ listed: String, _ bundle: String) -> Bool {
        let id = listed.lowercased()
        return bundle == id || passwordManagers[listed] != nil && bundle.hasPrefix(id + ".")
    }

    static func blocks(pid: pid_t, in list: [String: String] = apps) -> Bool {
        guard !list.isEmpty else { return false }
        return blocks(bundle: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, in: list)
    }

    /// An app named the way `open -a` takes it: "Slack", "1Password.app", a path or a bundle id.
    static func blocks(name: String, in list: [String: String] = apps) -> Bool {
        let want = plain(name)
        guard !want.isEmpty else { return false }
        // The list keeps one name of each app; a Mac in another language knows it by two.
        return list.contains { bundle, shown in bundle.lowercased() == want || plain(shown) == want }
            || !list.isEmpty && blocks(bundle: InstalledApps.bundleID(of: name.trimmingCharacters(in: .whitespacesAndNewlines)), in: list)
    }

    private static func plain(_ name: String) -> String {
        let last = (name.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).lastPathComponent
        return (last.lowercased().hasSuffix(".app") ? String(last.dropLast(4)) : last).lowercased()
    }

    static func blocks(appAt url: URL?, in list: [String: String] = apps) -> Bool {
        guard let url else { return false }
        return blocks(bundle: Bundle(url: url)?.bundleIdentifier, in: list) || blocks(name: url.path, in: list)
    }

    /// Whether `open` with these arguments would reach a listed app, worked out the way `MacDesktop.openTarget` opens it.
    static func blocksOpening(_ target: String, app: String?, in list: [String: String] = apps) -> Bool {
        guard !list.isEmpty else { return false }
        // `open` drops `app` when the target is a plain app name, so both are checked.
        if let app, !app.isEmpty, blocks(name: app, in: list) || blocks(appAt: URL(fileURLWithPath: app), in: list) { return true }
        if target.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil, let url = URL(string: target) {
            return blocks(appAt: NSWorkspace.shared.urlForApplication(toOpen: url), in: list)
        }
        let path = (target as NSString).expandingTildeInPath
        if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) {
            let file = URL(fileURLWithPath: path)
            return blocks(appAt: file, in: list) || blocks(appAt: NSWorkspace.shared.urlForApplication(toOpen: file), in: list)
        }
        return blocks(name: target, in: list)
    }

    static func name(of bundle: String?, in list: [String: String] = apps) -> String {
        guard let bundle = bundle?.lowercased() else { return "That app" }
        return list.first { covers($0.key, bundle) }?.value ?? "That app"
    }

    static func refusal(_ name: String) -> String {
        "\(name) is on the user's list of apps Glide must never touch, so nothing was done. Do not try to reach it another way. "
            + "Tell the user, or open another app to bring it to the front."
    }

    /// Every window on screen, front to back. Nil when macOS does not say.
    static func windows() -> Windows? {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? Windows
    }

    /// The processes with a window at `p` (global points, top-left origin), front to back down to the first ordinary
    /// window, Glide's own left out. Overlays above it count too: one that lets clicks through would hand them on.
    static func owners(at p: CGPoint, in windows: Windows) -> [pid_t] {
        var found: [pid_t] = []
        for info in windows {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.contains(p),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { continue }
            found.append(pid)
            if info[kCGWindowLayer as String] as? Int ?? 0 == 0 { break }
        }
        return found
    }

    /// Listed apps with a window on screen now. Nil when that cannot be checked; empty when the list is.
    static func shown(in windows: Windows? = nil, list: [String: String] = apps,
                      bundle: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }) -> Set<pid_t>? {
        guard !list.isEmpty else { return [] }
        guard let windows = windows ?? Self.windows() else { return nil }
        let pids = Set(windows.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
        return pids.filter { blocks(bundle: bundle($0), in: list) }
    }

    /// Why an action that lands on the app in front, or under `points`, may not run. Nil when it may.
    static func refusal(front: String?, points: [CGPoint], windows: () -> Windows? = NeverTouch.windows, list: [String: String] = apps,
                        bundle: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }) -> String? {
        guard !list.isEmpty else { return nil }
        if blocks(bundle: front, in: list) { return refusal(name(of: front, in: list)) }
        guard !points.isEmpty else { return nil }
        guard let windows = windows() else { return "Glide could not check which app is under that spot, so nothing was done. Look again." }
        for p in points {
            for pid in owners(at: p, in: windows) {
                guard let id = bundle(pid), blocks(bundle: id, in: list) else { continue }
                return refusal(name(of: id, in: list))
            }
        }
        return nil
    }

    /// macOS's own screenshot keys, ⌘⇧3, ⌘⇧4 and ⌘⇧5 with or without ⌃. They are physical keys, so the combo is read
    /// both as US keys and through the current layout.
    static func isScreenshot(_ combo: String) -> Bool {
        [nil, KeyboardLayout.current].contains { layout in
            guard let (code, flags) = try? Keys.parse(combo, layout: layout) else { return false }
            return [20, 21, 23].contains(code) && flags.contains([.maskCommand, .maskShift])
        }
    }

    /// Why a screenshot key may not be pressed now: a listed app is on screen, or that cannot be checked.
    static func screenshotRefusal(_ combo: String) -> String? {
        guard isScreenshot(combo), shown()?.isEmpty != true else { return nil }
        return "An app the user told Glide never to touch is on screen, so no screenshot was taken."
    }

    /// For the model's instructions: what it must leave alone, by any route.
    static func promptNote(_ list: [String: String] = apps, installed: (String) -> Bool = isInstalled) -> String {
        let names = list.filter { !isAbsent($0.key, installed: installed) }.values.sorted()
        guard !names.isEmpty else { return "" }
        return "\n\nNever touch these apps, by any route: not on screen, not with commands, not their files or data: \(names.joined(separator: ", ")). "
            + "Glide leaves them out of every picture and refuses every step in them."
    }
}
