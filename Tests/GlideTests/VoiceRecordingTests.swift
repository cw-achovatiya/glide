import AVFoundation
import Foundation
import Testing
@testable import Glide

/// Push-to-talk's recording from start to finish, with a stand-in for the microphone and a private backup folder.
@MainActor
struct VoiceRecordingTests {
    private func voice(_ microphone: @escaping () throws -> AVAudioFormat = { SpeechAudio.format }) -> Voice {
        Voice(backup: AudioBackup(folder: TestSetup.workdir(), keep: { 0 }), testMicrophone: microphone)
    }

    @Test func talkingAgainWhileTheLastWordsAreAwaitedLosesNeitherRecording() async throws {
        let v = voice()
        try v.start { _ in }
        v.heard("open my calendar", segmentDone: false)
        let first = Task { await v.finish() }
        // Long enough for finish() to be waiting, well under its 0.9 s.
        try await Task.sleep(nanoseconds: 200_000_000)
        try v.start { _ in }
        v.heard("and my mail", segmentDone: false)
        #expect(await first.value == "open my calendar")
        #expect(await v.finish() == "and my mail")
    }

    @Test func cancellingWhileTheLastWordsAreAwaitedReturnsNothing() async throws {
        let v = voice()
        try v.start { _ in }
        v.heard("open my calendar", segmentDone: false)
        let first = Task { await v.finish() }
        try await Task.sleep(nanoseconds: 200_000_000)
        v.cancel()
        #expect(await first.value.isEmpty)
    }

    @Test func aMicrophoneThatDoesNotComeBackIsReportedAndTheWordsAreKept() async throws {
        var plugged = true
        let v = voice {
            guard plugged else { throw GlideError("No microphone found") }
            return SpeechAudio.format
        }
        var lost = 0
        v.onMicrophoneLost = { lost += 1 }
        try v.start { _ in }
        v.heard("write to the team", segmentDone: false)
        plugged = false
        v.restartEngine()
        #expect(lost == 0, "one more try comes first")
        #expect(await TestSetup.until(10) { lost == 1 })
        #expect(await v.finish() == "write to the team")
    }

    private func sound(_ level: Float = 0.3, seconds: Double = 0.1) throws -> AVAudioPCMBuffer {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: SpeechAudio.format, frameCapacity: AVAudioFrameCount(seconds * SpeechAudio.rate)))
        buffer.frameLength = buffer.frameCapacity
        let data = try #require(buffer.floatChannelData?[0])
        for i in 0..<Int(buffer.frameLength) { data[i] = level * sinf(Float(i) * 0.1) }
        return buffer
    }

    @Test func talkingAgainRightAfterLettingGoLosesNeitherRecording() async throws {
        let v = Voice(backup: AudioBackup(folder: TestSetup.workdir(), keep: { 0 }), tail: 0.5, testMicrophone: { SpeechAudio.format })
        try v.start { _ in }
        v.heard("open my calendar", segmentDone: false)
        let first = Task { await v.finish() }
        try await Task.sleep(nanoseconds: 100_000_000)
        try v.start { _ in }
        v.heard("and my mail", segmentDone: false)
        #expect(await first.value == "open my calendar")
        #expect(await v.finish() == "and my mail")
    }

    @Test func firstSoundIsToldOncePerRecordingAndNeverForAnOldOne() async throws {
        let v = voice()
        var sounds = 0
        v.onFirstSound = { sounds += 1 }
        try v.start { _ in }
        let intake = v.intake(), old = v.takes
        intake(try sound())
        intake(try sound())
        #expect(await TestSetup.until(2) { sounds == 1 })
        v.cancel()
        try v.start { _ in }
        v.soundCameIn(take: old)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(sounds == 1)
        v.cancel()
    }

    @Test func aMicrophoneThatStaysSilentIsReported() async throws {
        let v = voice()
        var silent = 0
        v.onSilent = { silent += 1 }
        try v.start { _ in }
        #expect(await TestSetup.until(8) { silent == 1 })
        v.cancel()
    }

    @Test func aMicrophoneThatStopsInTheMiddleIsRestarted() async throws {
        var opened = 0
        let v = voice {
            opened += 1
            return SpeechAudio.format
        }
        try v.start { _ in }
        v.intake()(try sound())
        #expect(await TestSetup.until(8) { opened == 2 })
        v.cancel()
    }

    @Test func aPassFromTheLastPauseIsUsedUnlessMoreWasSaid() async throws {
        let store = SpeechModelStore(root: TestSetup.workdir(), defaults: TestSetup.defaults(), freeSpace: { _ in nil },
                                     download: { _, _, _ in }, load: { _, _ in { samples in "heard \(samples.count / 16_000) s" } }, log: { _ in })
        store.install(.parakeet)
        #expect(await TestSetup.until(5) { store.selected == .parakeet && store.state(.parakeet) == .installed })
        for more in [false, true] {
            let v = Voice(backup: AudioBackup(folder: TestSetup.workdir(), keep: { 0 }), models: store, tail: 0,
                          testMicrophone: { SpeechAudio.format })
            try v.start { _ in }
            let intake = v.intake()
            for _ in 0..<12 { intake(try sound()) }
            for _ in 0..<4 { intake(try sound(0.002)) }
            // The pass takes the samples as they are when the pause is noticed, on the main thread.
            try await Task.sleep(nanoseconds: 200_000_000)
            for _ in 0..<10 { intake(try sound(more ? 0.3 : 0.002)) }
            #expect(await v.finish() == (more ? "heard 2 s" : "heard 1 s"))
        }
    }

    @Test func aSoftWordEndsAPauseAndAQuietRoomDoesNot() {
        var pause = SpeechPause()
        func add(_ level: Float, _ seconds: Double) -> Bool {
            (0..<Int(seconds * 20)).map { _ in pause.add(level, seconds: 0.05) }.contains(true)
        }
        #expect(!add(0.004, 1), "nothing was said yet")
        #expect(!add(0.3, 1))
        #expect(add(0.004, 0.4))
        let noticed = pause.stretch
        #expect(!add(0.006, 1), "once in each pause")
        #expect(pause.stretch == noticed)
        #expect(!add(0.03, 0.1))
        #expect(pause.stretch != noticed)
    }

    @Test func savedAudioIsTriedWhenRecognitionStoppedEarly() {
        #expect(Voice.needsSavedAudio(final: "write to", heard: "write to", cutShort: true))
        #expect(!Voice.needsSavedAudio(final: "write to", heard: "write to", cutShort: false))
        // A speech model heard the whole recording.
        #expect(!Voice.needsSavedAudio(final: "write to the team", heard: "write to", cutShort: true))
        #expect(Voice.needsSavedAudio(final: "", heard: "", cutShort: false))
    }

    @Test func aLongRecordingDoesNotReadAsADeadMicrophone() {
        #expect(Voice.audioNote([], heard: "a long dictation") == "over 2 min, live copy dropped")
        #expect(Voice.audioNote([], heard: "").contains("loudest 0.000"))
    }
}
