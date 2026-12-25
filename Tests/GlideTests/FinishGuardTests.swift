import Testing
@testable import Glide

struct FinishGuardTests {
    @Test func aFinishThatBelongsToNoRunningTaskIsIgnored() {
        #expect(!FinishGuard.isStale(.finished("Done."), working: true, stopping: false))
        #expect(!FinishGuard.isStale(.stopped(byAgent: false), working: true, stopping: true), "the Stop being waited for")
        #expect(FinishGuard.isStale(.stopped(byAgent: false), working: false, stopping: false), "a second finish after Stop's fallback")
        #expect(FinishGuard.isStale(.finished("Done."), working: false, stopping: false))
        #expect(FinishGuard.isStale(.failed("Claude stopped"), working: false, stopping: false), "a late failure after a stop")
        #expect(FinishGuard.isStale(.stopped(byAgent: false), working: true, stopping: false), "a late Stop must not end the next task")
    }

    @Test func theAgentsOwnStopAndAReplyOfStoppedEndTheTask() {
        #expect(!FinishGuard.isStale(.stopped(byAgent: true), working: true, stopping: false), "the step limit ends the task")
        #expect(FinishGuard.isStale(.stopped(byAgent: true), working: false, stopping: false), "but not when no task runs")
        #expect(!FinishGuard.isStale(.finished("Stopped."), working: true, stopping: false), "a reply that says Stopped.")
        if case .finished(let text) = FinishGuard.ending(.stopped(byAgent: true)) {
            #expect(text == "Stopped.")
        } else {
            Issue.record("a stop ends the task as a finish")
        }
        #expect(!FinishGuard.isStale(.said("Stopped."), working: false, stopping: false), "only endings are guarded")
    }
}
