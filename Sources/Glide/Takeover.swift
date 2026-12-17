import AppKit

/// Stops the task when the user presses a key, clicks or scrolls while Glide is acting.
/// Moving the pointer does not count: Glide has its own, so the user's stays free.
/// A global monitor never sees events for Glide's own windows, so its buttons and input field are unaffected.
@MainActor
final class Takeover {
    private var monitor: Any?

    func start(hotKey: @escaping () -> (CGKeyCode, CGEventFlags), onTouch: @escaping (_ kind: String) -> Void) {
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        // Started again once Accessibility is granted; one monitor only.
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            guard let e = event.cgEvent, Self.isUserTouch(e, ownPID: Int64(getpid()), hotKey: hotKey()) else { return }
            let kind = event.type == .keyDown ? (event.keyCode == 53 ? "escape" : "key") : event.type == .scrollWheel ? "scroll" : "click"
            MainActor.assumeIsolated { onTouch(kind) }
        }
    }

    nonisolated static func isUserTouch(_ event: CGEvent, ownPID: Int64, hotKey: (CGKeyCode, CGEventFlags)) -> Bool {
        guard event.getIntegerValueField(.eventSourceUnixProcessID) != ownPID else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return true
        case .scrollWheel:
            return event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0
        case .keyDown:
            let modifiers = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
            let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            return code != hotKey.0 || modifiers != hotKey.1
        default:
            return false
        }
    }
}
