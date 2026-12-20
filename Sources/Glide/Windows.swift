import AppKit
import ApplicationServices

// Window changes are asked for as a goal and reached by observing, acting and verifying.
// Everything above `MacWindow` is platform-neutral: another OS only has to implement `WindowDriver`.

enum WindowGoal: String, CaseIterable {
    case minimized, maximized, fullscreen, windowed, restored
}

protocol WindowDriver {
    func isMinimized() async -> Bool
    func isFullScreen() async -> Bool
    func isMaximized() async -> Bool
    func requestMinimized(_ on: Bool) async
    func requestFullScreen(_ on: Bool) async
    func requestMaximized() async
    func focus() async
    /// How long the platform needs after a state flips before it accepts the next change (animations).
    func transitionPause(leavingFullScreen: Bool) -> Double
}

enum WindowControl {
    static func reach(_ goal: WindowGoal, with window: WindowDriver) async throws {
        let notMinimized = { await !window.isMinimized() }
        let notFullScreen = { await !window.isFullScreen() }

        func unminimize() async throws {
            try await ensure("restore the window", notMinimized) { await window.requestMinimized(false) }
                .settle(window.transitionPause(leavingFullScreen: false))
        }
        func leaveFullScreen() async throws {
            try await ensure("leave full screen", notFullScreen) { await window.requestFullScreen(false) }
                .settle(window.transitionPause(leavingFullScreen: true))
        }

        switch goal {
        case .minimized:
            try await leaveFullScreen()
            try await ensure("minimise the window", { await window.isMinimized() }) { await window.requestMinimized(true) }
        case .restored:
            try await unminimize()
            try await leaveFullScreen()
            await window.focus()
        case .windowed:
            try await leaveFullScreen()
        case .fullscreen:
            try await unminimize()
            await window.focus()
            try await ensure("enter full screen", { await window.isFullScreen() }) { await window.requestFullScreen(true) }
                .settle(window.transitionPause(leavingFullScreen: false))
        case .maximized:
            try await unminimize()
            try await leaveFullScreen()
            await window.focus()
            try await ensure("make the window fill the screen", { await window.isMaximized() }) { await window.requestMaximized() }
        }
    }

    private struct Step {
        let acted: Bool
        func settle(_ seconds: Double) async throws {
            if acted { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        }
    }

    /// Does nothing if the state already holds. Otherwise asks, watches for the result, and asks again if it was swallowed.
    private static func ensure(_ what: String, _ holds: () async -> Bool, _ request: () async -> Void) async throws -> Step {
        if await holds() { return Step(acted: false) }
        for _ in 0..<3 {
            await request()
            for _ in 0..<10 {
                if await holds() { return Step(acted: true) }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        throw GlideError("tried three times to \(what) and the window did not change; this app may not allow it")
    }
}

// MARK: macOS

/// Uses Accessibility. Keyboard shortcuts are unreliable for this: cmd+M does nothing in full screen,
/// and "window 1" is often an invisible helper window.
struct MacWindow: WindowDriver {
    private let app: AXUIElement
    private let window: AXUIElement
    private let ownProcess: Bool
    private let pid: pid_t

    init(pid: pid_t, for goal: WindowGoal) throws {
        self.pid = pid
        ownProcess = pid == getpid()
        guard let app = AXAccess.application(pid, timeout: 3) else { throw GlideError("that window cannot be changed from here") }
        let all = Self.value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        // A minimised window can report itself as a dialog, so it counts regardless of subrole.
        let real = all.filter {
            Self.value($0, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole as String || Self.flag($0, kAXMinimizedAttribute)
        }
        let minimized = real.filter { Self.flag($0, kAXMinimizedAttribute) }
        let shown = real.filter { !Self.flag($0, kAXMinimizedAttribute) }
        var pick: AXUIElement?
        if goal == .restored { pick = minimized.first }
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] where pick == nil {
            if let w = Self.value(app, attribute) { pick = shown.first { CFEqual($0, w as CFTypeRef) } }
        }
        guard let window = pick ?? shown.first ?? minimized.first else {
            throw GlideError("that app has no window that can be changed")
        }
        self.app = app
        self.window = window
    }

    /// The window of `pid` that sits at `frame` (as the window list reports it), so one of several windows of an app can be raised.
    init(pid: pid_t, at frame: CGRect) throws {
        self.pid = pid
        ownProcess = pid == getpid()
        guard let app = AXAccess.application(pid, timeout: 3) else { throw GlideError("that window cannot be changed from here") }
        let all = Self.value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        guard let window = all.first(where: { Self.sameSpot(Self.rect(of: $0), frame) }) else {
            throw GlideError("could not find that window again; it may have moved")
        }
        self.app = app
        self.window = window
    }

    private static func sameSpot(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 8 && abs(a.minY - b.minY) < 8 && abs(a.width - b.width) < 8 && abs(a.height - b.height) < 8
    }

    private static func rect(of window: AXUIElement) -> CGRect {
        var origin = CGPoint.zero, size = CGSize.zero
        if let v = value(window, kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &origin) }
        if let v = value(window, kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgSize, &size) }
        return CGRect(origin: origin, size: size)
    }

    /// Accessibility calls on our own windows are answered on the calling thread, so for those it must be the main one.
    private func ax<T>(_ body: @escaping () -> T) async -> T {
        ownProcess ? await MainActor.run(body: body) : body()
    }

    func isMinimized() async -> Bool { await ax { Self.flag(window, kAXMinimizedAttribute) } }
    func isFullScreen() async -> Bool { await ax { Self.flag(window, "AXFullScreen") } }

    func isMaximized() async -> Bool {
        let now = await ax { frame() }, area = await screenArea()
        return abs(now.minX - area.minX) < 12 && abs(now.minY - area.minY) < 12
            && abs(now.width - area.width) < 24 && abs(now.height - area.height) < 24
    }

    func requestMinimized(_ on: Bool) async {
        _ = await ax { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, on ? kCFBooleanTrue : kCFBooleanFalse) }
    }

    func requestFullScreen(_ on: Bool) async {
        _ = await ax { AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse) }
    }

    func requestMaximized() async {
        let area = await screenArea()
        var origin = area.origin, size = area.size
        guard let position = AXValueCreate(.cgPoint, &origin), let extent = AXValueCreate(.cgSize, &size) else { return }
        await ax { [pid] in
            ElementReader.withEnhancedUIOff(pid: pid) {
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
                AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent)
            }
        }
    }

    func focus() async {
        await ax {
            AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
    }

    func transitionPause(leavingFullScreen: Bool) -> Double { leavingFullScreen ? 2.5 : 1 }

    private func frame() -> CGRect {
        var origin = CGPoint.zero, size = CGSize.zero
        if let v = Self.value(window, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &origin) }
        if let v = Self.value(window, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &size) }
        return CGRect(origin: origin, size: size)
    }

    /// The usable area of the screen most of the window is on, in Accessibility's top-left coordinates.
    private func screenArea() async -> CGRect {
        let current = await ax { frame() }
        return await MainActor.run {
            let primary = NSScreen.screens.first?.frame.height ?? 0
            let rects = NSScreen.screens.map { s in
                CGRect(x: s.visibleFrame.minX, y: primary - s.visibleFrame.maxY, width: s.visibleFrame.width, height: s.visibleFrame.height)
            }
            func overlap(_ r: CGRect) -> CGFloat {
                let i = r.intersection(current)
                return i.isNull ? 0 : i.width * i.height
            }
            return rects.max { overlap($0) < overlap($1) } ?? .zero
        }
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &out) == .success ? out : nil
    }

    private static func flag(_ element: AXUIElement, _ attribute: String) -> Bool {
        value(element, attribute) as? Bool ?? false
    }
}

// MARK: Test on real windows

/// `Glide --eval-windows` runs every goal on a real window of its own, with a decoy helper window in front.
@MainActor
func runWindowEval() async -> Bool {
    guard AXIsProcessTrusted() else {
        print("Accessibility is off for this process; run it through /Applications/Glide.app")
        return false
    }
    NSApp.setActivationPolicy(.regular)
    let window = NSWindow(contentRect: NSRect(x: 260, y: 260, width: 560, height: 380),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.title = "Glide window test"
    window.isReleasedWhenClosed = false
    window.collectionBehavior = [.fullScreenPrimary]
    let decoy = NSPanel(contentRect: NSRect(x: 300, y: 300, width: 180, height: 90),
                        styleMask: [.titled, .utilityWindow], backing: .buffered, defer: false)
    decoy.title = "helper"
    decoy.isFloatingPanel = true
    decoy.hidesOnDeactivate = false
    window.makeKeyAndOrderFront(nil)
    decoy.orderFrontRegardless()
    // macOS can refuse activation while the user is busy in another app; Accessibility is allowed to insist.
    for _ in 0..<15 {
        NSApp.activate(ignoringOtherApps: true)
        if let own = AXAccess.application(getpid(), timeout: 3) {
            AXUIElementSetAttributeValue(own, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        if NSApp.isActive, window.isOnActiveSpace { break }
    }
    guard NSApp.isActive, window.isOnActiveSpace else {
        print("could not bring the test window to the front; run this again when no full-screen app is in use")
        return false
    }

    func isFull() -> Bool { window.styleMask.contains(.fullScreen) }
    func isFilled() -> Bool {
        guard let area = window.screen?.visibleFrame else { return false }
        return abs(window.frame.width - area.width) < 30 && abs(window.frame.height - area.height) < 30
    }
    func shrink() { window.setFrame(NSRect(x: 260, y: 260, width: 560, height: 380), display: true) }

    let steps: [(String, WindowGoal, () -> Void, () -> Bool)] = [
        ("minimise a normal window", .minimized, {}, { window.isMiniaturized }),
        ("minimise when already minimised", .minimized, {}, { window.isMiniaturized }),
        ("restore a minimised window", .restored, {}, { !window.isMiniaturized }),
        ("maximise a normal window", .maximized, shrink, { isFilled() && !isFull() }),
        ("enter full screen", .fullscreen, shrink, { isFull() }),
        ("minimise from full screen", .minimized, {}, { window.isMiniaturized && !isFull() }),
        ("enter full screen from minimised", .fullscreen, {}, { isFull() && !window.isMiniaturized }),
        ("exit full screen", .windowed, {}, { !isFull() }),
        ("enter full screen again", .fullscreen, {}, { isFull() }),
        ("maximise from full screen", .maximized, {}, { !isFull() && isFilled() }),
        ("minimise a maximised window", .minimized, {}, { window.isMiniaturized }),
        ("maximise from minimised", .maximized, {}, { !window.isMiniaturized && isFilled() }),
    ]
    var passed = 0
    let pid = getpid()
    for (name, goal, prepare, check) in steps {
        prepare()
        try? await Task.sleep(nanoseconds: 500_000_000)
        let begin = Date()
        var problem = ""
        do {
            let driver = try MacWindow(pid: pid, for: goal)
            try await WindowControl.reach(goal, with: driver)
        } catch {
            problem = "  (\(error.localizedDescription))"
        }
        var ok = false
        for _ in 0..<15 {
            ok = check()
            if ok { break }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        if ok { passed += 1 }
        print(String(format: "%@  %5.1fs  %@%@", ok ? "PASS" : "FAIL", Date().timeIntervalSince(begin), name, problem))
        fflush(stdout)
    }
    window.close()
    decoy.close()

    let dragged = await dragRealDivider()
    if dragged { passed += 1 }
    print("\(dragged ? "PASS" : "FAIL")          drag a real split-view border to resize a panel")

    // Only the guard is exercised; no key is ever sent.
    let desktop = MacDesktop()
    desktop.noteWindowChange(.minimized)
    var blocked = false
    do { try await desktop.requireFocus() } catch {
        blocked = error.localizedDescription.contains("just minimised")
    }
    if blocked { passed += 1 }
    print("\(blocked ? "PASS" : "FAIL")          typing is blocked right after a minimise")
    print("\n\(passed)/\(steps.count + 2) passed")
    return passed == steps.count + 2
}

@MainActor
private func dragRealDivider() async -> Bool {
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }),
          let primary = NSScreen.screens.first
    else { return false }
    let area = screen.visibleFrame
    let window = NSWindow(contentRect: NSRect(x: area.midX - 300, y: area.midY - 250, width: 600, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "Glide drag test"
    window.isReleasedWhenClosed = false
    window.level = .floating
    let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 600, height: 500))
    split.isVertical = false
    split.dividerStyle = .paneSplitter
    let top = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 340))
    let bottom = NSView(frame: NSRect(x: 0, y: 350, width: 600, height: 150))
    split.addArrangedSubview(top)
    split.addArrangedSubview(bottom)
    window.contentView = split
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    split.setPosition(340, ofDividerAt: 0)
    defer { window.close() }
    try? await Task.sleep(nanoseconds: 1_200_000_000)

    // A split view's y grows downward; the divider starts at the first pane's height.
    let before = top.frame.height
    let inSplit = NSPoint(x: 300, y: before + split.dividerThickness / 2)
    let onScreen = window.convertPoint(toScreen: split.convert(inSplit, to: nil))
    guard NSWindow.windowNumber(at: onScreen, belowWindowWithWindowNumber: 0) == window.windowNumber else {
        print("      the test window was not on top, so nothing was dragged")
        return false
    }
    let desktop = MacDesktop()
    defer { desktop.stop() }
    do {
        try await desktop.start()
        guard let map = desktop.screenRect(x: 0, y: 0, width: 1, height: 1) else { return false }
        let scale = 1 / map.width
        let x = (onScreen.x - map.minX) * scale
        let y = (primary.frame.height - onScreen.y - map.minY) * scale
        try await Task.detached {
            try await desktop.perform(.drag(x: x, y: y, toX: x, toY: y - 180 * scale))
        }.value
    } catch {
        print("      \(error.localizedDescription)")
        return false
    }
    try? await Task.sleep(nanoseconds: 500_000_000)
    let moved = before - top.frame.height
    if abs(moved - 180) >= 25 { print("      asked for 180 points, the border moved \(Int(moved))") }
    return abs(moved - 180) < 25
}
