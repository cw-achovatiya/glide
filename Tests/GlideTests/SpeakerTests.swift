import Foundation
import Testing
@testable import Glide

struct SpeakerStartTests {
    @Test func aSoundOutputThatNeverStartsIsGivenUpOn() async {
        let stuck = DispatchSemaphore(value: 0)
        let began = Date()
        let started = await Speaker.start(within: 0.2, on: DispatchQueue(label: "test.speaker")) { stuck.wait(timeout: .now() + 5) == .success }
        #expect(started == nil)
        #expect(Date().timeIntervalSince(began) < 4)
        stuck.signal()
    }

    @Test func playNeverRunsOnTheMainThread() async {
        let offMain = await Speaker.start(within: 5, on: DispatchQueue(label: "test.speaker")) { !Thread.isMainThread }
        #expect(offMain == true)
    }
}

struct SpeakerVoiceTests {
    @Test(arguments: [
        ("Dr. Rao is here. Call him.", ["Dr. Rao is here.", "Call him."]),
        ("Use a tool, e.g. Preview. Done.", ["Use a tool, e.g. Preview.", "Done."]),
        ("Pens, paper etc. are ready.", ["Pens, paper etc. are ready."]),
        ("Pens, paper etc. All ready.", ["Pens, paper etc.", "All ready."]),
        ("Is it done? No. Try again.", ["Is it done?", "No.", "Try again."]),
        ("It was J. Smith.", ["It was J. Smith."]),
        ("邮件已打开。要发送吗？", ["邮件已打开。", "要发送吗？"]),
        ("فتحت البريد. هل أرسله؟", ["فتحت البريد.", "هل أرسله؟"]),
    ])
    func abbreviationsDoNotEndASentence(text: String, expected: [String]) {
        #expect(Speaker.sentences(in: text) == expected)
    }

    @Test func aQuestionInAnotherScriptIsReadOutAfterAnAction() {
        #expect(Speaker.line(for: "邮件已打开。要发送吗？", request: "(spoken) mail", acted: true, enabled: true, sentences: 1) == "邮件已打开。 要发送吗？")    }

    private let samantha = Speaker.Voice(id: "samantha", language: "en-US", quality: 1)
    private let ava = Speaker.Voice(id: "ava", language: "en-US", quality: 3)
    private let amelie = Speaker.Voice(id: "amelie", language: "fr-CA", quality: 1)
    private let thomas = Speaker.Voice(id: "thomas", language: "fr-FR", quality: 1)
    private let robot = Speaker.Voice(id: "com.apple.eloquence.fr-FR.Eddy", language: "fr-FR", quality: 2)
    private let bells = Speaker.Voice(id: "bells", language: "en-US", quality: 3, novelty: true)

    private func pick(_ language: String, _ all: [Speaker.Voice], picked: String = "", region: String = "en-US") -> String? {
        Speaker.voice(for: language, in: all, picked: picked, region: region, usual: samantha)
    }

    @Test func theMacsOwnVoiceStaysUnlessABetterOneIsInstalled() {
        #expect(pick("en", [samantha, bells, robot]) == nil)
        #expect(pick("en", [samantha, bells, ava]) == "ava")
    }

    @Test func anotherLanguageGetsAVoiceOfItsOwn() {
        #expect(pick("fr", [samantha, amelie, thomas, robot], region: "fr-FR") == "thomas")
        #expect(pick("fr", [samantha, amelie], region: "fr-FR") == "amelie")
    }

    @Test func thePickedVoiceIsUsedOnlyForItsLanguage() {
        #expect(pick("en", [samantha, ava, thomas], picked: "samantha") == "samantha")
        #expect(pick("fr", [samantha, amelie, thomas], picked: "samantha", region: "fr-FR") == "thomas")
    }

    @Test(arguments: [
        ("Votre prochaine réunion est à quinze heures avec toute l'équipe.", "en-IN", "fr"),
        ("Your next meeting is at three with the whole design team.", "en-IN", "en"),
        ("Aapki agli meeting teen baje hai, kya main invite khol doon?", "hi-IN", "en"),
        ("Oui.", "en-IN", "en"),
        ("Oui.", "fr-FR", "fr"),
        ("आपकी मीटिंग तीन बजे है", "en-IN", "hi"),
    ])
    func theReplysLanguage(text: String, spoken: String, expected: String) {
        #expect(Speaker.language(of: text, spoken: spoken) == expected)
    }
}

@MainActor
struct SentenceAheadTests {
    @Test func theNextSentenceIsMadeOnceAndOneAtATime() async throws {
        var made: [String] = [], running = 0, most = 0
        let ahead = SentenceAhead { text in
            made.append(text)
            running += 1
            most = max(most, running)
            defer { running -= 1 }
            try await Task.sleep(nanoseconds: 50_000_000)
            return Data(text.utf8)
        }
        ahead.prepare("two")
        #expect(try await ahead.audio(for: "two") == Data("two".utf8))
        #expect(made == ["two"])
        ahead.prepare("three")
        #expect(try await ahead.audio(for: "four") == Data("four".utf8), "the reply was changed")
        #expect(most == 1)
    }
}
