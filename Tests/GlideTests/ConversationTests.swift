import Testing
@testable import Glide

struct ConversationTests {
    @Test func queuedRequestsRunInOrderOneTaskAtATime() {
        var q = TaskQueue()
        q.add("first")
        q.add("second")
        #expect(q.next(after: "Done.") == "first")
        #expect(q.next(after: "Done.") == "second")
        #expect(q.next(after: "Done.") == nil)
    }

    @Test func nothingStartsOnTopOfAQuestion() {
        var q = TaskQueue()
        q.add("first")
        #expect(q.next(after: "Which of the two files? ") == nil)
        #expect(q.next(after: "Renamed it.") == "first")
    }

    @Test func clearingDropsEverything() {
        var q = TaskQueue()
        q.add("first")
        q.clear()
        #expect(q.next(after: "Done.") == nil)
    }

    @Test func statusSaysTaskStepTimeAndWhatIsWaiting() {
        #expect(statusReply(task: "(heard hands-free) find the March report", step: "Opening the folder", seconds: 75, queued: 2)
            == "Working on: find the March report\nRight now: Opening the folder\n1 min 15 s so far\n2 more requests waiting")
        #expect(statusReply(task: "(spoken) rename it", step: nil, seconds: 8, queued: 0) == "Working on: rename it\n8 seconds so far")
    }
}
