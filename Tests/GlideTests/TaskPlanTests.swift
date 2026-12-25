import Foundation
import Testing
@testable import Glide

struct TaskPlanTests {
    private final class Clock {
        var time = Date(timeIntervalSince1970: 0)
    }

    private let clock = Clock()

    private func planner(steps: Int = 3, file: URL? = nil) throws -> Planner {
        let p = Planner(file: file) { [clock] in clock.time }
        _ = try p.set(goal: "Do the job", steps: (1...steps).map { "Step \($0)" })
        p.turnStarted()
        return p
    }

    private func isAsk(_ turn: PlanTurn) -> Bool {
        if case .ask = turn { return true }
        return false
    }

    @Test func aPlanNeedsTwoToFortySteps() {
        let p = Planner()
        #expect(throws: GlideError.self) { try p.set(goal: "x", steps: ["one"]) }
        #expect(throws: GlideError.self) { try p.set(goal: "x", steps: (1...41).map { "s\($0)" }) }
        #expect(throws: Never.self) { try p.set(goal: "x", steps: (1...40).map { "s\($0)" }) }
    }

    @Test func aRunningPlanOnlyGrowsAndKeepsEveryStep() throws {
        let p = try planner()
        _ = try p.done(evidence: "seen")
        _ = try p.set(goal: "Other", steps: ["Step 2", "Step 4"])
        let plan = try #require(p.snapshot)
        #expect(plan.goal == "Do the job")
        #expect(plan.steps.map(\.text) == ["Step 1", "Step 2", "Step 3", "Step 4"])
        #expect(plan.steps[0].state == .done)
        #expect(throws: GlideError.self) { try p.set(goal: "x", steps: (5...41).map { "s\($0)" }) }
    }

    @Test func aPausedPlanAlsoKeepsItsSteps() throws {
        let p = try planner()
        p.pause()
        _ = try p.set(goal: "New job", steps: ["A", "B"])
        #expect(p.snapshot?.goal == "Do the job")
        #expect(p.snapshot?.steps.count == 5)
        #expect(!p.isRunning)
    }

    @Test func anotherJobReplacesAStoppedPlanInsteadOfRestartingIt() throws {
        let p = try planner()
        p.pause()
        p.userSpoke("book a table for two")
        // More steps for the stopped job are still added to it.
        _ = try p.set(goal: "Do the job", steps: ["Step 2", "Step 4"])
        #expect(p.snapshot?.steps.count == 4)
        #expect(try p.set(goal: "Book a table", steps: ["Open the site", "Pick a time"]).contains("Do the job"))
        #expect(p.snapshot?.goal == "Book a table")
        _ = try p.done(evidence: "seen")
        #expect(p.snapshot?.steps.map(\.text) == ["Open the site", "Pick a time"])
        #expect(p.snapshot?.label == "Step 2 of 2")
    }

    @Test func aStepDoneInFlightDuringAStopDoesNotRestartThePlan() throws {
        let p = try planner()
        p.pause()
        _ = try p.done(evidence: "seen")
        #expect(!p.isRunning)
        p.userSpoke("the second account")
        _ = try p.done(evidence: "seen")
        #expect(p.isRunning)
    }

    @Test func glideCarriesAStepOnThreeTimesThenAsks() throws {
        let p = try planner()
        for _ in 0..<TaskPlan.continuesPerStep {
            #expect(p.afterTurn(reply: "Working on it.", screenUnchanged: false) == .carryOn)
            p.turnStarted()
        }
        #expect(isAsk(p.afterTurn(reply: "Working on it.", screenUnchanged: false)))
        #expect(!p.isRunning)
    }

    @Test func aFinishedStepGivesTheNextOneItsOwnContinues() throws {
        let p = try planner()
        for _ in 0..<TaskPlan.continuesPerStep {
            #expect(p.afterTurn(reply: "", screenUnchanged: false) == .carryOn)
            p.turnStarted()
        }
        _ = try p.done(evidence: "seen")
        #expect(p.afterTurn(reply: "", screenUnchanged: false) == .carryOn)
    }

    @Test func aStepThatFailsAgainOnAnUnchangedScreenAsks() throws {
        let p = try planner()
        #expect(isAsk(p.afterTurn(reply: "", screenUnchanged: true)))
    }

    @Test func anUnchangedScreenAfterProgressIsFine() throws {
        let p = try planner()
        _ = try p.done(evidence: "seen")
        #expect(p.afterTurn(reply: "", screenUnchanged: true) == .carryOn)
    }

    @Test func aStepThatMayHaveSentIsNotRepeated() throws {
        let p = try planner()
        p.riskTaken()
        #expect(isAsk(p.afterTurn(reply: "", screenUnchanged: false)))
    }

    @Test func aSentStepThatWasMarkedDoneCarriesOn() throws {
        let p = try planner()
        p.riskTaken()
        _ = try p.done(evidence: "sent")
        #expect(p.afterTurn(reply: "", screenUnchanged: false) == .carryOn)
    }

    @Test func aSendForTheNextStepAfterADoneStepIsNotRepeated() throws {
        let p = try planner()
        _ = try p.done(evidence: "seen")
        p.riskTaken()
        #expect(isAsk(p.afterTurn(reply: "", screenUnchanged: false)))
    }

    @Test func aQuestionWaitsForTheUser() throws {
        let p = try planner()
        #expect(p.afterTurn(reply: "Which account?", screenUnchanged: false) == .finish)
        #expect(!p.isRunning)
        #expect(p.isOpen)
        p.userSpoke("the second one")
        #expect(!p.isRunning)
        p.userSpoke("yes, go ahead")
        #expect(p.isRunning)
    }

    @Test func aNoToCarryingOnKeepsThePlanWaiting() throws {
        let p = try planner()
        p.riskTaken()
        #expect(isAsk(p.afterTurn(reply: "", screenUnchanged: false)))
        for answer in ["No, don't continue", "do not carry on", "stop, I will check it", "nahi, ruk jao, keep it"] {
            p.userSpoke(answer)
            #expect(!p.isRunning, "\(answer)")
        }
        p.userSpoke("Resume the unfinished plan. Check the screen first and skip any step that already took effect. Carry on.")
        #expect(p.isRunning)
    }

    @Test func aBlockedStepAsksAndTheAnswerUnblocksIt() throws {
        let p = try planner()
        _ = try p.blocked(why: "a login is needed")
        #expect(p.afterTurn(reply: "", screenUnchanged: false) == .ask("Step 1 needs you: a login is needed. How should I go on?"))
        p.userSpoke("done, carry on")
        #expect(p.snapshot?.steps[0].state == .todo)
    }

    @Test func glideStopsCarryingOnAnHourAfterTheUserLastSpoke() throws {
        let p = try planner()
        clock.time += TaskPlan.wallClock
        #expect(isAsk(p.afterTurn(reply: "", screenUnchanged: false)))
        p.userSpoke("continue")
        #expect(p.afterTurn(reply: "", screenUnchanged: false) == .carryOn)
    }

    @Test func aStopMeansNoMoreContinues() throws {
        let p = try planner()
        p.pause()
        #expect(p.afterTurn(reply: "", screenUnchanged: false) == .finish)
    }

    @Test func aFinishedPlanIsClosed() throws {
        let p = try planner(steps: 2)
        _ = try p.done(evidence: "a")
        _ = try p.done(evidence: "b")
        #expect(throws: GlideError.self) { try p.done(evidence: "c") }
        #expect(p.afterTurn(reply: "All done.", screenUnchanged: false) == .finish)
        #expect(p.snapshot == nil)
    }

    @Test func anOpenPlanSurvivesARestartButNeverResumesByItself() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("glide-plan-\(UUID().uuidString)/plan.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let p = try planner(file: file)
        _ = try p.done(evidence: "seen")
        let again = Planner(file: file)
        #expect(again.snapshot?.label == "Step 2 of 3")
        #expect(!again.isRunning)
        #expect(again.afterTurn(reply: "", screenUnchanged: false) == .finish)
        again.discard()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func thePlanBlockIsShortAndOnlyThereWithAPlan() throws {
        #expect(Planner().block == nil)
        let p = Planner()
        _ = try p.set(goal: String(repeating: "g", count: 500), steps: (1...40).map { "\($0) " + String(repeating: "s", count: 300) })
        let block = try #require(p.block)
        #expect(block.contains("Now step 1"))
        #expect(block.count < 700)
    }

    @Test func opusPlanPlansOnOpusAndRunsOnSonnet() {
        #expect(ModelTier.cliModel(ModelTier.opusPlan, planOpen: false) == "opus")
        #expect(ModelTier.cliModel(ModelTier.opusPlan, planOpen: true) == "sonnet")
        #expect(ModelTier.cliModel("haiku", planOpen: true) == "haiku")
    }
}
