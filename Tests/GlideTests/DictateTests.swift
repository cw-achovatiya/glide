import AppKit
import Testing
@testable import Glide

struct DictationPressTests {
    @Test func holdingThenLettingGoFinishes() {
        var p = DictationPress()
        #expect(p.down(at: 0) == .begin)
        #expect(p.up(at: 2) == .finish)
        #expect(!p.active)
    }

    @Test func oneShortTapIsThrownAway() {
        var p = DictationPress()
        _ = p.down(at: 0)
        #expect(p.up(at: 0.1) == .waitForSecondTap)
        #expect(p.tapExpired() == .cancel)
    }

    @Test func doubleTapStaysOnUntilPressedAgain() {
        var p = DictationPress()
        _ = p.down(at: 0)
        _ = p.up(at: 0.1)
        #expect(p.down(at: 0.25) == .lock)
        #expect(p.up(at: 0.35) == .none)
        #expect(p.tapExpired() == .none)
        #expect(p.otherKey(escape: false) == .none)
        #expect(p.down(at: 20) == .finish)
        #expect(p.up(at: 20.1) == .none)
    }

    @Test func usingItAsAModifierCancels() {
        var p = DictationPress()
        _ = p.down(at: 0)
        #expect(p.otherKey(escape: false) == .cancel)
        #expect(p.up(at: 1) == .none)
    }

    @Test func escapeKeepsWhatALockedDictationHeard() {
        var p = DictationPress()
        _ = p.down(at: 0)
        _ = p.up(at: 0.1)
        _ = p.down(at: 0.2)
        #expect(p.otherKey(escape: true) == .keep)
    }
}

struct TextInsertPlanTests {
    @Test(arguments: [
        (TextInsert.Focus(role: "AXTextArea"), false, TextInsert.Plan.paste),
        (TextInsert.Focus(role: "AXGroup", editable: true), false, .paste),
        (TextInsert.Focus(role: "AXWebArea"), false, .pasteAndKeep),
        (TextInsert.Focus(role: "AXButton"), false, .copy),
        (TextInsert.Focus(role: "AXTextField", secure: true), false, .copy),
        (TextInsert.Focus(role: "AXTextArea"), true, .copy),
    ])
    func planned(focus: TextInsert.Focus, working: Bool, expected: TextInsert.Plan) {
        #expect(TextInsert.plan(for: focus, glideIsWorking: working) == expected)
    }

    @Test func unknownFocusPastesAndKeepsTheText() {
        #expect(TextInsert.plan(for: nil, glideIsWorking: false) == .pasteAndKeep)
    }
}

@MainActor
struct TextInsertTests {
    private func board() -> NSPasteboard {
        let b = NSPasteboard.withUniqueName()
        b.clearContents()
        b.setString("what I had copied", forType: .string)
        return b
    }

    @Test func pastingGivesTheClipboardBack() async throws {
        let b = board()
        var seen: String?
        TextInsert.insert("dictated", plan: .paste, pasteboard: b) {
            seen = b.string(forType: .string)
            return true
        }
        #expect(seen == "dictated")
        try await Task.sleep(nanoseconds: 2_600_000_000)
        #expect(b.string(forType: .string) == "what I had copied")
    }

    @Test func somethingCopiedSinceIsNotOverwritten() async throws {
        let b = board()
        TextInsert.insert("dictated", plan: .paste, pasteboard: b) { true }
        b.clearContents()
        b.setString("newer", forType: .string)
        try await Task.sleep(nanoseconds: 2_600_000_000)
        #expect(b.string(forType: .string) == "newer")
    }

    @Test func aPasteThatCannotBePressedLeavesTheTextCopied() {
        let b = board()
        #expect(TextInsert.insert("dictated", plan: .paste, pasteboard: b) { false } == .copy)
        #expect(b.string(forType: .string) == "dictated")
    }
}

struct TextPolishTests {
    @Test func findsHindiScript() {
        #expect(TextPolish.hasDevanagari("Chrome खोलो"))
        #expect(!TextPolish.hasDevanagari("Chrome kholo"))
    }

    @Test func localFallbackIsRoman() {
        #expect(!TextPolish.hasDevanagari(TextPolish.romanizeLocally("मेरी मीटिंग दिखाओ")))
    }

    @Test func anAnswerInsteadOfTheTextIsRefused() {
        let said = "what time is it"
        #expect(TextPolish.accept(String(repeating: "I can't check the time, but ", count: 6), for: said) == nil)
        #expect(TextPolish.accept("<dictated>What time is it?</dictated>", for: said) == "What time is it?")
    }
}

@MainActor
struct DictateMicrophoneTests {
    private struct NoMicrophone: Error {}

    @Test(arguments: [false, true])
    func handsFreeLetsGoBeforeTheMicrophoneOpens(fails: Bool) {
        let typing = Dictate(ui: ScreenUI(desktop: MacDesktop()))
        var calls: [String] = []
        typing.onOpen = { calls.append("hands-free stopped") }
        typing.onEnd = { calls.append("hands-free resumed") }
        typing.openMicrophone = {
            calls.append("microphone opened")
            if fails { throw NoMicrophone() }
        }
        typing.begin()
        #expect(calls == ["hands-free stopped", "microphone opened"] + (fails ? ["hands-free resumed"] : []))
        typing.makeWay()
    }
}
