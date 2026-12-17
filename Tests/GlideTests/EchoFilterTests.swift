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

    @Test func nothingSpokenOrHeardIsNotEcho() {
        #expect(!EchoFilter.isEcho("your next meeting", spoken: ""))
        #expect(!EchoFilter.isEcho("...", spoken: spoken))
    }
}
