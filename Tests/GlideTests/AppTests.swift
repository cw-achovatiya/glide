import AppKit
import Carbon.HIToolbox
import Testing
@testable import Glide

struct AppTests {
    @Test(arguments: ["Stop.", "faster", "Glide, slow down please", "(heard hands-free) that's enough"])
    func wordsForARunningScrollNeedNoCheck(said: String) {
        #expect(RequestStart.steersScroll(said, running: true))
        #expect(!RequestStart.steersScroll(said, running: false))
    }

    @Test(arguments: ["stop the music", "open the mail", "he drives faster than me"])
    func otherWordsStillGoToTheCheckDuringAScroll(said: String) {
        #expect(!RequestStart.steersScroll(said, running: true))
    }

    @Test(arguments: [
        ("stop", true), ("Stop, stop.", true), ("okay stop please", true), ("(spoken) Glide, stop now", true),
        ("stop the timer", false), ("cancel my meeting", false), ("please", false), ("", false),
    ])
    func stopIsUnderstoodWithoutTheModel(said: String, stops: Bool) {
        #expect(RequestStart.saysStop(said) == stops)
    }

    @Test func aMissedQuestionOrFailureIsWorthANotification() {
        #expect(Notices.isWorthIt("Which account?", after: 2, failed: false))
        #expect(Notices.isWorthIt("No network", after: 2, failed: true))
        #expect(!Notices.isWorthIt("Done", after: 2, failed: false))
        #expect(!Notices.isWorthIt("", after: 60, failed: true))
        #expect(Notices.asksAgain(open: 6, idle: 30))
        #expect(!Notices.asksAgain(open: 6, idle: 1), "someone is at the Mac")
        #expect(Notices.asksAgain(open: 6, idle: 1, elsewhere: true), "the card is on a display they may not be looking at")
        #expect(!Notices.asksAgain(open: 2, idle: 30))
    }

    @Test func anAIIsAskedForOnlyWhenNoneCanBeThere() {
        #expect(SetupPrompt.needed(chosen: nil, checked: false, existingUser: false))
        #expect(SetupPrompt.needed(chosen: nil, checked: true, existingUser: true))
        #expect(!SetupPrompt.needed(chosen: nil, checked: false, existingUser: true), "the one used until now was never looked for")
        #expect(!SetupPrompt.needed(chosen: Connection.allCases.first, checked: true, existingUser: false))
    }

    /// The saved task must run, not the plain command its name starts with.
    @Test func aSavedNameBeingSaidIsNotRunEarly() {
        let names = ["Open Slack", "Open Chrome and Mail"]
        for said in ["Open Slack", "run open slack", "open chrome", "Open Chrome, and"] {
            #expect(SavedNames.mayBegin(with: said, names: names), "\(said)")
        }
        for said in ["open slack and scroll down", "open orbit", "scroll down", "", "run"] {
            #expect(!SavedNames.mayBegin(with: said, names: names), "\(said)")
        }
        #expect(!SavedNames.mayBegin(with: "open slack", names: []))
    }

    @Test func aSingleFKeyCountsAsHeldByTheKeyItself() {
        let f5 = Shortcut(code: UInt32(kVK_F5), modifiers: 0, label: "F5")
        #expect(f5.isHeld(flags: [], keyDown: true))
        #expect(!f5.isHeld(flags: .maskAlternate, keyDown: false))
        let space = Shortcut(code: UInt32(kVK_Space), modifiers: UInt32(optionKey), label: "⌥Space")
        #expect(space.isHeld(flags: .maskAlternate, keyDown: false))
        #expect(!space.isHeld(flags: [], keyDown: true))
    }

    @MainActor @Test func windowsCanBeClosedMinimisedAndRedone() {
        let items = AppDelegate.mainMenu().items.flatMap { $0.submenu?.items ?? [] }
        func action(_ key: String) -> Selector? { items.first { $0.keyEquivalent == key }?.action }
        #expect(action("w") == #selector(NSWindow.performClose(_:)))
        #expect(action("m") == #selector(NSWindow.performMiniaturize(_:)))
        #expect(action("Z") == Selector(("redo:")))
        #expect(action("z") == Selector(("undo:")))
    }
}
