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
        let first = [streak.missed(), streak.missed()]
        #expect(first == [false, false])
        streak.heard()
        let second = [streak.missed(), streak.missed(), streak.missed()]
        #expect(second == [false, false, true])
    }

    @Test func aDeviceChangeSoonAfterEchoCancellationStartedTurnsItOff() {
        #expect(Listener.echoCancellationKeepsRebuilding(active: true, sinceStart: 3))
        #expect(!Listener.echoCancellationKeepsRebuilding(active: true, sinceStart: 60))
        #expect(!Listener.echoCancellationKeepsRebuilding(active: false, sinceStart: 3))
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
