import AppKit
import ApplicationServices

/// Glide's own pointer: an overlay that shows where Glide is working. It is only drawing and never takes input.
@MainActor
final class GlidePointer {
    /// Room for the chip on either side of the tip.
    private static let size = NSSize(width: 600, height: 120)
    /// Where the arrow's tip sits inside the window, measured from its bottom-left corner.
    private static let tip = NSPoint(x: 300, y: 72)

    private var window: NSPanel?
    private let arrow = CALayer()
    private let chip = CALayer()
    private let label = CATextLayer()
    private var visible = false
    private var generation = 0

    /// Moves to a point in global screen coordinates (top-left origin) and returns once it has arrived.
    func move(to point: CGPoint) async {
        let origin = Self.origin(for: point)
        let w = appear(at: origin)
        let distance = hypot(w.frame.minX - origin.x, w.frame.minY - origin.y)
        guard distance > 2 else { return }
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : min(0.22, 0.10 + Double(distance) / 9000)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.05, 0.15, 1)
            w.animator().setFrame(NSRect(origin: origin, size: Self.size), display: true)
        }, completionHandler: nil)
        try? await Task.sleep(nanoseconds: UInt64(duration * 1e9))
        placeChip(width: chip.frame.width, windowAt: origin)
    }

    /// Where the chip goes, relative to the tip: right of and below it, or the other side where `screen` ends.
    static func chipOffset(width: CGFloat, tip: NSPoint, screen: NSRect?) -> CGPoint {
        guard let screen else { return CGPoint(x: 9, y: -37) }
        return CGPoint(x: tip.x + 9 + width > screen.maxX ? -9 - width : 9, y: tip.y - 37 < screen.minY ? 8 : -37)
    }

    private func placeChip(width: CGFloat, windowAt origin: NSPoint) {
        guard width > 0 else { return }
        let tip = NSPoint(x: origin.x + Self.tip.x, y: origin.y + Self.tip.y)
        let screen = NSScreen.screens.first { $0.frame.contains(tip) } ?? window?.screen
        let offset = Self.chipOffset(width: width, tip: tip, screen: screen?.frame)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chip.frame = CGRect(x: Self.tip.x + offset.x, y: Self.tip.y + offset.y, width: width, height: 24)
        CATransaction.commit()
    }

    func ripple() {
        guard let root = window?.contentView?.layer else { return }
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -13, y: -13, width: 26, height: 26), transform: nil)
        ring.position = Self.tip
        ring.fillColor = Self.light.withAlphaComponent(0.25).cgColor
        ring.strokeColor = Self.light.cgColor
        ring.lineWidth = 1.5
        ring.opacity = 0
        root.insertSublayer(ring, below: arrow)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.25
        grow.toValue = 1.15
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.95
        fade.toValue = 0
        let both = CAAnimationGroup()
        both.animations = [grow, fade]
        both.duration = 0.5
        both.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(both, forKey: "ripple")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { ring.removeFromSuperlayer() }

        let press = CAKeyframeAnimation(keyPath: "transform.scale")
        press.values = [1, 0.82, 1]
        press.duration = 0.22
        arrow.add(press, forKey: "press")
    }

    /// What Glide is doing right now, shown next to the pointer. Appears by the real cursor if the pointer is not up yet.
    func say(_ text: String) {
        if !visible {
            let mouse = NSEvent.mouseLocation
            _ = appear(at: NSPoint(x: mouse.x + 36 - Self.tip.x, y: mouse.y - 36 - Self.tip.y))
        }
        let short = text.count > 34 ? String(text.prefix(33)) + "…" : text
        let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let width = ceil((short as NSString).size(withAttributes: [.font: font]).width) + 20
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Sharp on the screen the pointer is on, Retina or not.
        label.contentsScale = window?.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        label.string = NSAttributedString(string: short, attributes: [.font: font, .foregroundColor: NSColor.white])
        placeChip(width: width, windowAt: window?.frame.origin ?? .zero)
        label.frame = CGRect(x: 10, y: 4, width: width - 20, height: 15)
        CATransaction.commit()
    }

    func hide() {
        guard visible, let w = window else { return }
        visible = false
        generation += 1
        let mine = generation
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.3
            w.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                if self.generation == mine { w.orderOut(nil) }
            }
        })
    }

    private static var light: NSColor { Theme.current.light }
    private static var deep: NSColor { Theme.current.deep }

    private static func origin(for point: CGPoint) -> NSPoint {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return NSPoint(x: point.x - tip.x, y: height - point.y - tip.y)
    }

    private func appear(at origin: NSPoint) -> NSPanel {
        let w = window ?? build()
        if !visible {
            visible = true
            generation += 1
            w.setFrameOrigin(origin)
            // The theme may have changed since the last show.
            Self.recolor(arrow: arrow, chip: chip)
            w.alphaValue = 0
            w.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                w.animator().alphaValue = 1
            }
        }
        return w
    }

    private func build() -> NSPanel {
        let w = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.level = .screenSaver
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: NSRect(origin: .zero, size: Self.size))
        view.wantsLayer = true
        Self.decorate(view.layer!, arrow: arrow, chip: chip, label: label)
        w.contentView = view
        window = w
        return w
    }

    static func decorate(_ root: CALayer, arrow: CALayer, chip: CALayer, label: CATextLayer) {
        let s: CGFloat = 1.0
        // Soft arrowhead without a tail, with rounded corners.
        let p = [(0.0, 0.0), (5.6, -18.5), (9.0, -9.0), (18.5, -5.6)].map { CGPoint(x: $0.0 * s + 3, y: $0.1 * s + 37) }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: (p[3].x + p[0].x) / 2, y: (p[3].y + p[0].y) / 2))
        for (i, radius) in [1.6, 2.4, 1.4, 2.4].enumerated() {
            path.addArc(tangent1End: p[i], tangent2End: p[(i + 1) % 4], radius: radius)
        }
        path.closeSubpath()
        arrow.bounds = CGRect(x: 0, y: 0, width: 28, height: 40)
        arrow.anchorPoint = CGPoint(x: 3.0 / 28, y: 37.0 / 40)
        arrow.position = tip
        let fill = CAGradientLayer()
        fill.frame = arrow.bounds
        fill.startPoint = CGPoint(x: 0, y: 1)
        fill.endPoint = CGPoint(x: 0.7, y: 0)
        let mask = CAShapeLayer()
        mask.path = path
        fill.mask = mask
        let outline = CAShapeLayer()
        outline.path = path
        outline.fillColor = nil
        outline.strokeColor = NSColor.white.cgColor
        outline.lineWidth = 1.4
        outline.lineJoin = .round
        arrow.addSublayer(fill)
        arrow.addSublayer(outline)
        arrow.shadowOpacity = 0.35
        arrow.shadowRadius = 3
        arrow.shadowOffset = CGSize(width: 0, height: -1)
        root.addSublayer(arrow)

        recolor(arrow: arrow, chip: chip)
        chip.cornerRadius = 12
        chip.borderWidth = 1
        chip.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        label.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        chip.addSublayer(label)
        root.addSublayer(chip)
    }

    /// Theme colours for the arrow and the chip.
    static func recolor(arrow: CALayer, chip: CALayer) {
        (arrow.sublayers?.first as? CAGradientLayer)?.colors = [light.cgColor, deep.cgColor]
        // Graphite's tip is almost white, so on a white page a white outline would hide where it points.
        (arrow.sublayers?.last as? CAShapeLayer)?.strokeColor = (Theme.current.accent == nil ? NSColor(white: 0.15, alpha: 1) : .white).cgColor
        arrow.shadowColor = deep.cgColor
        chip.backgroundColor = (deep.blended(withFraction: 0.3, of: .black) ?? deep).withAlphaComponent(0.94).cgColor
    }
}

/// Waits for the user to click one spot themselves, while Glide shows them where it is.
@MainActor
final class ClickWatch {
    enum End { case clicked, moved, timedOut, cancelled }

    /// How far outside the marked box a click still counts.
    nonisolated static let slack: CGFloat = 8

    private var done: CheckedContinuation<End, Never>?
    private var monitor: Any?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var timer: Timer?
    private var target = CGRect.null
    private let apps: NotificationCenter
    private let system: NotificationCenter

    init(apps: NotificationCenter = NSWorkspace.shared.notificationCenter, system: NotificationCenter = DistributedNotificationCenter.default()) {
        self.apps = apps
        self.system = system
    }

    var isWatching: Bool { done != nil || monitor != nil || timer != nil || !observers.isEmpty }

    /// `target` is in global points (top-left origin). Ends on a click there, another app, a locked screen, the time or a stop.
    func wait(for target: CGRect, seconds: Double) async -> End {
        self.target = target
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                done = c
                begin(seconds)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.cancelled) }
        }
    }

    private func begin(_ seconds: Double) {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let point = event.cgEvent?.location else { return }
            MainActor.assumeIsolated { self?.clicked(at: point) }
        }
        // The click itself can bring its app forward, so it gets a moment to be seen first.
        observe(apps, NSWorkspace.didActivateApplicationNotification, after: 0.3)
        observe(apps, NSWorkspace.sessionDidResignActiveNotification, after: 0)
        observe(system, Notification.Name("com.apple.screenIsLocked"), after: 0)
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(.timedOut) }
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, after delay: Double) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { self?.finish(.moved) } }
        }))
    }

    func clicked(at point: CGPoint) {
        if target.insetBy(dx: -Self.slack, dy: -Self.slack).contains(point) { finish(.clicked) }
    }

    /// The first end counts; everything that was watching stops with it.
    func finish(_ end: End) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach { $0.center.removeObserver($0.token) }
        observers = []
        timer?.invalidate()
        timer = nil
        done?.resume(returning: end)
        done = nil
    }
}

/// Presses the control under a point through Accessibility, which needs no mouse at all.
enum SilentPress {
    private static let roles: Set<String> = ["AXButton", "AXLink", "AXCheckBox", "AXRadioButton"]

    static func press(at point: CGPoint) -> Bool {
        guard let pid = owner(of: point) else { return false }
        guard let app = AXAccess.application(pid, timeout: 0.6) else { return false }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success else { return false }
        var element = hit
        for _ in 0..<4 {
            guard let e = element else { return false }
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role)
            var actions: CFArray?
            AXUIElementCopyActionNames(e, &actions)
            if let role = role as? String, roles.contains(role),
               (actions as? [String])?.contains(kAXPressAction) == true {
                // A real click brings its app forward, so this does too.
                AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                return took(AXUIElementPerformAction(e, kAXPressAction as CFString))
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &parent) == .success,
                  let p = parent, CFGetTypeID(p) == AXUIElementGetTypeID()
            else { return false }
            element = (p as! AXUIElement)
        }
        return false
    }

    /// False only where the answer proves that nothing ran. Apps also answer with an error, or too late, for a press
    /// they did act on, and pressing again would then undo it or do it twice.
    static func delivered(_ result: AXError) -> Bool {
        ![.actionUnsupported, .notImplemented, .illegalArgument, .invalidUIElement, .apiDisabled].contains(result)
    }

    /// `delivered`, and it notes a press the app never said it took, so that it is not reported as done unchecked.
    static func took(_ result: AXError) -> Bool {
        let delivered = delivered(result)
        if delivered, result != .success { ActionOption.doubt?.raised = true }
        return delivered
    }

    /// The app owning the ordinary window at a point, or nil when a menu, popover or system surface is on top.
    static func owner(of point: CGPoint) -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.contains(point),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            if layer == 0 { return pid }
            let name = info[kCGWindowOwnerName as String] as? String ?? ""
            guard PassThroughWindow.isOne(owner: pid, name: name) else { return nil }
        }
        return nil
    }
}
