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
        guard let key = try? JSONDecoder().decode(ConfirmKey.self, from: Data(string.utf8)) else { return nil }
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

    /// The Yes and No keys must differ.
    static func canUse(_ key: ConfirmKey, other: ConfirmKey) -> Bool { key != other }

    /// Yes, No, or nil to let the key through.
    static func answer(code: UInt16, flags: NSEvent.ModifierFlags, isRepeat: Bool, fromGlide: Bool,
                       sinceShown: TimeInterval, fullyShown: Bool, yes: ConfirmKey, no: ConfirmKey) -> Bool? {
        // Glide's own posted keys must never approve, and a held key must not answer.
        guard !isRepeat, !fromGlide, sinceShown >= settleTime else { return nil }
        if yes.matches(code: code, flags: flags) { return fullyShown ? true : nil }
        if no.matches(code: code, flags: flags) { return false }
        return nil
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
    private var yes = ConfirmKey.yes
    private var no = ConfirmKey.no
    private var fullyShown: () -> Bool = { false }
    private var onAnswer: ((Bool) -> Void)?

    /// True when this press answers, or just answered, the showing confirmation.
    static func owns(_ event: NSEvent) -> Bool {
        if let stamp = event.cgEvent?.timestamp, stamp == answeredStamp { return true }
        guard let capture = live else { return false }
        return capture.yes.matches(code: event.keyCode, flags: event.modifierFlags)
            || capture.no.matches(code: event.keyCode, flags: event.modifierFlags)
    }

    func start(yes: ConfirmKey, no: ConfirmKey, fullyShown: @escaping () -> Bool, onAnswer: @escaping (Bool) -> Void) {
        stop()
        self.yes = yes
        self.no = no
        self.fullyShown = fullyShown
        self.onAnswer = onAnswer
        shownAt = Date()
        Self.live = self
        if !installTap() { installMonitors() }
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        onAnswer = nil
        if Self.live === self { Self.live = nil }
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
                                          eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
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
        guard type == .keyDown else { return false }
        return decide(code: UInt16(event.getIntegerValueField(.keyboardEventKeycode)),
                      flags: NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)),
                      isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                      pid: event.getIntegerValueField(.eventSourceUnixProcessID), stamp: event.timestamp)
    }

    private func handle(_ event: NSEvent) -> Bool {
        decide(code: event.keyCode, flags: event.modifierFlags, isRepeat: event.isARepeat,
               pid: event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0, stamp: event.cgEvent?.timestamp ?? 0)
    }

    private func decide(code: UInt16, flags: NSEvent.ModifierFlags, isRepeat: Bool, pid: Int64, stamp: CGEventTimestamp) -> Bool {
        guard let onAnswer,
              let value = ConfirmKey.answer(code: code, flags: flags, isRepeat: isRepeat, fromGlide: pid == Int64(getpid()),
                                            sinceShown: Date().timeIntervalSince(shownAt), fullyShown: fullyShown(), yes: yes, no: no)
        else { return false }
        // Only the first press counts; the card closes outside the tap callback.
        self.onAnswer = nil
        Self.answeredStamp = stamp
        DispatchQueue.main.async { onAnswer(value) }
        return true
    }
}

/// Settings button that records a new answer key: click, then press the key. Esc cancels.
struct ConfirmKeyButton: View {
    @Binding var key: ConfirmKey
    let other: ConfirmKey
    let standard: ConfirmKey
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button(action: { monitor == nil ? listen() : stopListening() }) {
                Text(monitor == nil ? key.label : "Press a key…").lineLimit(1).truncationMode(.tail).frame(width: 96)
            }
            Button("Reset") {
                stopListening()
                key = standard
            }
            .disabled(key == standard || !ConfirmKey.canUse(standard, other: other))
        }
        .onDisappear { stopListening() }
    }

    private func listen() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 && event.modifierFlags.intersection(ConfirmKey.modifierMask).isEmpty {
                stopListening()
                return nil
            }
            let picked = ConfirmKey(event: event)
            guard ConfirmKey.canUse(picked, other: other) else {
                NSSound.beep()
                return nil
            }
            key = picked
            stopListening()
            return nil
        }
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
