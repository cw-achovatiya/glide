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

    @Test func aModelTooSlowThreeTimesInARowIsToldOnce() async throws {
        let s = service(timeout: 0.05) { samples in
            if samples.allSatisfy({ $0 == 0 }) { return "" }
            try await Task.sleep(nanoseconds: 20_000_000_000)
            return "late"
        }
        try await ready(s)
        // A short clip, so its share of the time limit stays small.
        let clip = Array(speech.prefix(6_000))
        for _ in 0..<2 { _ = await s.text(for: clip, builtIn: "") }
        #expect(await s.takeNotice() == nil)
        _ = await s.text(for: clip, builtIn: "")
        #expect(await s.takeNotice()?.hasPrefix("Parakeet v3 is too slow on this Mac") == true)
        _ = await s.text(for: clip, builtIn: "")
        #expect(await s.takeNotice() == nil)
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

    @Test func aCourtesyIsDroppedOnlyWhenMacOSListenedAndHeardNothing() async throws {
        let s = service { samples in samples.allSatisfy { $0 == 0 } ? "" : "Thank you." }
        try await ready(s)
        #expect(await s.text(for: speech, builtIn: "") == "")
        #expect(await s.text(for: speech, builtIn: "thank you") == "Thank you.")
        #expect(await s.text(for: speech, builtIn: nil) == "Thank you.")
    }

    @Test(arguments: [(SpeechModel.whisperSmall, 32_000), (.parakeet, 16_000)])
    func whisperGetsASecondOfSilenceAtTheEnd(model: SpeechModel, samples: Int) async throws {
        let s = service { "\($0.count)" }
        try await s.verify(model)
        await s.use(model)
        #expect(await s.text(for: speech, builtIn: "") == "\(samples)")
    }

    @Test func cancellingEndsTheModelsWork() async throws {
        let ended = DispatchSemaphore(value: 0)
        let s = service(timeout: 30) { samples in
            if samples.allSatisfy({ $0 == 0 }) { return "" }
            defer { ended.signal() }
            try await Task.sleep(nanoseconds: 20_000_000_000)
            return "late"
        }
        try await ready(s)
        let pass = Task { await s.text(for: speech, builtIn: "") }
        try await Task.sleep(nanoseconds: 100_000_000)
        pass.cancel()
        #expect(await TestSetup.signalled(ended, within: 5))
        #expect(await pass.value == "")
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
final class SpeechModelStoreTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("glide-models-\(UUID().uuidString)")
    private let defaults = TestSetup.defaults()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func store(download: @escaping SpeechModelStore.Downloader = { _, _, _ in },
                       load: @escaping SpeechModelStore.Loader = { _, _ in { _ in "" } }) -> SpeechModelStore {
        SpeechModelStore(root: root, defaults: defaults, download: download, load: load, log: { _ in })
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

    @Test func aDownloadThatBrokeOffIsNotInstalledAndGoesOnFromWhereItStopped() async throws {
        let s = store(download: { _, folder, _ in
            let part = folder.appendingPathComponent("weights.partial")
            guard !FileManager.default.fileExists(atPath: part.path) else { return }
            try Data([1]).write(to: part)
            throw URLError(.notConnectedToInternet)
        })
        s.install(.parakeet)
        try await wait(s) { if case .failed = $0 { return true }; return false }
        #expect(s.state(.parakeet) == .failed("No internet connection."))
        #expect(s.selected == .apple)
        #expect(store().state(.parakeet) == .notInstalled)
        s.install(.parakeet)
        try await wait(s) { $0 == .installed }
        #expect(s.state(.parakeet) == .installed)
    }

    @Test func anInstalledModelThatWillNotLoadSaysSoAndIsDownloadedAfresh() async throws {
        let first = store()
        first.install(.parakeet)
        try await wait(first) { $0 == .installed }
        let old = first.folder(.parakeet).appendingPathComponent("damaged")
        try Data([1]).write(to: old)

        let s = store(load: { _, _ in
            guard !FileManager.default.fileExists(atPath: old.path) else { throw GlideError("corrupt") }
            return { _ in "" }
        })
        s.warm()
        try await wait(s) { $0 != .installed }
        #expect(s.state(.parakeet) == .failed("Could not load. Download it again."))
        s.install(.parakeet)
        try await wait(s) { $0 == .installed }
        #expect(s.state(.parakeet) == .installed)
    }

    @Test func aModelThatDownloadsButWillNotLoadIsNotInstalled() async throws {
        let s = store(load: { _, _ in throw GlideError("corrupt") })
        s.install(.parakeet)
        try await wait(s) { if case .failed = $0 { return true }; return false }
        #expect(s.selected == .apple)
        #expect(store().state(.parakeet) == .notInstalled)
        #expect(!FileManager.default.fileExists(atPath: s.folder(.parakeet).path), "damaged files are not reused")
    }

    @Test func cancellingGoesBackToNotInstalled() async throws {
        let s = store(download: { _, _, _ in try await Task.sleep(nanoseconds: 30_000_000_000) })
        s.install(.parakeet)
        try await Task.sleep(nanoseconds: 100_000_000)
        s.cancel(.parakeet)
        try await wait(s) { $0 == .notInstalled }
        #expect(s.state(.parakeet) == .notInstalled)
    }

    private func failure(_ s: SpeechModelStore) async throws -> String? {
        try await wait(s) { if case .failed = $0 { return true }; return false }
        guard case .failed(let why) = s.state(.parakeet) else { return nil }
        return why
    }

    @Test func aDownloadThatStallsSaysSoAndKeepsItsFiles() async throws {
        let s = SpeechModelStore(root: root, defaults: defaults, stallLimit: 0.3, download: { _, folder, _ in
            try Data([1]).write(to: folder.appendingPathComponent("weights.partial"))
            try await Task.sleep(nanoseconds: 30_000_000_000)
        }, load: { _, _ in { _ in "" } }, log: { _ in })
        s.install(.parakeet)
        #expect(try await failure(s) == "The download stalled. Try again.")
        #expect(FileManager.default.fileExists(atPath: s.folder(.parakeet).appendingPathComponent("weights.partial").path))
    }

    @Test func aSlowDownloadThatKeepsReportingIsLeftAlone() async throws {
        let s = SpeechModelStore(root: root, defaults: defaults, stallLimit: 0.6, download: { _, _, report in
            // The same step over and over: bytes arrive although the number does not move.
            for _ in 0..<15 {
                report(0.1)
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }, load: { _, _ in { _ in "" } }, log: { _ in })
        s.install(.parakeet)
        try await wait(s) { $0 == .installed }
        #expect(s.state(.parakeet) == .installed)
    }

    @Test func aFullDiskIsNoticedBeforeTheDownload() async throws {
        let s = SpeechModelStore(root: root, defaults: defaults, freeSpace: { _ in 50_000_000 }, download: { _, _, _ in Issue.record("downloaded") },
                                 load: { _, _ in { _ in "" } }, log: { _ in })
        s.install(.parakeet)
        #expect(try await failure(s)?.hasPrefix("Not enough disk space.") == true)
        #expect(SpeechModelStore.shortage(for: .parakeet, free: nil) == nil, "not known is not a reason to refuse")
    }

    @Test func aFailureIsNeverACode() {
        let raw = NSError(domain: "com.apple.CoreML", code: -5)
        #expect(SpeechModelStore.explain(raw).hasPrefix("The download didn't finish."))
        #expect(SpeechModelStore.explain(raw, preparing: true).hasPrefix("This model didn't work on this Mac."))
    }

    @Test func onlyTheLargeModelIsCalledSlowOnASmallMac() {
        #expect(SpeechModel.whisperTurbo.mayBeSlow(memory: 8 << 30))
        #expect(!SpeechModel.whisperTurbo.mayBeSlow(memory: 16 << 30))
        #expect(!SpeechModel.whisperSmall.mayBeSlow(memory: 8 << 30))
    }

    @Test func progressIsShownInStepsOfOnePercent() {
        let steps = ProgressSteps()
        let shown = (0...10_000).filter { steps.isWorthShowing(Double($0) / 10_000) }.count
        #expect((90...101).contains(shown))
        #expect(!steps.isWorthShowing(1), "the end is shown once")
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
