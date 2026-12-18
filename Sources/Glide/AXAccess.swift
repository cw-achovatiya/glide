import AppKit
import ApplicationServices

/// The only place an Accessibility root is created (a test enforces it). macOS answers a query about this
/// process on the calling thread, and building SwiftUI's accessibility tree off the main thread deadlocks
/// with it, so Glide itself is reachable from the main thread only.
enum AXAccess {
    static func application(_ pid: pid_t, timeout: Float) -> AXUIElement? {
        guard pid != getpid() || Thread.isMainThread else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    /// The element at a global point, never one of Glide's own.
    static func element(at point: CGPoint, timeout: Float) -> AXUIElement? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let root: AXUIElement
        if covers(point, anyWindowOf: getpid(), in: windows) {
            guard let pid = SilentPress.owner(of: point), let app = application(pid, timeout: timeout) else { return nil }
            root = app
        } else {
            root = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(root, timeout)
        }
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &found) == .success else { return nil }
        return found
    }

    /// The element with keyboard focus. Nil off the main thread while Glide is the app in front.
    static func focusedElement(timeout: Float) -> AXUIElement? {
        guard Thread.isMainThread || NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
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
