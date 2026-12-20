import Foundation
import Testing
@testable import Glide

struct BargeInTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    private func troubled(_ trouble: inout EchoTrouble, at seconds: [TimeInterval]) {
        for s in seconds { _ = trouble.dropped(at: start + s, voiceProcessing: false) }
    }

    @Test func hearingItselfClearsAfterTwoQuietMinutes() {
        var trouble = EchoTrouble()
        troubled(&trouble, at: [0, 5, 10])
        #expect(trouble.on)
        let early = trouble.clears(at: start + 129, outputPrivate: false, voiceProcessing: false)
        #expect(!early && trouble.on)
        let late = trouble.clears(at: start + 130, outputPrivate: false, voiceProcessing: false)
        #expect(late && !trouble.on)
        // It starts again only with three new drops.
        troubled(&trouble, at: [131, 132])
        #expect(!trouble.on)
    }

    @Test func hearingItselfClearsOnHeadphonesOrEchoCancellation() {
        var trouble = EchoTrouble()
        troubled(&trouble, at: [0, 1, 2])
        let headphones = trouble.clears(at: start + 3, outputPrivate: true, voiceProcessing: false)
        #expect(headphones)
        troubled(&trouble, at: [4, 5, 6])
        let cancelled = trouble.clears(at: start + 7, outputPrivate: false, voiceProcessing: true)
        #expect(cancelled)
    }

    @Test func echoDropsDoNotCountWithEchoCancellation() {
        var trouble = EchoTrouble()
        _ = trouble.dropped(at: start, voiceProcessing: true)
        _ = trouble.dropped(at: start + 1, voiceProcessing: true)
        #expect(!trouble.on && !trouble.cancellationFailing)
        // A third drop means echo cancellation is not working; the app then falls back without it.
        _ = trouble.dropped(at: start + 2, voiceProcessing: true)
        #expect(!trouble.on && trouble.cancellationFailing)
        // Once it is off, drops start the trouble as before.
        let started = trouble.dropped(at: start + 3, voiceProcessing: false)
        #expect(started && trouble.on)
    }

    @Test func echoCancellationOnlyOnSpeakersAndNotAfterItFailed() {
        #expect(Listener.usesVoiceProcessing(allowed: true, outputPrivate: false, failedBefore: false, otherMicrophone: false))
        #expect(!Listener.usesVoiceProcessing(allowed: true, outputPrivate: true, failedBefore: false, otherMicrophone: false))
        #expect(!Listener.usesVoiceProcessing(allowed: true, outputPrivate: false, failedBefore: true, otherMicrophone: false))
        #expect(!Listener.usesVoiceProcessing(allowed: true, outputPrivate: false, failedBefore: false, otherMicrophone: true))
        #expect(!Listener.usesVoiceProcessing(allowed: false, outputPrivate: false, failedBefore: false, otherMicrophone: false))
    }

    /// Feeds 20 ms buffers; returns the second at which the onset fired, if it did.
    private func onset(_ onset: inout VoiceOnset, _ levels: [(level: Float, seconds: Double)], from: Double = 0) -> Double? {
        var t = from
        for part in levels {
            for _ in 0..<Int((part.seconds / 0.02).rounded()) {
                t += 0.02
                if onset.add(part.level, seconds: 0.02, speechLevel: 0.05) { return t }
            }
        }
        return nil
    }

    @Test func talkingOverGlideFiresWithinAQuarterSecond() throws {
        var detector = VoiceOnset()
        // Glide's leftover echo, then the user's voice well above it.
        let echo = onset(&detector, [(0.06, 1)])
        #expect(echo == nil)
        let fired = try #require(onset(&detector, [(0.4, 0.5)], from: 1))
        #expect(fired - 1 <= 0.25)
    }

    @Test func glidesOwnEchoAndShortSoundsDoNotFire() {
        var detector = VoiceOnset()
        // Leftover echo that swings with Glide's words, a click and a short knock.
        let echo = onset(&detector, [(0.06, 1), (0.1, 0.3), (0.06, 0.5), (0.4, 0.04), (0.06, 0.5), (0.4, 0.12), (0.06, 1)])
        #expect(echo == nil)
        // Loud from the first moment is learned as Glide's echo, not taken for the user.
        var fresh = VoiceOnset()
        let loudStart = onset(&fresh, [(0.4, 0.3)])
        #expect(loudStart == nil)
    }

    @Test func aShortDipBetweenSyllablesDoesNotRestartTheCount() {
        var detector = VoiceOnset()
        _ = onset(&detector, [(0.06, 1)])
        let fired = onset(&detector, [(0.4, 0.12), (0.06, 0.02), (0.4, 0.12)], from: 1)
        #expect(fired != nil)
    }

    @Test func glidesVoiceFadesQuicklyWhenCutOff() {
        #expect(Speaker.cutInFade > 0 && Speaker.cutInFade <= 0.12)
    }
}
