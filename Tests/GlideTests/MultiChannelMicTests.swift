import AVFoundation
import Testing
@testable import Glide

struct MultiChannelMicTests {
    /// The shape echo cancellation gives: several unlabelled channels with the voice on the first.
    private func buffer(channels: Int) -> AVAudioPCMBuffer {
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))!
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
        buffer.frameLength = 4800
        for c in 0..<channels { memset(buffer.floatChannelData![c], 0, 4800 * MemoryLayout<Float>.size) }
        for i in 0..<4800 { buffer.floatChannelData![0][i] = 0.5 * sin(Float(i) * 0.06) }
        return buffer
    }

    @Test(arguments: [3, 7]) func speechModelHearsAMicrophoneWithManyChannels(channels: Int) {
        let audio = SpeechAudio()
        audio.append(buffer(channels: channels))
        #expect(audio.take().contains { abs($0) > 0.1 })
    }

    @Test func firstChannelKeepsTheVoice() throws {
        let mono = try #require(SpeechAudio.firstChannel(of: buffer(channels: 7)))
        #expect(mono.format.channelCount == 1 && mono.frameLength == 4800)
        #expect((0..<4800).contains { abs(mono.floatChannelData![0][$0]) > 0.1 })
    }

    @Test func threeWordlessInARowIsSuspiciousAndWordsStartOver() {
        var streak = WordlessStreak()
        let first = (0..<2).map { _ in streak.missed(voiceProcessing: true) }
        #expect(first == [.carryOn, .carryOn])
        streak.heard()
        let second = (0..<3).map { _ in streak.missed(voiceProcessing: true) }
        #expect(second == [.carryOn, .carryOn, .tryWithout])
    }

    @Test func echoCancellationComesBackWhenItWasNotTheCause() {
        var streak = WordlessStreak()
        _ = (0..<3).map { _ in streak.missed(voiceProcessing: true) }
        let without = (0..<3).map { _ in streak.missed(voiceProcessing: false) }
        #expect(without == [.carryOn, .carryOn, .restore])
        // Not suspected a second time.
        let after = (0..<6).map { _ in streak.missed(voiceProcessing: true) }
        #expect(after.allSatisfy { $0 == .carryOn })
    }

    @Test func wordlessSoundWithoutEchoCancellationNeverTurnsItOn() {
        var streak = WordlessStreak()
        let steps = (0..<6).map { _ in streak.missed(voiceProcessing: false) }
        #expect(steps.allSatisfy { $0 == .carryOn })
    }

    @Test func aDeviceChangeSoonAfterEchoCancellationStartedTurnsItOff() {
        #expect(Listener.echoCancellationKeepsRebuilding(active: true, sinceStart: 3))
        #expect(!Listener.echoCancellationKeepsRebuilding(active: true, sinceStart: 60))
        #expect(!Listener.echoCancellationKeepsRebuilding(active: false, sinceStart: 3))
    }

    /// What AVAudioEngine raises when the microphone changed after its format was read.
    @Test func anObjectiveCExceptionBecomesAnError() {
        #expect(throws: GlideError.self) {
            try catching { NSException(name: .invalidArgumentException, reason: "format mismatch").raise() }
        }
        #expect(throws: CancellationError.self) { try catching { throw CancellationError() } }
    }

    @Test func aMicrophoneCountsAsStoppedOnlyAfterItHasDelivered() {
        let pulse = MicrophonePulse()
        #expect(!pulse.stopped(at: 100))
        pulse.beat(at: 100)
        #expect(!pulse.stopped(at: 101))
        #expect(pulse.stopped(at: 103))
        pulse.reset()
        #expect(!pulse.stopped(at: 200))
    }

    @Test func thePickedMicrophoneWinsAndAMissingOneIsAutomatic() {
        let device: (String) -> AudioDeviceID? = { ["desk": 7, "headset": 9][$0] }
        func preferred(_ picked: String) -> AudioDeviceID? {
            AudioRoute.preferred(picked: picked, device: device, macDefault: 9) { 3 }
        }
        #expect(preferred("desk") == 7)
        #expect(preferred("headset") == nil, "already the Mac's own choice")
        #expect(preferred("unplugged") == 3)
        #expect(preferred("") == 3)
    }

    @Test(arguments: [
        ("Glide, open my mail", "open my mail"),
        ("Hey Glide open my mail", "open my mail"),
        ("open my mail, Glide.", "open my mail, Glide."),
        ("ग्लाइड, मेल खोलो", "मेल खोलो"),
        ("Glide", "Glide"),
        ("open my mail", nil),
        ("the gliders glide over the hills today", nil),
        ("glided home", nil),
    ] as [(String, String?)])
    func aRequestIsRecognisedByGlidesName(said: String, request: String?) {
        #expect(SpokenName.addressed(said) == request)
    }

    @Test func savedAudioFromManyChannelsIsNotSilent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glide-mic-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let backup = AudioBackup(folder: folder)
        backup.begin()
        backup.append(buffer(channels: 7))
        let url = try #require(backup.end())
        #expect(AudioBackup.samples(of: url)?.contains { abs($0) > 0.1 } == true)
    }
}
