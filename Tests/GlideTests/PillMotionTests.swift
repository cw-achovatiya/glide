import Testing
@testable import Glide

struct PillMotionTests {
    @Test func spinnerStartsFromRestAndReachesFullSpeedAfterTheRamp() {
        #expect(PillMotion.spinnerTurns(elapsed: 0) == 0)
        #expect(PillMotion.spinnerTurns(elapsed: -3) == 0)
        let early = PillMotion.spinnerTurns(elapsed: 0.1)
        let steady = PillMotion.spinnerTurns(elapsed: 2.0) - PillMotion.spinnerTurns(elapsed: 1.0)
        // Slower than full speed while ramping (full speed is 1 / 1.2 turns a second), exactly full speed after.
        #expect(early < 0.1 / PillMotion.spinnerPeriod / 2)
        #expect(abs(steady - 1 / PillMotion.spinnerPeriod) < 1e-9)
        // No jump where the ramp ends.
        let before = PillMotion.spinnerTurns(elapsed: PillMotion.spinnerRamp - 0.001)
        let after = PillMotion.spinnerTurns(elapsed: PillMotion.spinnerRamp + 0.001)
        #expect(after - before < 0.003 / PillMotion.spinnerPeriod * 1.01)
    }

    @Test func reduceMotionShowsTheCheckBrieflyWithoutTheDrawing() {
        #expect(PillMotion.doneDuration(reduceMotion: true) == PillMotion.reducedHold)
        #expect(PillMotion.doneDuration(reduceMotion: false) == PillMotion.ringClose + PillMotion.checkDraw)
    }

    @Test func onlyAWorkingStepFadesAndNeverUnderAQuestionOrReduceMotion() {
        #expect(PillMotion.fadesStep(mode: .working, confirmOpen: false, reduceMotion: false))
        #expect(!PillMotion.fadesStep(mode: .working, confirmOpen: true, reduceMotion: false))
        #expect(!PillMotion.fadesStep(mode: .working, confirmOpen: false, reduceMotion: true))
        #expect(!PillMotion.fadesStep(mode: .listening, confirmOpen: false, reduceMotion: false))
    }

    @Test func aNewRequestCancelsAPendingDoneMoment() {
        var moment = DoneMoment()
        let first = moment.begin()
        moment.cancel()
        let cancelled = moment.complete(first)
        let second = moment.begin()
        let third = moment.begin()
        let stale = moment.complete(second)
        let current = moment.complete(third)
        let again = moment.complete(third)
        #expect(!cancelled)
        #expect(!stale)
        #expect(current)
        #expect(!again)
    }

    @Test func speechThatStartsDuringTheCheckRunsTheEndingFirstAndOtherStatesDropIt() {
        var moment = DoneMoment()
        let first = moment.begin()
        let bySpeech = moment.cancel(by: .speaking)
        let timerAfter = moment.complete(first)
        let nothingLeft = moment.cancel(by: .speaking)
        _ = moment.begin()
        let byTask = moment.cancel(by: .working)
        _ = moment.begin()
        let byHiding = moment.cancel()
        #expect(bySpeech, "the answer is shown under the spoken sentence")
        #expect(!timerAfter, "and only once")
        #expect(!nothingLeft, "nothing pending, nothing to run")
        #expect(!byTask, "a new task drops the old ending")
        #expect(!byHiding, "hiding the bar drops it")
    }

    @Test func aNoticeDuringTheCheckKeepsTheAnswerAndOnlyNewWorkOrInputDropsIt() {
        for mode in [PillMode.flash, .resting, .speaking] {
            var moment = DoneMoment()
            _ = moment.begin()
            let runs = moment.cancel(by: mode)
            #expect(runs, "\(mode) runs the answer first")
        }
        for mode in [PillMode.working, .paused, .input, .listening, .dictating] {
            var moment = DoneMoment()
            _ = moment.begin()
            let runs = moment.cancel(by: mode)
            #expect(!runs, "\(mode) supersedes the answer")
        }
        let notice = CodexLink.missedMessage
        #expect(DoneMoment.withNotice("Done.", notice) == "Done.\n" + notice, "the answer stays, the notice under it")
        #expect(DoneMoment.withNotice("", notice) == notice, "no answer shown: the notice alone")
        #expect(DoneMoment.withNotice("Done.", nil) == "Done.")
    }

    @Test func quietForASecondPausesTheWaveformAndSoundRestartsTheWait() {
        var pace = WaveformPace()
        let start = pace.isQuiet(level: 0, now: 10)
        let almost = pace.isQuiet(level: 0.01, now: 10.9)
        let quiet = pace.isQuiet(level: 0, now: 11.0)
        let sound = pace.isQuiet(level: 0.3, now: 11.1)
        let restarted = pace.isQuiet(level: 0, now: 11.5)
        let quietAgain = pace.isQuiet(level: 0, now: 12.5)
        #expect(!start && !almost)
        #expect(quiet)
        #expect(!sound, "sound at once ends the pause")
        #expect(!restarted, "the silence starts counting again")
        #expect(quietAgain)
    }

    @Test func onlyASuccessfulTaskOnAWorkingBarGetsTheCheck() {
        func ok(mode: PillMode = .working, shown: Bool = true, paused: Bool = false, confirm: Bool = false, cancelled: Bool = false, question: Bool = false, content: Bool = false) -> Bool {
            DoneMoment.eligible(mode: mode, shown: shown, paused: paused, confirmOpen: confirm, cancelled: cancelled, isQuestion: question, showsContent: content)
        }
        #expect(ok())
        #expect(!ok(content: true), "an answer is shown at once, never after the animation")
        #expect(!ok(cancelled: true))
        #expect(!ok(confirm: true))
        #expect(!ok(question: true))
        #expect(!ok(paused: true))
        #expect(!ok(shown: false))
        #expect(!ok(mode: .flash))
    }
}
