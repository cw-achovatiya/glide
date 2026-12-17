import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os

/// Which physical key types a character on the user's keyboard layout. Key codes are positions on a US
/// keyboard, so ⌘A sent as code 0 is ⌘Q on AZERTY; shortcuts are looked up here by character instead.
enum KeyboardLayout {
    struct Key: Equatable, Sendable {
        let code: CGKeyCode
        let shift: Bool
    }

    struct Layout: Sendable {
        /// What each key types with no modifiers, or with Shift.
        let plain: [Character: Key]
        /// The same while ⌘ is held: some layouts (AZERTY digits, Dvorak - QWERTY ⌘) type other characters then.
        let command: [Character: Key]

        init(translate: (CGKeyCode, UInt32) -> String?) {
            plain = Self.table(base: 0, translate)
            command = Self.table(base: UInt32(cmdKey), translate)
        }

        func key(for character: Character, command: Bool) -> Key? {
            (command ? self.command : plain)[character] ?? plain[character]
        }

        /// The character the key types on its own, for labels.
        func character(for code: CGKeyCode) -> Character? {
            plain.first { $0.value.code == code && !$0.value.shift }?.key
        }

        /// Unshifted characters win over shifted ones; the first key found wins.
        private static func table(base: UInt32, _ translate: (CGKeyCode, UInt32) -> String?) -> [Character: Key] {
            var table: [Character: Key] = [:]
            for shift in [false, true] {
                for code in CGKeyCode(0)...50 {
                    guard let text = translate(code, base | (shift ? UInt32(shiftKey) : 0)), text.count == 1,
                          let c = text.first, !c.isWhitespace, c.unicodeScalars.allSatisfy({ $0.value >= 0x20 })
                    else { continue }
                    let lower = c.lowercased().first ?? c
                    if table[lower] == nil { table[lower] = Key(code: code, shift: shift) }
                }
            }
            return table
        }
    }

    private static let cache = OSAllocatedUnfairLock<Layout?>(initialState: nil)
    nonisolated(unsafe) private static var observing = false

    /// The current ASCII-capable layout, or nil until it has been read on the main thread (Text Input Sources
    /// must not be read elsewhere). Callers fall back to US key codes meanwhile.
    static var current: Layout? {
        if let layout = cache.withLock({ $0 }) { return layout }
        if Thread.isMainThread { return refresh() } else { DispatchQueue.main.async { _ = refresh() } }
        return nil
    }

    @discardableResult
    private static func refresh() -> Layout? {
        if !observing {
            observing = true
            DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
            ) { _ in _ = refresh() }
        }
        let layout = read()
        cache.withLock { $0 = layout }
        return layout
    }

    private static func read() -> Layout? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes -> Layout? in
            guard let base = bytes.baseAddress else { return nil }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            return Layout { code, modifiers in
                var dead: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), (modifiers >> 8) & 0xFF,
                                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                            &dead, chars.count, &length, &chars)
                guard status == noErr, length > 0 else { return nil }
                return String(utf16CodeUnits: chars, count: length)
            }
        }
    }
}
