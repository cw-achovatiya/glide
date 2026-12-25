import AppKit
import Testing
@testable import Glide

struct ConfirmKeysTests {
    private func answer(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false, fromGlide: Bool = false,
                        after: TimeInterval = 1, typed: TimeInterval = 60, writing: Bool = false, shown: Bool = true,
                        yes: ConfirmKey = .yes) -> Bool? {
        ConfirmKey.answer(code: code, flags: flags, isRepeat: isRepeat, fromGlide: fromGlide, sinceShown: after,
                          sinceTyping: typed, writing: writing, fullyShown: shown, yes: yes, no: .no)
    }

    @Test func returnInTheMiddleOfWritingNeverApproves() {
        #expect(answer(36, typed: 0.5) == nil)
        #expect(answer(36, writing: true) == nil)
        #expect(answer(36, typed: 2) == true)
        #expect(answer(53, typed: 0.1, writing: true) == false, "No stays immediate")
        let cmdY = ConfirmKey(code: 16, modifiers: NSEvent.ModifierFlags.command.rawValue, name: "Y")
        #expect(answer(16, .command, typed: 0.5, writing: true, yes: cmdY) == true)
    }

    @Test(arguments: [16, 49, 51] as [UInt16])
    func keysThatTypeCannotAnswer(_ code: UInt16) {
        let key = ConfirmKey(code: code, modifiers: 0, name: "Y")
        #expect(!ConfirmKey.canUse(key, other: .no))
        #expect(!ConfirmKey.canUse(ConfirmKey(code: code, modifiers: NSEvent.ModifierFlags.shift.rawValue, name: "Y"), other: .no))
        #expect(ConfirmKey(string: key.string) == nil, "one saved by an older version falls back to the standard key")
        #expect(ConfirmKey.canUse(ConfirmKey(code: 122, modifiers: 0, name: "F1"), other: .no))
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
