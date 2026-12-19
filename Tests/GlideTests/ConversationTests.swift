import Foundation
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

    @Test(arguments: ["start dictation", "Glide, take dictation.", "Okay, let me dictate", "I’ll dictate"])
    func startsDictation(text: String) {
        #expect(Dictation.command(text, dictating: false) == .start)
    }

    @Test(arguments: [
        ("Send it.", Dictation?.some(.send)), ("send", .some(.send)), ("stop dictating", .some(.end)),
        ("please send it to me by Friday", nil), ("I told them to stop typing so loudly", nil), ("start dictation", nil),
    ])
    func onlyWholeCommandsCountWhileDictating(text: String, expected: Dictation?) {
        #expect(Dictation.command(text, dictating: true) == expected)
    }

    @Test func ordinaryRequestsDoNotStartDictation() {
        #expect(Dictation.command("write a reply saying I'll dictate the rest tomorrow", dictating: false) == nil)
    }

    @Test func speakingLastsUntilAMomentAfterTheLastWord() {
        let activity = SpeechActivity()
        let t = Date()
        activity.heard(at: t)
        #expect(activity.isTalking(at: t + 1))
        #expect(!activity.isTalking(at: t + 2))
        #expect(activity.heard(within: 60, of: t + 59))
        #expect(!activity.heard(within: 60, of: t + 61))
    }

    @Test(arguments: [("return", true), ("cmd+return", true), ("enter", true), ("shift+return", false), ("cmd+t", false)])
    func whichKeysSubmit(combo: String, expected: Bool) {
        #expect(CarefulDesktop.submits(combo) == expected)
    }

    @Test func statusSaysTaskStepTimeAndWhatIsWaiting() {
        #expect(statusReply(task: "(heard hands-free) find the March report", step: "Opening the folder", seconds: 75, queued: 2)
            == "Working on: find the March report\nRight now: Opening the folder\n1 min 15 s so far\n2 more requests waiting")
        #expect(statusReply(task: "(spoken) rename it", step: nil, seconds: 8, queued: 0) == "Working on: rename it\n8 seconds so far")
    }
}
