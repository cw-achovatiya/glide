import Foundation
import Testing
@testable import Glide

struct DoNotInterruptTests {
    private let on = DoNotInterrupt(on: true)

    @Test func touchingTheMacPausesATaskOnlyWhileItIsOff() {
        #expect(DoNotInterrupt().pausesOnTouch(working: true))
        #expect(!on.pausesOnTouch(working: true))
    }

    @Test func handsFreeHearsOnlyStopWordsAndTheSwitchWhileATaskRuns() {
        #expect(on.heard("(heard hands-free) Glide, stop", working: true) == .stop)
        #expect(on.heard("bas", working: true) == .stop)
        #expect(on.heard("you can be interrupted", working: true) == .turnOff)
        for other in ["also add Rahul to the list", "pause", "what are you doing", "do this next: open Slack"] {
            #expect(on.heard(other, working: true) == .ignore, "\(other)")
        }
    }

    @Test func stopIsUnderstoodInTheChosenLanguage() {
        #expect(DoNotInterrupt.isStop("(heard hands-free) Arrête-toi !", language: "fr-FR"))
        #expect(!DoNotInterrupt.isStop("Arrête-toi !", language: "en-US"))
        #expect(DoNotInterrupt.isStop("stop", language: "fr-FR"))
    }

    @Test func switchedOnBeforeATaskItChangesNothingUntilOneRuns() {
        #expect(on.heard("open Chrome", working: false) == .usual)
        #expect(on.pausesOnTouch(working: false))
        #expect(DoNotInterrupt().heard("also add Rahul", working: true) == .usual)
    }

    @Test func itIsSwitchedByVoiceInEitherDirection() {
        #expect(DoNotInterrupt.command("(spoken) Hey Glide, don't interrupt") == true)
        #expect(DoNotInterrupt.command("do not interrupt me please") == true)
        #expect(DoNotInterrupt.command("You can be interrupted.") == false)
        #expect(DoNotInterrupt.command("don't interrupt the meeting on my calendar") == nil)
    }

    @Test func itsShortcutTakesANewSlotAndKeepsEveryOtherId() {
        #expect(GlideAction.markArea.hotKeyID == 23)
        #expect(GlideAction.toggleDoNotInterrupt.hotKeyID == 24)
        #expect(GlideAction.from(hotKeyID: 24) == .toggleDoNotInterrupt)
        let standard = GlideAction.toggleDoNotInterrupt.standard
        let others = GlideAction.allCases.filter { $0 != .toggleDoNotInterrupt }.compactMap(\.standard)
        #expect(standard != nil && !others.contains { $0.code == standard?.code && $0.modifiers == standard?.modifiers })
    }
}
