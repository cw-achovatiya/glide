import Testing
@testable import Glide

struct EchoFilterTests {
    let spoken = "Your next meeting is with the design team at 3 PM. Do you want me to open the invite?"

    @Test func ownWordsAreEcho() {
        #expect(EchoFilter.isEcho("your next meeting is with the design team", spoken: spoken))
        // Garbled and dropped words still count.
        #expect(EchoFilter.isEcho("next meeting is with the desire team at 3", spoken: spoken))
    }

    @Test func userSpeechIsNotEcho() {
        #expect(!EchoFilter.isEcho("stop", spoken: spoken))
        #expect(!EchoFilter.isEcho("wait, make it shorter", spoken: spoken))
        #expect(!EchoFilter.isEcho("what's the weather tomorrow", spoken: spoken))
    }

    @Test func wordsOutOfOrderAreNotEcho() {
        #expect(!EchoFilter.isEcho("invite open the team design", spoken: spoken))
    }

    @Test func shortRepliesAreNeverEcho() {
        #expect(!EchoFilter.isEcho("open the", spoken: spoken))
        #expect(!EchoFilter.isEcho("the invite", spoken: spoken))
    }

    @Test func devanagariSpeechMatchesRomanHeard() {
        #expect(EchoFilter.isEcho("krom kholo aur mail dekho", spoken: "क्रोम खोलो और मेल देखो"))
        #expect(!EchoFilter.isEcho("weather batao kal ka", spoken: "क्रोम खोलो और मेल देखो"))
    }

    @Test func cuttingInOnSpeakersNeedsAnInterruptionOrFourOwnWords() {
        #expect(Listener.cutsIn("stop", spoken: spoken, headphones: false))
        #expect(Listener.cutsIn("what's the weather tomorrow", spoken: spoken, headphones: false))
        // Glide's own words coming back, or a word it just said itself, are not the user.
        #expect(!Listener.cutsIn("open the invite", spoken: spoken, headphones: false))
        #expect(!Listener.cutsIn("okay opening", spoken: "Okay, opening your calendar now.", headphones: false))
        #expect(!Listener.cutsIn("send it", spoken: spoken, headphones: false))
    }

    @Test func cuttingInOnHeadphonesTakesTwoWords() {
        #expect(Listener.cutsIn("send it", spoken: spoken, headphones: true))
        #expect(!Listener.cutsIn("hmm", spoken: spoken, headphones: true))
        // A Bluetooth speaker counts as headphones, so Glide's own first words may come back.
        #expect(!Listener.cutsIn("your next", spoken: spoken, headphones: true))
        #expect(!Listener.cutsIn("okay", spoken: "Okay, opening your calendar now.", headphones: true))
        #expect(Listener.cutsIn("stop", spoken: spoken, headphones: true))
    }

    @Test func wordsSaidOverGlideSurviveAndPureEchoIsStillDropped() {
        let heard = "your next meeting is with the design team at 3 PM check the weather tomorrow"
        #expect(EchoFilter.isEcho(heard, spoken: spoken))
        #expect(Listener.withoutEcho(heard, spoken: spoken, bargedIn: false) == "check the weather tomorrow")
        #expect(Listener.withoutEcho(heard, spoken: spoken, bargedIn: true) == "check the weather tomorrow")
        #expect(Listener.withoutEcho("your next meeting is with the design team", spoken: spoken, bargedIn: false) == "")
        #expect(Listener.withoutEcho("next meeting is with the desire team at 3", spoken: spoken, bargedIn: true) == "")
    }

    @Test func nothingSpokenOrHeardIsNotEcho() {
        #expect(!EchoFilter.isEcho("your next meeting", spoken: ""))
        #expect(!EchoFilter.isEcho("...", spoken: spoken))
    }
}
