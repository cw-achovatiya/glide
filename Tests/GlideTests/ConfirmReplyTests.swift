import Testing
@testable import Glide

struct ConfirmReplyTests {
    @Test(arguments: ["Yes.", "go ahead", "Okay!", "haan karo", "हाँ", "Don't do it"])
    func plainAnswersAreUnderstood(_ text: String) {
        #expect(ConfirmReply(text) == (text.hasPrefix("Don") ? .no : .yes))
    }

    @Test(arguments: ["Not now", "No, don't do it.", "Don't send it", "skip it"])
    func theCardsOwnWordsAndOtherRefusalsAreNo(_ text: String) {
        #expect(ConfirmReply(text) == .no)
    }

    @Test(arguments: ["yes but change the subject first", "no, send it to Rahul", "what will it cost", ""])
    func anythingMoreThanAnAnswerIsNotOne(_ text: String) {
        #expect(ConfirmReply(text) == nil)
    }

    @Test(arguments: [("Sí, por favor.", "es-MX", ConfirmReply.yes), ("D'accord !", "fr-FR", .yes), ("はい、お願いします。", "ja-JP", .yes),
                      ("Nein, danke", "de-DE", .no), ("Arrête-toi", "fr-FR", .no), ("取消", "zh-CN", .no), ("yes", "ko-KR", .yes)])
    func anAnswerInTheChosenLanguageIsUnderstood(_ text: String, _ language: String, _ expected: ConfirmReply) {
        #expect(ConfirmReply(text, language: language) == expected)
    }

    /// A word of another language must never approve something.
    @Test(arguments: [("sim", "en-US"), ("да", "fr-FR"), ("sí pero cambia el asunto", "es-ES")])
    func onlyAWholeAnswerInThatLanguageCounts(_ text: String, _ language: String) {
        #expect(ConfirmReply(text, language: language) == nil)
    }

    @Test func aStopWordOfTheChosenLanguageStops() {
        #expect(SpokenWords.isStop("arrête toi", language: "fr-FR"))
        #expect(!SpokenWords.isStop("para", language: "en-US"))
        #expect(!SpokenWords.isStop("para la música", language: "es-ES"))
    }
}
