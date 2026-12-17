import Testing
@testable import Glide

struct SpokenSummaryTests {
    private func say(_ reply: String, sentences: Int = 2, acted: Bool = false) -> String? {
        Speaker.line(for: reply, request: "(spoken) tell me", acted: acted, enabled: true, sentences: sentences)
    }

    @Test func keepsOnlyTheFirstSentences() {
        #expect(say("One. Two! Three? Four.") == "One. Two!")
        #expect(say("One. Two. Three.", sentences: 1) == "One.")
    }

    @Test func zeroReadsEverything() {
        #expect(say("One. Two. Three. Four. Five.", sentences: 0) == "One. Two. Three. Four. Five.")
    }

    @Test func aClosingQuestionIsAlwaysSpoken() {
        #expect(say("Found three files. They are old. They are big. Delete them?") == "Found three files. Delete them?")
        #expect(say("Found three files. They are old. Delete them?", sentences: 1) == "Found three files. Delete them?")
        #expect(say("Found it. Open it?", acted: true) == "Found it. Open it?")
    }

    @Test func markdownAndLinksAreStripped() {
        #expect(say("It's **ready** at [the docs](https://x.com/a). See https://y.com too.") == "It's ready at the docs. See a link too.")
    }

    @Test func aListOrCodeGetsOneSentence() {
        #expect(say("Here is the fix.\n```swift\nlet a = 1\n```\nIt compiles now.") == "Here is the fix.")
        #expect(say("You have three meetings:\n- Standup at ten\n- Review at two", sentences: 4) == "You have three meetings:")
    }

    @Test func hindiDandaSplits() {
        #expect(say("आज दो मीटिंग हैं। पहली दस बजे है। दूसरी दो बजे है।") == "आज दो मीटिंग हैं। पहली दस बजे है।")
    }

    @Test func quietWhenNotAskedByVoice() {
        #expect(Speaker.line(for: "One.", request: "typed request", acted: false, enabled: true, sentences: 2) == nil)
        #expect(Speaker.line(for: "One.", request: nil, acted: false, enabled: true, sentences: 2) == nil)
        #expect(say("Opened Chrome.", acted: true) == nil)
    }
}
