import Testing
@testable import Glide

struct NoiseFloorTests {
    private func feed(_ floor: inout NoiseFloor, level: Float, seconds: Int) {
        for _ in 0..<(seconds * 2) { floor.add(level, seconds: 0.5) }
    }

    @Test func quietRoomUsesTheMinimum() {
        var floor = NoiseFloor()
        #expect(floor.speechLevel == 0.05)
        feed(&floor, level: 0.01, seconds: 10)
        #expect(floor.speechLevel == 0.05)
    }

    @Test func noisyRoomRaisesTheLevelAndSpeechDoesNot() {
        var floor = NoiseFloor()
        feed(&floor, level: 0.1, seconds: 30)
        #expect(abs(floor.speechLevel - 0.3) < 0.001)
        feed(&floor, level: 0.8, seconds: 5)
        #expect(abs(floor.speechLevel - 0.3) < 0.001)
        // The room got quieter: within about 30 seconds the old background is forgotten.
        feed(&floor, level: 0.01, seconds: 31)
        #expect(floor.speechLevel == 0.05)
    }

    /// Levels end at 1, so a limit of three times the background could never be reached.
    @Test(arguments: [0.4, 0.8] as [Float]) func speechCanStillBeHeardInALoudRoom(background: Float) {
        var floor = NoiseFloor()
        feed(&floor, level: background, seconds: 30)
        #expect(floor.speechLevel > background)
        #expect(floor.speechLevel < 1)
    }

    @Test(arguments: [
        ("Untertitel der Amara.org-Community", true),
        ("Thanks for watching!", true),
        ("(coughing)", true),
        ("*Musik* ♪", true),
        ("la la la la la", true),
        ("Thank you.", false),
        ("Thanks for watching the kids today", false),
        ("Send it (the draft) to Priya", false),
        ("no no no", false),
        ("5", false),
    ] as [(String, Bool)])
    func textMadeUpFromNothingIsRecognised(text: String, invented: Bool) {
        #expect(SpeechAudio.isInvented(text) == invented)
    }

    @Test func noiseHallucinationsAreRecognised() {
        #expect(SpeechAudio.isNoiseHallucination("Thank you."))
        #expect(SpeechAudio.isNoiseHallucination(" . "))
        #expect(SpeechAudio.isNoiseHallucination("you"))
        #expect(!SpeechAudio.isNoiseHallucination("thank you, now open mail"))
    }
}
