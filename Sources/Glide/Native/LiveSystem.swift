import AppKit
import CoreGraphics
import Foundation

/// The real Mac behind `NativeExecutor`.
final class LiveSystem: NativeSystem {
    private let desktop: Desktop
    /// The safety gate and the way it asks the user. Without them, keys that can send or paste and every click refuse.
    private let gate: SafetyGate?
    private let ask: ((String) async -> ConfirmAnswer)?
    private let frontmost: () async -> pid_t?
    private let post: (CGKeyCode, CGEventFlags) async -> Void

    init(desktop: Desktop, gate: SafetyGate? = nil, ask: ((String) async -> ConfirmAnswer)? = nil,
         frontmost: @escaping () async -> pid_t? = { await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier } },
         post: @escaping (CGKeyCode, CGEventFlags) async -> Void = LiveSystem.postKey) {
        self.desktop = desktop
        self.gate = gate
        self.ask = ask
        self.frontmost = frontmost
        self.post = post
    }

    func scroll(dy: Double) async throws -> Bool {
        guard let mac = desktop as? MacDesktop else { throw GlideError("scrolling is not available here") }
        return try await Instant.run(.scroll(dy: dy), on: mac)
    }

    func pageHeight() async throws -> Double {
        guard let mac = desktop as? MacDesktop else { throw GlideError("scrolling is not available here") }
        try await Instant.prepare(on: mac)
        guard let display = mac.frameBounds(), let unit = mac.screenRect(x: 0, y: 0, width: 1, height: 1), unit.height > 0
        else { throw GlideError("Glide couldn't see the screen yet. Try again in a moment.") }
        return display.height / unit.height
    }

    func press(_ key: MediaKey) async throws {
        for down in [true, false] {
            let state = down ? 0xA : 0xB
            // Subtype 8 is how the keyboard's own media keys arrive.
            await MainActor.run {
                NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                                   timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: key.code << 16 | state << 8, data2: -1)?
                    .cgEvent?.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func autoScroll(_ command: AutoScrollCommand) async throws -> String {
        switch command {
        case .stop:
            AutoScroller.shared.stop()
            return "Stopped scrolling"
        case .faster, .slower:
            let faster = command == .faster
            guard AutoScroller.shared.adjust({ faster ? $0.faster() : $0.slower() }) else { throw GlideError("nothing is scrolling") }
            return faster ? "Scrolling faster" : "Scrolling slower"
        case .start(let up):
            guard let mac = desktop as? MacDesktop else { throw GlideError("scrolling is not available here") }
            // The first step is checked now, so a refusal reaches the user instead of a loop that ends at once.
            try await Instant.prepare(on: mac)
            let env = LiveAutoScroll(desktop: mac)
            await MainActor.run { env.begin() }
            guard await AutoScroller.shared.start(up: up, env: env) != nil else {
                await env.finished(.stopped)
                throw GlideError("There is no window under your pointer to scroll. Point at the page, then try again.")
            }
            return "Scrolling slowly. Say stop to end it."
        }
    }

    /// The clock is found by its identifier, since its name is in the user's language. This needs no permission to control another app.
    func openNotificationCenter() async -> Bool {
        let pid = await MainActor.run {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first?.processIdentifier
        }
        guard let pid, let app = AXAccess.application(pid, timeout: 0.6), let bar = Self.attribute(app, kAXExtrasMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return false }
        let menuBar = bar as! AXUIElement
        AXUIElementSetMessagingTimeout(menuBar, 0.6)
        let end = Date().addingTimeInterval(2)
        for item in (Self.attribute(menuBar, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(60) where Date() < end {
            AXUIElementSetMessagingTimeout(item, 0.6)
            guard Self.attribute(item, kAXIdentifierAttribute) as? String == "com.apple.menuextra.clock" else { continue }
            return SilentPress.delivered(AXUIElementPerformAction(item, kAXPressAction as CFString))
        }
        return false
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }

    func placedWindows() async -> [PlacedWindow] {
        let displays = await Displays.current().filter(\.allowed).map(\.info.bounds)
        return WindowPlacement.onAllowedDisplays(WindowPlacement.live(), displays: displays)
    }

    func raise(_ window: PlacedWindow) async throws {
        guard AXIsProcessTrusted() else { throw GlideError("Glide can't switch windows because Accessibility is off. The user can turn it on in Glide's Settings > Permissions.") }
        guard !NeverTouch.blocks(pid: window.pid) else { throw GlideError("that app is on the list Glide never touches") }
        let target = try MacWindow(pid: window.pid, at: window.frame)
        await target.focus()
        // Raising is a request; the app decides.
        for _ in 0..<10 {
            if await frontmostPID() == window.pid { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard await frontmostPID() == window.pid else { throw GlideError("\(window.app) did not come to the front") }
        if let mac = desktop as? MacDesktop {
            mac.noteWindowChange(.restored)
            _ = try? await mac.frame()
        }
    }

    private func frontmostPID() async -> pid_t? { await frontmost() }

    /// A key goes to whatever is in front, and Glide has only just stepped back: its own window must not get it.
    private func waitUntilGlideIsNotInFront() async throws {
        for _ in 0..<5 {
            guard await frontmostPID() == getpid() else { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw GlideError("Glide's own window is in front, so the key was not pressed")
    }

    func pressChecked(_ combo: String) async throws {
        let action = Action.key(combo, times: 1)
        guard let gate, let ask else {
            if NativeKeys.needsGate(combo) { throw GlideError("\(combo) needs the safety check, which is not connected here") }
            try await waitUntilGlideIsNotInFront()
            if let why = await desktop.refusal(for: action) { throw GlideError(why) }
            return try await press(combo, layoutAware: true)
        }
        try await gate.acting {
            try await waitUntilGlideIsNotInFront()
            if let why = await desktop.refusal(for: action) { throw GlideError(why) }
            // Only the user's own spoken commands reach here: the model's `system` tool has no key, it presses keys through `act`.
            try await gate.check(action, userAsked: true, ask: ask)
            try await press(combo, layoutAware: true)
        }
    }

    func elements() async -> ElementTable? {
        // The table is read against the last frame's bounds, so a frame comes first.
        _ = try? await desktop.frame()
        return await desktop.elements()
    }

    func clickChecked(_ element: UIElement) async throws {
        guard let gate, let ask else { throw GlideError("clicking needs the safety check, which is not connected here") }
        if let why = await desktop.blocker(of: element.id, listed: element) { throw GlideError("not clicked because \(why)") }
        let click = Action.click(x: element.center.x, y: element.center.y, button: "left", count: 1, modifiers: [])
        try await gate.acting {
            // Before the gate, which reads the control under a click.
            if let why = await desktop.refusal(for: click) { throw GlideError(why) }
            // A field's name is its placeholder ("Send a message"), not something a click on it does.
            let isField = ["text field", "text area", "search field", "combo box", "password field"].contains(element.role)
            try await gate.check(click, label: isField ? nil : element.name, ask: ask)
            try await desktop.perform(click)
        }
    }

    // The desktop's open refuses anything that would run a program and brings the app to the front.
    func open(_ target: String) async throws {
        try await desktop.perform(.open(InstalledApps.fileName(of: target), app: nil))
    }

    func openURL(_ url: URL) async -> Bool {
        guard !NeverTouch.blocks(appAt: NSWorkspace.shared.urlForApplication(toOpen: url)) else { return false }
        return await MainActor.run { NSWorkspace.shared.open(url) }
    }

    func frontmostBundleID() async -> String? {
        await MainActor.run { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    }

    func fileExists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    func run(_ tool: String, _ arguments: [String], timeout: Double) async -> String? {
        // The way below holds one of the few shared threads while it waits, which is only all right for a moment.
        if timeout > 5 {
            let finished = await TaskRunner.execute(tool, arguments, in: "/", seconds: timeout)
            guard finished.status == 0, !finished.timedOut else { return nil }
            return finished.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return await Task.detached { () -> String? in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = arguments
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil, let data = Providers.output(of: p, out, within: timeout), p.terminationStatus == 0 else { return nil }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }

    func press(_ combo: String, layoutAware: Bool) async throws {
        if let why = NeverTouch.screenshotRefusal(combo) { throw GlideError(why) }
        let (code, flags) = try Keys.parse(combo, layout: layoutAware ? KeyboardLayout.current : nil)
        await post(code, flags)
    }

    static func postKey(_ code: CGKeyCode, _ flags: CGEventFlags) async {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags.union(Keys.hardwareFlags(for: code))
            event?.post(tap: .cghidEventTap)
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func spotlight(_ words: [String], limit: Int, within seconds: Double) async -> [String] {
        await withCheckedContinuation { (done: CheckedContinuation<[String], Never>) in
            // NSMetadataQuery delivers on the run loop it started on.
            DispatchQueue.main.async {
                let query = NSMetadataQuery()
                query.searchScopes = [NSMetadataQueryUserHomeScope]
                query.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: words.map {
                    NSPredicate(format: "%K CONTAINS[cd] %@ OR %K CONTAINS[cd] %@", NSMetadataItemDisplayNameKey, $0, NSMetadataItemFSNameKey, $0)
                })
                query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
                var observer: NSObjectProtocol?
                var finished = false
                let finish = {
                    guard !finished else { return }
                    finished = true
                    query.disableUpdates()
                    query.stop()
                    if let observer { NotificationCenter.default.removeObserver(observer) }
                    var paths: [String] = []
                    for i in 0..<query.resultCount where paths.count < limit {
                        guard let path = (query.result(at: i) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String,
                              !path.contains("/Library/"), !path.contains("/.")
                        else { continue }
                        paths.append(path)
                    }
                    done.resume(returning: paths)
                }
                observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main) { _ in finish() }
                // Whatever has been gathered by then is the answer.
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { finish() }
                if !query.start() { finish() }
            }
        }
    }
}
