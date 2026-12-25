import AppKit
import ApplicationServices

/// The only place an Accessibility root is created (a test enforces it). macOS answers a query about this
/// process on the calling thread, and building SwiftUI's accessibility tree off the main thread deadlocks
/// with it, so Glide itself is reachable from the main thread only.
enum AXAccess {
    /// A timeout set on the system-wide element is the default for every element in the process, so it is set once
    /// and never changed per call.
    private static let limitWaits: Void = {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.6)
    }()

    static func application(_ pid: pid_t, timeout: Float) -> AXUIElement? {
        guard pid != getpid() || Thread.isMainThread else { return nil }
        _ = limitWaits
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    /// The element at a global point, never one of Glide's own. `timeout` covers later reads of the element.
    static func element(at point: CGPoint, timeout: Float) -> AXUIElement? {
        _ = limitWaits
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let root: AXUIElement
        if covers(point, anyWindowOf: getpid(), in: windows) {
            guard let pid = SilentPress.owner(of: point), let app = application(pid, timeout: timeout) else { return nil }
            root = app
        } else {
            root = AXUIElementCreateSystemWide()
        }
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &found) == .success, let found else { return nil }
        AXUIElementSetMessagingTimeout(found, timeout)
        return found
    }

    /// The element with keyboard focus in an app, by default the one in front. Asked of that app and never of the whole
    /// system: Glide's input panel can have the keyboard while another app is in front, and the answer would then be
    /// Glide's own element. Off the main thread Glide itself gives nil.
    static func focusedElement(of pid: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier, timeout: Float) -> AXUIElement? {
        guard let pid, let app = application(pid, timeout: timeout) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    /// The app the keyboard types into. A launcher's panel can have it while another app stays in front.
    /// Nil when macOS does not say, and off the main thread while Glide is the app in front.
    static func focusedAppPID() -> pid_t? {
        guard Thread.isMainThread || NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() else { return nil }
        _ = limitWaits
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(value as! AXUIElement, &pid) == .success ? pid : nil
    }

    static func covers(_ point: CGPoint, anyWindowOf pid: pid_t, in windows: [[String: Any]]) -> Bool {
        windows.contains { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict)
            else { return false }
            return bounds.contains(point)
        }
    }
}
