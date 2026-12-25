import AppKit
import ScreenCaptureKit

/// Mark an area: a dim layer over one display where the user drags a box, or clicks a window, and the picture of what
/// is under it. A window also brings its text, including what is scrolled out of sight.
/// It can never trap the Mac: Esc, a right click, a minute without a box, a Space or display change, or another
/// app coming forward all close it.
@MainActor
final class AreaPicker {
    struct Picked {
        let image: CGImage
        /// Global screen points, top-left origin.
        let rect: CGRect
        /// Set when a whole window was chosen.
        var window: WindowPick?
        /// What the window says, when it could be read. Screen content, not the user's words.
        var text: String?
    }

    /// One window on screen, as the window server lists it.
    struct WindowPick: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let app: String
        let title: String
        /// Global screen points, top-left origin.
        let bounds: CGRect

        /// For the attachment, e.g. "Budget.xlsx".
        var name: String { title.isEmpty ? app : title }
    }

    static let timeout: TimeInterval = 60
    private var panel: NSPanel?
    private var observers: [NSObjectProtocol] = []
    private var escape: [Any] = []
    private var timer: Timer?
    private var done: ((Picked) -> Void)?
    var problem: (String) -> Void = { _ in }
    /// Runs once each time the layer goes away, picked or not.
    var closed: () -> Void = {}

    var isOpen: Bool { panel != nil }

    nonisolated init() {}

    func start(_ done: @escaping (Picked) -> Void) {
        guard panel == nil else { return }
        guard CGPreflightScreenCaptureAccess() else {
            return problem("Glide needs Screen Recording to mark an area. Turn it on in Glide's Settings > Permissions.")
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { return problem("Glide could not find the display under the pointer. Move the pointer and try again.") }
        guard Self.displays().first(where: { $0.info.id == id })?.allowed == true else {
            return problem("Glide is switched off for this display. Move the pointer to another one, or turn it on in Settings > Displays.")
        }
        self.done = done
        let p = AreaPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        // Opened by the hotkey while another app is in front, so it must not hide with Glide inactive.
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let view = AreaView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.onCancel = { [weak self] in self?.close() }
        view.onPick = { [weak self] r in self?.picked(r, on: screen.frame, display: id) }
        // Read once for the highlight: the layer covers the screen, so windows hardly move under it. A click looks again.
        let windows = NeverTouch.windows() ?? []
        view.windowAt = { p in
            let primary = Self.primaryHeight(screen.frame)
            guard let found = Self.window(at: Self.globalPoint(p, screenFrame: screen.frame, primaryHeight: primary), in: windows) else { return nil }
            return Self.localRect(found.bounds, screenFrame: screen.frame, primaryHeight: primary)
        }
        view.onClick = { [weak self] p in self?.clicked(p, on: screen.frame) }
        p.contentView = view
        p.setFrame(screen.frame, display: true)
        panel = p
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(view)

        timer = Timer.scheduledTimer(withTimeInterval: Self.timeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        let center = NSWorkspace.shared.notificationCenter
        let closeNow: (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
        observers = [
            center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: closeNow),
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main, using: closeNow),
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: closeNow),
        ]
        // The panel can lose key status to another app, or to another window of Glide's; Esc must still work.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.close() }
        }) { escape.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { self?.close() }
            return nil
        }) { escape.append(local) }
    }

    func close() {
        guard panel != nil else { return }
        timer?.invalidate()
        timer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        observers = []
        escape.forEach(NSEvent.removeMonitor)
        escape = []
        panel?.orderOut(nil)
        panel = nil
        done = nil
        let after = closed
        closed = {}
        after()
    }

    /// `r` is in the panel's coordinates (bottom-left origin) on a screen whose frame is `screenFrame`.
    private func picked(_ r: NSRect, on screenFrame: NSRect, display: CGDirectDisplayID) {
        guard let done else { return }
        close()
        let rect = Self.globalRect(r, screenFrame: screenFrame, primaryHeight: Self.primaryHeight(screenFrame))
        Task { @MainActor in
            do {
                done(Picked(image: try await Self.capture(display: display, rect: rect), rect: rect))
            } catch {
                captureFailed(error)
            }
        }
    }

    /// A click that lands on no window is most likely a slip; the layer stays for another try.
    private func clicked(_ p: NSPoint, on screenFrame: NSRect) {
        let point = Self.globalPoint(p, screenFrame: screenFrame, primaryHeight: Self.primaryHeight(screenFrame))
        guard let done, let window = Self.window(at: point, in: NeverTouch.windows() ?? []) else { return }
        close()
        add(window, done)
    }

    /// The front window of an app, without the layer: for "Add this window" in Chat.
    func addFrontWindow(of pid: pid_t, _ done: @escaping (Picked) -> Void) {
        guard CGPreflightScreenCaptureAccess() else {
            return problem("Glide needs Screen Recording to add a window. Turn it on in Glide's Settings > Permissions.")
        }
        guard let window = Self.frontWindow(of: pid, in: NeverTouch.windows() ?? []) else {
            return problem("That app has no open window to add.")
        }
        add(window, done)
    }

    private func add(_ window: WindowPick, _ done: @escaping (Picked) -> Void) {
        let bundle = NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier
        if let why = Self.refusal(bundle: bundle, bounds: window.bounds, displays: Self.displays().map { ($0.info.bounds, $0.allowed) }) {
            return problem(why)
        }
        Task { @MainActor in
            do {
                let image = try await Self.capture(window)
                // The picture alone is still useful when the app does not answer in time.
                let text = try? await within(3, "The window's text could not be read in time.") {
                    await Task.detached(priority: .userInitiated) { WindowText.read(window) }.value
                }
                done(Picked(image: image, rect: window.bounds, window: window, text: text))
            } catch {
                captureFailed(error)
            }
        }
    }

    /// macOS describes its own screen capture errors in technical words.
    private func captureFailed(_ error: Error) {
        problem((error as? GlideError)?.message
            ?? "macOS did not give Glide the picture. Try again, and check that Screen Recording is on in Settings > Permissions.")
    }

    /// Why a window may not be added, or nil. `displays`: the bounds of each one, and whether Glide may use it.
    nonisolated static func refusal(bundle: String?, bounds: CGRect, displays: [(bounds: CGRect, allowed: Bool)], list: [String: String] = NeverTouch.apps) -> String? {
        if NeverTouch.blocks(bundle: bundle, in: list) {
            return "\(NeverTouch.name(of: bundle, in: list)) is on your Never touch list, so it was not added."
        }
        if displays.contains(where: { !$0.allowed && $0.bounds.intersects(bounds) }) {
            return "That window is on a display Glide is switched off for. Move it, or turn the display on in Settings > Displays."
        }
        return nil
    }

    private static func displays() -> [GlideScreen] {
        Displays.arrange(NSScreen.screens.compactMap { s in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { Displays.info($0, name: s.localizedName) }
        }, .saved)
    }

    private nonisolated static func pick(_ info: [String: Any], own: pid_t) -> WindowPick? {
        guard info[kCGWindowLayer as String] as? Int ?? 0 == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let id = info[kCGWindowNumber as String] as? CGWindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != own,
              let dict = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dict), bounds.width >= 60, bounds.height >= 60
        else { return nil }
        return WindowPick(id: id, pid: pid, app: info[kCGWindowOwnerName as String] as? String ?? "Window",
                          title: info[kCGWindowName as String] as? String ?? "", bounds: bounds)
    }

    /// The front ordinary window at `p` (global points, top-left origin). `windows` is front to back.
    nonisolated static func window(at p: CGPoint, in windows: NeverTouch.Windows, own: pid_t = getpid()) -> WindowPick? {
        windows.lazy.compactMap { pick($0, own: own) }.first { $0.bounds.contains(p) }
    }

    nonisolated static func frontWindow(of pid: pid_t, in windows: NeverTouch.Windows, own: pid_t = getpid()) -> WindowPick? {
        windows.lazy.compactMap { pick($0, own: own) }.first { $0.pid == pid }
    }

    private static func primaryHeight(_ screenFrame: NSRect) -> CGFloat { NSScreen.screens.first?.frame.maxY ?? screenFrame.maxY }

    nonisolated static func globalPoint(_ p: NSPoint, screenFrame: NSRect, primaryHeight: CGFloat) -> CGPoint {
        globalRect(NSRect(origin: p, size: .zero), screenFrame: screenFrame, primaryHeight: primaryHeight).origin
    }

    /// The other way round from `globalRect`.
    nonisolated static func localRect(_ r: CGRect, screenFrame: NSRect, primaryHeight: CGFloat) -> NSRect {
        NSRect(x: r.minX - screenFrame.minX, y: primaryHeight - r.maxY - screenFrame.minY, width: r.width, height: r.height)
    }

    private static func capture(_ window: WindowPick) async throws -> CGImage {
        try await within(5, "Glide could not take the picture of that window. Try again.") {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let found = content.windows.first(where: { $0.windowID == window.id && $0.owningApplication?.processID == window.pid }) else {
                throw GlideError("That window is no longer open.")
            }
            guard !NeverTouch.blocks(bundle: found.owningApplication?.bundleIdentifier) else {
                throw GlideError("That app is on your Never touch list, so it was not added.")
            }
            let filter = SCContentFilter(desktopIndependentWindow: found)
            let config = SCStreamConfiguration()
            let scale = Double(filter.pointPixelScale)
            config.width = max(1, Int(filter.contentRect.width * scale))
            config.height = max(1, Int(filter.contentRect.height * scale))
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }

    /// Cocoa's bottom-left screen coordinates to the top-left ones Core Graphics and the rest of Glide use.
    nonisolated static func globalRect(_ r: NSRect, screenFrame: NSRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: screenFrame.minX + r.minX, y: primaryHeight - (screenFrame.minY + r.maxY), width: r.width, height: r.height)
    }

    /// Only the marked area is captured, with Glide's own windows and the never-touch apps left out.
    private static func capture(display id: CGDirectDisplayID, rect: CGRect) async throws -> CGImage {
        try await within(5, "Glide could not take the picture of that area. Try again.") {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == id }) else { throw GlideError("That display is no longer connected.") }
            let own = content.applications.filter { $0.processID == getpid() }
            let untouchable = content.applications.filter { NeverTouch.blocks(bundle: $0.bundleIdentifier) }
            guard let shown = NeverTouch.shown(), shown.isSubset(of: Set(untouchable.map(\.processID))) else {
                throw GlideError("An app you told Glide never to touch is on screen and could not be left out, so no picture was taken.")
            }
            let filter = SCContentFilter(display: display, excludingApplications: own + untouchable, exceptingWindows: [])
            let bounds = CGDisplayBounds(id)
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(x: rect.minX - bounds.minX, y: rect.minY - bounds.minY, width: rect.width, height: rect.height)
            let scale = Double(filter.pointPixelScale)
            config.width = max(1, Int(rect.width * scale))
            config.height = max(1, Int(rect.height * scale))
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }
}

/// The words in a window, read through Accessibility: also those scrolled out of sight, which a picture cannot show.
enum WindowText {
    static let maxNodes = 2_000
    static let maxCharacters = 20_000
    static let time: TimeInterval = 1.5
    private static let timeout: Float = 0.25

    struct Item<Node> {
        var role: String
        var subrole: String
        /// Asked for only when they are needed: each is a question to the other app.
        var value: () -> String?
        var children: () -> [Node]
    }

    /// The text areas and labels under `root` in reading order, up to the limits. Nothing in a password field is read,
    /// and neither is an element that does not say what it is (`read` gives nil).
    static func collect<Node>(from root: Node, maxNodes: Int = maxNodes, maxCharacters: Int = maxCharacters,
                              inTime: () -> Bool, read: (Node) -> Item<Node>?) -> String {
        var waiting = [root], seen = 0, text = ""
        while let node = waiting.popLast(), seen < maxNodes, text.count < maxCharacters, inTime() {
            seen += 1
            guard let item = read(node), ![item.role, item.subrole].contains(kAXSecureTextFieldSubrole as String) else { continue }
            if [kAXTextAreaRole, kAXStaticTextRole].contains(item.role),
               let said = item.value()?.trimmingCharacters(in: .whitespacesAndNewlines), !said.isEmpty {
                text += (text.isEmpty ? "" : "\n") + said.prefix(maxCharacters)
                continue
            }
            waiting += item.children().prefix(maxNodes).reversed()
        }
        return String(text.prefix(maxCharacters))
    }

    /// Nil when the app does not say, or when it is not clear which of its windows is meant. Not for the main thread.
    static func read(_ pick: AreaPicker.WindowPick) -> String? {
        guard pick.pid != getpid(), !NeverTouch.blocks(pid: pick.pid), let app = AXAccess.application(pick.pid, timeout: timeout) else { return nil }
        let until = ProcessInfo.processInfo.systemUptime + time
        let windows = attribute(app, kAXWindowsAttribute).1 as? [AXUIElement] ?? []
        let same = windows.prefix(50).filter { frame(of: $0).map { near($0, pick.bounds) } ?? false }
        let titled = same.filter { attribute($0, kAXTitleAttribute).1 as? String == pick.title }
        guard let window = titled.first ?? (same.count == 1 ? same.first : nil) else { return nil }
        let text = collect(from: window, inTime: { ProcessInfo.processInfo.systemUptime < until }) { node -> Item<AXUIElement>? in
            guard let role = attribute(node, kAXRoleAttribute).1 as? String else { return nil }
            let (result, subrole) = attribute(node, kAXSubroleAttribute)
            guard [.success, .noValue, .attributeUnsupported].contains(result) else { return nil }
            return Item(role: role, subrole: subrole as? String ?? "", value: { attribute(node, kAXValueAttribute).1 as? String },
                        children: { attribute(node, kAXChildrenAttribute).1 as? [AXUIElement] ?? [] })
        }
        return text.isEmpty ? nil : text
    }

    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 && abs(a.width - b.width) <= 3 && abs(a.height - b.height) <= 3
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
        // The timeout belongs to each element object, not to its app.
        AXUIElementSetMessagingTimeout(element, timeout)
        var out: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &out)
        return (result, out)
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard let p = attribute(element, kAXPositionAttribute).1, CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(element, kAXSizeAttribute).1, CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(p, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeDowncast(s, to: AXValue.self), .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }
}

/// The result of `work`, or `message` as an error once `seconds` pass; work that never answers is left behind.
func within<T>(_ seconds: Double, _ message: String, _ work: @escaping () async throws -> T) async throws -> T {
    let once = Once()
    return try await withCheckedThrowingContinuation { c in
        let task = Task {
            do {
                let value = try await work()
                if once.claim() { c.resume(returning: value) }
            } catch {
                if once.claim() { c.resume(throwing: error) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            guard once.claim() else { return }
            task.cancel()
            c.resume(throwing: GlideError(message))
        }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func claim() -> Bool { lock.withLock { defer { used = true }; return !used } }
}

private final class AreaPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class AreaView: NSView {
    var onPick: (NSRect) -> Void = { _ in }
    var onCancel: () -> Void = {}
    /// A click without a box: the window under it is meant.
    var onClick: (NSPoint) -> Void = { _ in }
    var windowAt: (NSPoint) -> NSRect? = { _ in nil }
    private var start: NSPoint?
    var box: NSRect?
    /// The window under the pointer, shown clear so a click has an answer before it is made.
    private var hovered: NSRect?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { hover(windowAt(convert(event.locationInWindow, from: nil))?.intersection(bounds)) }
    override func mouseExited(with event: NSEvent) { hover(nil) }

    private func hover(_ window: NSRect?) {
        guard window != hovered else { return }
        hovered = window
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel() } else { super.keyDown(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) { onCancel() }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        box = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = convert(event.locationInWindow, from: nil)
        box = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y)).intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { start = nil }
        guard let box, box.width >= 8, box.height >= 8 else {
            // A long thin drag is a slip, not a click.
            let wasClick = max(box?.width ?? 0, box?.height ?? 0) < 8
            self.box = nil
            needsDisplay = true
            if wasClick, let start { onClick(start) }
            return
        }
        onPick(box)
    }

    override func draw(_ dirtyRect: NSRect) {
        // The dim goes around the box, never over it, so the marked area shows as it is.
        let dim = NSBezierPath(rect: bounds)
        let clear = box ?? hovered
        if let clear { dim.append(NSBezierPath(rect: clear)) }
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.38).setFill()
        dim.fill()
        if let clear {
            NSColor.white.setStroke()
            let outline = NSBezierPath(rect: clear.insetBy(dx: -1, dy: -1))
            outline.lineWidth = 2
            outline.stroke()
        }
        drawHint()
    }

    private func drawHint() {
        let text = box == nil ? "Drag over what you mean, or click a window. Esc cancels." : "Let go to add this area to the chat. Esc cancels."
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attributes)
        let pill = NSRect(x: bounds.midX - size.width / 2 - 16, y: bounds.maxY - 90, width: size.width + 32, height: size.height + 16)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        (text as NSString).draw(at: NSPoint(x: pill.minX + 16, y: pill.minY + 8), withAttributes: attributes)
    }
}
