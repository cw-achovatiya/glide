import AppKit
import Testing
@testable import Glide

struct TakeoverTests {
    private func takes(_ type: CGEventType, key: CGKeyCode = 0, flags: CGEventFlags = [], pid: Int64 = 0,
                       momentum: Int64 = 0) -> Bool {
        let e = CGEvent(source: nil)!
        e.type = type
        e.flags = flags
        e.setIntegerValueField(.keyboardEventKeycode, value: Int64(key))
        e.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return Takeover.isUserTouch(e, ownPID: 4242, hotKey: (49, .maskAlternate))
    }

    @Test(arguments: [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel])
    func pressingClickingOrScrollingTakesOver(type: CGEventType) {
        #expect(takes(type))
    }

    @Test(arguments: [CGEventType.mouseMoved, .keyUp, .flagsChanged, .leftMouseUp])
    func movingThePointerOrLettingGoDoesNot(type: CGEventType) {
        #expect(!takes(type))
    }

    @Test func glidesOwnEventsDoNot() {
        #expect(!takes(.keyDown, pid: 4242))
        #expect(!takes(.leftMouseDown, pid: 4242))
    }

    @Test func theTalkShortcutSteersInsteadOfStopping() {
        #expect(!takes(.keyDown, key: 49, flags: .maskAlternate))
        #expect(takes(.keyDown, key: 49))
    }

    @Test func scrollMomentumFromBeforeDoesNot() {
        #expect(!takes(.scrollWheel, momentum: 2))
    }
}
