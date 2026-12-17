import AppKit
import ApplicationServices

/// Glide's own pointer: an overlay that shows where Glide is working. It is only drawing and never takes input.
@MainActor
final class GlidePointer {
    private static let size = NSSize(width: 300, height: 120)
    /// Where the arrow's tip sits inside the window, measured from its bottom-left corner.
    private static let tip = NSPoint(x: 48, y: 72)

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
        chip.frame = CGRect(x: Self.tip.x + 9, y: Self.tip.y - 37, width: width, height: 24)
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
        arrow.shadowColor = deep.cgColor
        chip.backgroundColor = (deep.blended(withFraction: 0.3, of: .black) ?? deep).withAlphaComponent(0.94).cgColor
    }
}

/// Presses the control under a point through Accessibility, which needs no mouse at all.
enum SilentPress {
    private static let roles: Set<String> = ["AXButton", "AXLink", "AXCheckBox", "AXRadioButton"]

    static func press(at point: CGPoint) -> Bool {
        guard let pid = owner(of: point) else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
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
                let result = AXUIElementPerformAction(e, kAXPressAction as CFString)
                // cannotComplete is a timeout: the press was delivered and the app is busy with it.
                return result == .success || result == .cannotComplete
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &parent) == .success,
                  let p = parent, CFGetTypeID(p) == AXUIElementGetTypeID()
            else { return false }
            element = (p as! AXUIElement)
        }
        return false
    }

    /// The app owning the ordinary window at a point, or nil when a menu, popover or system surface is on top.
    private static func owner(of point: CGPoint) -> pid_t? {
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
            if name != "Dock" && name != "Window Server" { return nil }
        }
        return nil
    }
}
