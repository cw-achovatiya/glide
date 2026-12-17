import AppKit
import Testing
@testable import Glide

struct ConfirmKeysTests {
    private func answer(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false, fromGlide: Bool = false,
                        after: TimeInterval = 1, shown: Bool = true) -> Bool? {
        ConfirmKey.answer(code: code, flags: flags, isRepeat: isRepeat, fromGlide: fromGlide, sinceShown: after,
                          fullyShown: shown, yes: .yes, no: .no)
    }

    @Test func defaultsAreReturnAndEsc() {
        #expect(answer(36) == true)
        #expect(answer(53) == false)
        #expect(answer(0) == nil)
        #expect(ConfirmKey.yes.label == "Return")
        #expect(ConfirmKey.no.glyph == "esc")
    }

    @Test func extraModifiersDoNotMatchButCapsLockIsIgnored() {
        #expect(answer(36, .command) == nil)
        #expect(answer(36, .capsLock) == true)
        let cmdY = ConfirmKey(code: 16, modifiers: NSEvent.ModifierFlags.command.rawValue, name: "Y")
        #expect(cmdY.matches(code: 16, flags: .command))
        #expect(!cmdY.matches(code: 16, flags: []))
        #expect(cmdY.label == "⌘Y")
    }

    @Test func guardsKeepAccidentalPressesOut() {
        #expect(answer(36, after: 0.2) == nil)
        #expect(answer(53, after: 0.2) == nil)
        #expect(answer(36, isRepeat: true) == nil)
        #expect(answer(36, fromGlide: true) == nil)
        #expect(answer(36, shown: false) == nil)
        #expect(answer(53, shown: false) == false)
    }

    @Test func stringRoundTripAndConflicts() {
        let key = ConfirmKey(code: 16, modifiers: NSEvent.ModifierFlags.option.rawValue, name: "Y")
        let back = ConfirmKey(string: key.string)
        #expect(back == key)
        #expect(back?.label == "⌥Y")
        #expect(ConfirmKey(string: "junk") == nil)
        #expect(!ConfirmKey.canUse(ConfirmKey(code: 53, modifiers: 0, name: "x"), other: .no))
        #expect(ConfirmKey.canUse(key, other: .no))
    }
}
