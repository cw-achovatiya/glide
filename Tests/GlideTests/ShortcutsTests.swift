import Foundation
import Testing
@testable import Glide

struct ShortcutsTests {
    private func defaults() -> UserDefaults {
        let d = UserDefaults(suiteName: "glide.shortcuts.\(UUID().uuidString)")!
        return d
    }

    @Test func standardKeysApplyUntilChanged() {
        let d = defaults()
        #expect(Shortcuts.shortcut(for: .toggleGlide, d)?.label == "⌃⌥G")
        #expect(Shortcuts.shortcut(for: .openChat, d)?.code == 8)
        #expect(Shortcuts.shortcut(for: .newChat, d) == nil)
    }

    @Test func aChosenKeyIsKeptAndClearingSticks() {
        let d = defaults()
        Shortcuts.set(Shortcut(code: 8, modifiers: 256, label: "⌘C"), for: .openChat, d)
        #expect(Shortcuts.shortcut(for: .openChat, d)?.label == "⌘C")
        Shortcuts.set(nil, for: .toggleGlide, d)
        #expect(Shortcuts.shortcut(for: .toggleGlide, d) == nil)
    }

    @Test func hotKeyIDsRoundTrip() {
        for action in GlideAction.allCases { #expect(GlideAction.from(hotKeyID: action.hotKeyID) == action) }
        #expect(GlideAction.from(hotKeyID: 1) == nil)
    }

    @Test func removingComplexModeMovedNoOtherKey() {
        #expect(GlideAction.newChat.hotKeyID == 15)
        #expect(GlideAction.from(hotKeyID: 16) == nil)
        #expect(GlideAction.toggleHandsFree.hotKeyID == 17)
        #expect(GlideAction.skipSpeech.hotKeyID == 22)
    }
}
