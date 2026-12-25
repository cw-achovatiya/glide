import Testing
@testable import Glide

struct RecapAnswerTests {
    @Test func theNewestAnswerIsKeptWholeUntilAnotherFollows() throws {
        let draft = "Dear Priya,\n" + String(repeating: "Thank you for coming. ", count: 30) + "\nThe third point."
        var recap = Recap()
        recap.add(asked: "draft a thank-you note", answered: draft)
        #expect(recap.preface?.contains(draft) == true)
        recap.add(asked: "open mail", answered: "Done")
        let preface = try #require(recap.preface)
        #expect(!preface.contains("The third point."))
        #expect(preface.contains("Dear Priya,"))
        recap.add(asked: "write a book", answered: String(repeating: "a", count: 10_000))
        #expect((recap.preface?.count ?? 0) < 5_500)
    }
}
