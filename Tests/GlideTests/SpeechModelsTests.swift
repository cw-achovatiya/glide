import AVFoundation
import Foundation
import Testing
@testable import Glide

private let speech: [Float] = (0..<16_000).map { 0.2 * sinf(Float($0) * 0.1) }

struct SpeechServiceTests {
    private func service(timeout: TimeInterval = 2, _ run: @escaping Transcribe) -> SpeechService {
        SpeechService(root: FileManager.default.temporaryDirectory, timeout: timeout) { _, _ in run }
    }

    private func ready(_ s: SpeechService) async throws {
        try await s.verify(.parakeet)
        await s.use(.parakeet)
    }

    @Test func usesTheModelsText() async throws {
        let s = service { samples in samples.allSatisfy { $0 == 0 } ? "" : "open the report" }
        try await ready(s)
        #expect(await s.text(for: speech, builtIn: "open the rapport") == "open the report")
    }

    @Test func builtInTextUntilAModelIsReady() async {
        let s = service { _ in "never" }
        #expect(await s.text(for: speech, builtIn: "what macOS heard") == "what macOS heard")
    }

    @Test func builtInTextWhenTheModelFails() async throws {
        let s = service { samples in
            if samples.allSatisfy({ $0 == 0 }) { return "" }
            throw GlideError("boom")
        }
        try await ready(s)
        #expect(await s.text(for: speech, builtIn: "what macOS heard") == "what macOS heard")
    }

    @Test func builtInTextWhenTheModelIsTooSlow() async throws {
        let s = service(timeout: 0.2) { samples in
            if samples.allSatisfy({ $0 == 0 }) { return "" }
            try await Task.sleep(nanoseconds: 5_000_000_000)
            return "late"
        }
        try await ready(s)
        #expect(await s.text(for: speech, builtIn: "what macOS heard") == "what macOS heard")
    }

    @Test func aModelThatIgnoresCancellationDoesNotHoldUpTheWords() async throws {
        let s = service(timeout: 0.2) { samples in
            if samples.allSatisfy({ $0 == 0 }) { return "" }
            return await withCheckedContinuation { c in
                DispatchQueue.global().asyncAfter(deadline: .now() + 8) { c.resume(returning: "late") }
            }
        }
        try await ready(s)
        let start = Date()
        #expect(await s.text(for: speech, builtIn: "what macOS heard") == "what macOS heard")
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func silenceIsNeverSentToAModel() async throws {
        let s = service { samples in samples.allSatisfy { $0 == 0 } ? "" : "Thank you." }
        try await ready(s)
        #expect(await s.text(for: [Float](repeating: 0.001, count: 32_000), builtIn: "") == "")
    }

    @Test func switchingBackToBuiltInStopsUsingTheModel() async throws {
        let s = service { _ in "model" }
        try await ready(s)
        await s.use(.apple)
        #expect(await s.text(for: speech, builtIn: "built in") == "built in")
    }
}

struct SpeakerTests {
    @Test(arguments: [
        ("You have two meetings.", "(spoken) what's on today", false, "You have two meetings."),
        ("Which file should I open?", "(heard hands-free) open the file", true, "Which file should I open?"),
        ("Opened Chrome.", "(spoken) open chrome", true, nil),
        ("You have two meetings.", "what's on today", false, nil),
    ] as [(String, String, Bool, String?)])
    func talksOnlyWhenItHelps(reply: String, request: String, acted: Bool, expected: String?) {
        #expect(Speaker.line(for: reply, request: request, acted: acted, enabled: true) == expected)
    }

    @Test func quietWhenSwitchedOff() {
        #expect(Speaker.line(for: "Hello.", request: "(spoken) hi", acted: false, enabled: false) == nil)
    }
}

struct SpeechAudioTests {
    private func buffer(seconds: Double, rate: Double) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * rate))!
        b.frameLength = b.frameCapacity
        for i in 0..<Int(b.frameLength) { b.floatChannelData![0][i] = 0.2 * sinf(Float(i) * 0.05) }
        return b
    }

    @Test func resamplesMicrophoneAudioTo16k() {
        let audio = SpeechAudio()
        audio.speechStarted()
        for _ in 0..<10 { audio.append(buffer(seconds: 0.1, rate: 48_000)) }
        #expect(abs(audio.take().count - 16_000) < 800)
    }

    @Test func keepsOnlyALeadInUntilSomeoneSpeaks() {
        let audio = SpeechAudio()
        for _ in 0..<60 { audio.append(buffer(seconds: 0.5, rate: 16_000)) }
        #expect(audio.take().count <= 16_000 * 4 + 800)
    }

    @Test func keepsTheWholeUtteranceOnceSpeechStarts() {
        let audio = SpeechAudio()
        audio.speechStarted()
        for _ in 0..<40 { audio.append(buffer(seconds: 0.5, rate: 16_000)) }
        #expect(audio.take().count > 16_000 * 19)
    }

    @Test func anUtteranceTooLongToKeepWholeIsNotHandedToAModel() {
        let audio = SpeechAudio()
        audio.speechStarted()
        for _ in 0..<130 { audio.append(buffer(seconds: 1, rate: 16_000)) }
        #expect(audio.take().isEmpty)
    }

    @Test func takingLeavesNothingBehind() {
        let audio = SpeechAudio()
        audio.append(buffer(seconds: 0.5, rate: 16_000))
        _ = audio.take()
        #expect(audio.take().isEmpty)
    }

    @Test(arguments: [
        ("[BLANK_AUDIO]", ""), ("<|startoftranscript|> Open the file. <|endoftext|>", "Open the file."),
        ("(music)  scroll   down", "scroll down"), ("क्रोम खोलो", "क्रोम खोलो"),
    ])
    func cleansModelMarkers(raw: String, expected: String) {
        #expect(SpeechAudio.clean(raw) == expected)
    }
}

@MainActor
struct SpeechModelStoreTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("glide-models-\(UUID().uuidString)")
    private let defaults = UserDefaults(suiteName: "glide-test-\(UUID().uuidString)")!

    private func store(download: @escaping SpeechModelStore.Downloader = { _, _, _ in },
                       load: @escaping SpeechModelStore.Loader = { _, _ in { _ in "" } }) -> SpeechModelStore {
        SpeechModelStore(root: root, defaults: defaults, download: download, load: load)
    }

    private func wait(_ s: SpeechModelStore, until done: (SpeechModelStore.State) -> Bool) async throws {
        for _ in 0..<200 where !done(s.state(.parakeet)) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @Test func startsOnBuiltInWithNothingDownloaded() {
        let s = store()
        #expect(s.selected == .apple)
        #expect(s.state(.apple) == .installed)
        #expect(s.state(.whisperTurbo) == .notInstalled)
    }

    @Test func installingSelectsTheModelAndSurvivesARestart() async throws {
        let s = store()
        s.install(.parakeet)
        try await wait(s) { $0 == .installed }
        #expect(s.selected == .parakeet)
        #expect(store().selected == .parakeet)
    }

    @Test func aFailedDownloadLeavesNothingAndCanBeRetried() async throws {
        let s = store(download: { _, _, _ in throw URLError(.notConnectedToInternet) })
        s.install(.parakeet)
        try await wait(s) { if case .failed = $0 { return true }; return false }
        #expect(s.state(.parakeet) == .failed("No internet connection."))
        #expect(s.selected == .apple)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("parakeet").path))
    }

    @Test func aModelThatDownloadsButWillNotLoadIsNotInstalled() async throws {
        let s = store(load: { _, _ in throw GlideError("corrupt") })
        s.install(.parakeet)
        try await wait(s) { if case .failed = $0 { return true }; return false }
        #expect(s.selected == .apple)
        #expect(store().state(.parakeet) == .notInstalled)
    }

    @Test func cancellingGoesBackToNotInstalled() async throws {
        let s = store(download: { _, _, _ in try await Task.sleep(nanoseconds: 30_000_000_000) })
        s.install(.parakeet)
        try await Task.sleep(nanoseconds: 100_000_000)
        s.cancel(.parakeet)
        try await wait(s) { $0 == .notInstalled }
        #expect(s.state(.parakeet) == .notInstalled)
    }

    @Test func deletingTheModelInUseFallsBackToBuiltIn() async throws {
        let s = store()
        s.install(.parakeet)
        try await wait(s) { $0 == .installed }
        s.delete(.parakeet)
        #expect(s.selected == .apple)
        #expect(s.state(.parakeet) == .notInstalled)
    }
}

struct PersonalWordsTests {
    @Test func theListIsOneEntryPerLineOrCommaEachOnce() {
        #expect(Prefs.words(in: "Priya\n  Springfield, theek hai\n\npriya\n") == ["Priya", "Springfield", "theek hai"])
        #expect(Prefs.words(in: (1...150).map(String.init).joined(separator: "\n")).count == 100)
    }

    @Test func whisperWritingTheListBackOutOfSilenceIsDropped() {
        let list = ["Priya", "Springfield", "theek hai"]
        #expect(SpeechAudio.repeatsPrompt("Priya, Springfield, theek hai.", words: list))
        #expect(!SpeechAudio.repeatsPrompt("Priya", words: list))
        #expect(!SpeechAudio.repeatsPrompt("call Priya in Springfield", words: list))
        #expect(!SpeechAudio.repeatsPrompt("Priya Springfield", words: []))
    }
}
