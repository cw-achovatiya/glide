import Testing
@testable import Glide

struct ConfirmReplyTests {
    @Test(arguments: ["Yes.", "go ahead", "Okay!", "haan karo", "हाँ", "Don't do it"])
    func plainAnswersAreUnderstood(_ text: String) {
        #expect(ConfirmReply(text) == (text.hasPrefix("Don") ? .no : .yes))
    }

    @Test(arguments: ["yes but change the subject first", "no, send it to Rahul", "what will it cost", ""])
    func anythingMoreThanAnAnswerIsNotOne(_ text: String) {
        #expect(ConfirmReply(text) == nil)
    }
}
