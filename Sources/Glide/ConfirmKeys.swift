import AppKit
import SwiftUI

/// A key, with the modifiers it needs, that answers a confirmation card.
struct ConfirmKey: Codable, Equatable {
    var code: UInt16
    /// Only ⌃ ⌥ ⇧ ⌘, as `NSEvent.ModifierFlags` raw bits.
    var modifiers: UInt
    /// What the key typed when it was recorded, for keys without a fixed name.
    var name: String

    static let yes = ConfirmKey(code: 36, modifiers: 0, name: "Return")
    static let no = ConfirmKey(code: 53, modifiers: 0, name: "Esc")
    static let modifierMask: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    /// How long after the card appears keys are ignored, so a key already being typed cannot answer it.
    static let settleTime: TimeInterval = 0.4
    /// How long after the last typed key a plain Yes key still belongs to what is being typed.
    static let typingPause: TimeInterval = 1.5

    private static let names: [UInt16: (label: String, glyph: String)] = [
        36: ("Return", "↩"), 76: ("Enter", "⌤"), 53: ("Esc", "esc"), 48: ("Tab", "⇥"), 49: ("Space", "space"),
        51: ("Delete", "⌫"), 117: ("Fwd Delete", "⌦"), 123: ("←", "←"), 124: ("→", "→"), 125: ("↓", "↓"), 126: ("↑", "↑"),
        122: ("F1", "F1"), 120: ("F2", "F2"), 99: ("F3", "F3"), 118: ("F4", "F4"), 96: ("F5", "F5"), 97: ("F6", "F6"),
        98: ("F7", "F7"), 100: ("F8", "F8"), 101: ("F9", "F9"), 109: ("F10", "F10"), 103: ("F11", "F11"), 111: ("F12", "F12"),
    ]

    static func == (a: ConfirmKey, b: ConfirmKey) -> Bool { a.code == b.code && a.modifiers == b.modifiers }

    init(code: UInt16, modifiers: UInt, name: String) {
        self.code = code
        self.modifiers = modifiers & Self.modifierMask.rawValue
        self.name = name
    }

    init(event: NSEvent) {
        let typed = event.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        self.init(code: event.keyCode, modifiers: event.modifierFlags.rawValue, name: typed.isEmpty ? "Key \(event.keyCode)" : typed)
    }

    init?(string: String) {
        // A plain letter saved by an older version would answer from any app while the user types.
        guard let key = try? JSONDecoder().decode(ConfirmKey.self, from: Data(string.utf8)), !key.typesText else { return nil }
        self = key
    }

    var string: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }

    private var symbols: String {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        return (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "")
    }

    /// For Settings, e.g. "Return", "⌘Y".
    var label: String { symbols + (Self.names[code]?.label ?? name) }
    /// For the card's buttons, e.g. "↩", "esc".
    var glyph: String { symbols + (Self.names[code]?.glyph ?? name) }

    /// Extra modifiers fail, so ⌘Return never counts as Return.
    func matches(code: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        code == self.code && flags.intersection(Self.modifierMask).rawValue == modifiers
    }

    /// Letters, digits, Space and Delete, alone or with Shift: used all the time while writing.
    private var typesText: Bool {
        guard NSEvent.ModifierFlags(rawValue: modifiers).isDisjoint(with: [.control, .option, .command]) else { return false }
        return Self.names[code] == nil || [49, 51, 117].contains(code)
    }

    /// The Yes and No keys must differ, and neither may be a key that types.
    static func canUse(_ key: ConfirmKey, other: ConfirmKey) -> Bool { key != other && !key.typesText }

    /// Yes, No, or nil to let the key through. `writing`: one of Glide's own fields has the keyboard and holds text.
    static func answer(code: UInt16, flags: NSEvent.ModifierFlags, isRepeat: Bool, fromGlide: Bool, sinceShown: TimeInterval,
                       sinceTyping: TimeInterval, writing: Bool, fullyShown: Bool, yes: ConfirmKey, no: ConfirmKey) -> Bool? {
        // Glide's own posted keys must never approve, and a held key must not answer.
        guard !isRepeat, !fromGlide, sinceShown >= settleTime else { return nil }
        if no.matches(code: code, flags: flags) { return false }
        guard yes.matches(code: code, flags: flags), fullyShown else { return nil }
        // Return in the middle of writing sends the user's own message; ⌘ and ⌃ keys are never part of the text.
        let plain = flags.isDisjoint(with: [.control, .command])
        return plain && (writing || sinceTyping < typingPause) ? nil : true
    }
}

/// Catches the Yes and No keys from any app while a confirmation shows. Off the rest of the time.
@MainActor
final class ConfirmKeyCapture {
    /// The key press that answered last, so other key watchers can skip it.
    private(set) static var answeredStamp: CGEventTimestamp = 0
    private static var live: ConfirmKeyCapture?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var monitors: [Any] = []
    private var shownAt = Date.distantFuture
    private var typedAt = Date.distantPast
    /// The key that answered and may still be down: its repeats must not reach the app in front.
    private var held: (code: UInt16, until: Date)?
    private static let heldLimit: TimeInterval = 2
    private var yes = ConfirmKey.yes
    private var no = ConfirmKey.no
    private var fullyShown: () -> Bool = { false }
    private var suspended: () -> Bool = { false }
    private var mayApprove: () -> Bool = { false }
    private var onUnread: () -> Void = {}
    private var onAnswer: ((Bool) -> Void)?

    /// True when this press answers, or just answered, the showing confirmation.
    static func owns(_ event: NSEvent) -> Bool {
        if let stamp = event.cgEvent?.timestamp, stamp == answeredStamp { return true }
        guard let capture = live else { return false }
        return capture.yes.matches(code: event.keyCode, flags: event.modifierFlags)
            || capture.no.matches(code: event.keyCode, flags: event.modifierFlags)
    }

    /// `suspended`: neither key answers now. `mayApprove`: false while part of the question is still unseen; the Yes key
    /// then runs `onUnread` instead, and is kept from the app in front like an answer. `watching` is false in tests.
    func start(yes: ConfirmKey, no: ConfirmKey, watching: Bool = true, fullyShown: @escaping () -> Bool, suspended: @escaping () -> Bool,
               mayApprove: @escaping () -> Bool, onUnread: @escaping () -> Void, onAnswer: @escaping (Bool) -> Void) {
        removeWatchers()
        self.yes = yes
        self.no = no
        self.fullyShown = fullyShown
        self.suspended = suspended
        self.mayApprove = mayApprove
        self.onUnread = onUnread
        self.onAnswer = onAnswer
        shownAt = Date()
        typedAt = .distantPast
        guard watching else { return }
        // Hardware keys only: what Glide types is not the user writing.
        typedAt = Date(timeIntervalSinceNow: -CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown))
        Self.live = self
        if !installTap() { installMonitors() }
    }

    func stop() {
        onAnswer = nil
        if Self.live === self { Self.live = nil }
        guard let tap, held != nil else { return removeWatchers() }
        // Strongly held: the tap points at this object until it is removed.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.heldLimit) {
            MainActor.assumeIsolated { if self.tap === tap { self.removeIfStopped() } }
        }
    }

    private func removeIfStopped() {
        if Self.live !== self { removeWatchers() }
    }

    private func removeWatchers() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    /// An active tap can swallow the key so the app in front never gets it. Needs Accessibility.
    private func installTap() -> Bool {
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let capture = Unmanaged<ConfirmKeyCapture>.fromOpaque(refcon).takeUnretainedValue()
            let swallow = MainActor.assumeIsolated { capture.handle(type, event) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue),
                                          callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    /// Without the tap the key still reaches the app in front, but the answer works.
    private func installMonitors() {
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            MainActor.assumeIsolated { _ = self?.handle(event) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            let swallow = MainActor.assumeIsolated { self?.handle(event) == true }
            return swallow ? nil : event
        }) { monitors.append(local) }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        guard type == .keyDown else {
            if held?.code == code {
                held = nil
                // Not from inside the tap's own callback.
                DispatchQueue.main.async { self.removeIfStopped() }
            }
            return false
        }
        return decide(code: code,
                      flags: NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)),
                      isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                      pid: event.getIntegerValueField(.eventSourceUnixProcessID), stamp: event.timestamp)
    }

    private func handle(_ event: NSEvent) -> Bool {
        decide(code: event.keyCode, flags: event.modifierFlags, isRepeat: event.isARepeat,
               pid: event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0, stamp: event.cgEvent?.timestamp ?? 0)
    }

    /// True when the key is Glide's and must not reach the app in front.
    func decide(code: UInt16, flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false, pid: Int64 = 0, stamp: CGEventTimestamp = 0, now: Date = Date()) -> Bool {
        if let held, held.code == code, isRepeat, now < held.until { return true }
        guard let onAnswer else { return false }
        let fromGlide = pid == Int64(getpid())
        let answer = suspended() ? nil : ConfirmKey.answer(code: code, flags: flags, isRepeat: isRepeat, fromGlide: fromGlide,
                                                           sinceShown: now.timeIntervalSince(shownAt), sinceTyping: now.timeIntervalSince(typedAt),
                                                           writing: Self.writing, fullyShown: fullyShown(), yes: yes, no: no)
        guard let value = answer else {
            // A Yes key that was let through is not typing, or pressing it again would never answer.
            if !fromGlide, flags.isDisjoint(with: [.control, .command]), !yes.matches(code: code, flags: flags) { typedAt = now }
            return false
        }
        Self.answeredStamp = stamp
        held = (code, now.addingTimeInterval(Self.heldLimit))
        // Outside the tap callback, as the answer is.
        if value, !mayApprove() {
            DispatchQueue.main.async { self.onUnread() }
            return true
        }
        // Only the first press counts; the card closes outside the tap callback.
        self.onAnswer = nil
        DispatchQueue.main.async { onAnswer(value) }
        return true
    }

    /// The user is writing in one of Glide's own fields, so Return sends those words. An empty field is not enough:
    /// Chat keeps the cursor after a request is sent, and Return must still answer from there.
    private static var writing: Bool {
        guard let text = NSApp?.keyWindow?.firstResponder as? NSTextView, text.isEditable else { return false }
        return !text.string.isEmpty || text.hasMarkedText()
    }
}

/// Settings button that records a new answer key: click, then press the key. Esc cancels.
struct ConfirmKeyButton: View {
    @Binding var key: ConfirmKey
    let other: ConfirmKey
    let standard: ConfirmKey
    @State private var monitor: Any?
    /// The key just pressed cannot be used: it types text, or already is the other answer.
    @State private var refused = false
    @StateObject private var hover = HoverState()

    var body: some View {
        HStack(spacing: 6) {
            Button(action: { monitor == nil ? listen() : stopListening() }) {
                Text(monitor == nil ? key.label : refused ? "Try another…" : "Press a key…").lineLimit(1).truncationMode(.tail).frame(width: 96)
            }
            .help("Pick a key that does not type text and is not the other answer, such as Return, F5 or ⌘Y.")
            .onHover { hover.on = $0 }
            Button("Reset") {
                stopListening()
                key = standard
            }
            .disabled(key == standard || !ConfirmKey.canUse(standard, other: other))
        }
        .onDisappear { stopListening() }
        // Closing Settings does not end this view, so losing the keyboard must also end the wait for a key.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stopListening() }
    }

    private func listen() {
        refused = false
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            if event.type == .leftMouseDown {
                // A click on the button itself is left to its own action, which turns the wait off.
                if !hover.on { stopListening() }
                return event
            }
            if event.keyCode == 53 && event.modifierFlags.intersection(ConfirmKey.modifierMask).isEmpty {
                stopListening()
                return nil
            }
            let picked = ConfirmKey(event: event)
            guard ConfirmKey.canUse(picked, other: other) else {
                NSSound.beep()
                refused = true
                return nil
            }
            key = picked
            stopListening()
            return nil
        }
    }

    private func stopListening() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }
}
