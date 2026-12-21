import Foundation
import Testing
@testable import Glide

struct HandsFreeStopTests {
    @Test func theStopButtonShowsOnlyOnTheIdleHandsFreeCapsule() {
        #expect(PillModel.showsHandsFreeStop(mode: .resting, handsFree: true))
        #expect(!PillModel.showsHandsFreeStop(mode: .resting, handsFree: false))
        for mode in [PillMode.input, .listening, .working, .paused, .dictating, .flash, .speaking] {
            #expect(!PillModel.showsHandsFreeStop(mode: mode, handsFree: true))
        }
    }

    @MainActor @Test func theClickTurnsHandsFreeOffOnceEvenWhenClickedTwice() {
        let model = PillModel()
        model.handsFree = true
        var calls = 0
        model.onTurnOffHandsFree = { calls += 1 }
        model.turnOffHandsFree()
        model.turnOffHandsFree()
        #expect(calls == 1)
    }

    @MainActor @Test func stoppingLeavesASwitchedOffCapsuleThatStartsHandsFreeAgain() {
        let model = PillModel()
        model.handsFree = true
        var started = 0
        model.onTurnOnHandsFree = { started += 1 }
        #expect(!PillModel.showsHandsFreeStart(mode: .resting, handsFree: false, offCapsule: model.offCapsule))
        model.turnOffHandsFree()
        #expect(PillModel.showsHandsFreeStart(mode: .resting, handsFree: false, offCapsule: model.offCapsule))
        #expect(!PillModel.showsHandsFreeStart(mode: .working, handsFree: false, offCapsule: true))
        #expect(!PillModel.showsHandsFreeStart(mode: .resting, handsFree: true, offCapsule: true))
        let click = Date()
        model.turnOnHandsFree(now: click)
        #expect(started == 1)
        #expect(!model.mayResetPosition(now: click.addingTimeInterval(0.2)))
    }

    @MainActor @Test func aDoubleClickRightAfterTheStopButtonDoesNotResetTheBarsPlace() {
        let model = PillModel()
        let click = Date()
        #expect(model.mayResetPosition(now: click))
        model.handsFree = true
        model.turnOffHandsFree(now: click)
        #expect(!model.mayResetPosition(now: click.addingTimeInterval(0.2)))
        #expect(model.mayResetPosition(now: click.addingTimeInterval(PillModel.stopDoubleClickGap + 0.1)))
    }
}
