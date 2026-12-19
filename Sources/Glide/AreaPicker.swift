import AppKit
import ScreenCaptureKit

/// Mark an area: a dim layer over one display where the user drags a box, and the picture of what is under it.
/// It can never trap the Mac: Esc, a right click, a minute without a box, a Space or display change, or another
/// app coming forward all close it.
@MainActor
final class AreaPicker {
    struct Picked {
        let image: CGImage
        /// Global screen points, top-left origin.
        let rect: CGRect
    }

    static let timeout: TimeInterval = 60
    private var panel: NSPanel?
    private var observers: [NSObjectProtocol] = []
    private var escape: Any?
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
        else { return }
        let infos = NSScreen.screens.compactMap { s in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { Displays.info($0, name: s.localizedName) }
        }
        guard Displays.arrange(infos, .saved).first(where: { $0.info.id == id })?.allowed == true else {
            return problem("Glide is switched off for this display. Move the pointer to another one, or turn it on in Settings.")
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
        // The panel can lose key status to another app; Esc must still work.
        escape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        guard panel != nil else { return }
        timer?.invalidate()
        timer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        observers = []
        if let escape { NSEvent.removeMonitor(escape) }
        escape = nil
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
        let rect = Self.globalRect(r, screenFrame: screenFrame, primaryHeight: NSScreen.screens.first?.frame.maxY ?? screenFrame.maxY)
        Task { @MainActor in
            do {
                done(Picked(image: try await Self.capture(display: display, rect: rect), rect: rect))
            } catch {
                problem(error.localizedDescription)
            }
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
    private var start: NSPoint?
    var box: NSRect?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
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
        // A click without a real box is most likely a slip; the layer stays for another try.
        guard let box, box.width >= 8, box.height >= 8 else {
            self.box = nil
            needsDisplay = true
            return
        }
        onPick(box)
    }

    override func draw(_ dirtyRect: NSRect) {
        // The dim goes around the box, never over it, so the marked area shows as it is.
        let dim = NSBezierPath(rect: bounds)
        if let box { dim.append(NSBezierPath(rect: box)) }
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.38).setFill()
        dim.fill()
        if let box {
            NSColor.white.setStroke()
            let outline = NSBezierPath(rect: box.insetBy(dx: -1, dy: -1))
            outline.lineWidth = 2
            outline.stroke()
        }
        drawHint()
    }

    private func drawHint() {
        let text = box == nil ? "Drag over the part of the screen you mean. Esc cancels." : "Let go to add this area to the chat."
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attributes)
        let pill = NSRect(x: bounds.midX - size.width / 2 - 16, y: bounds.maxY - 90, width: size.width + 32, height: size.height + 16)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        (text as NSString).draw(at: NSPoint(x: pill.minX + 16, y: pill.minY + 8), withAttributes: attributes)
    }
}
