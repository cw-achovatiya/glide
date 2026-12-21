import AVFoundation
import os
import Speech

/// Push-to-talk dictation with Apple's recognizer, on device when the Mac supports it. If that can't run
/// and a speech model is downloaded, the model does it alone.
@MainActor
final class Voice {
    private var engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recording = false
    private var text = ""
    private var committed = ""
    private var lastSegment = ""
    private var failure: String?
    private var waiter: CheckedContinuation<Void, Never>?
    /// What was said, as audio, for the speech model picked in Settings.
    private let audio = SpeechAudio()
    /// Why the last `finish()` returned nothing, in words for the user.
    private(set) var whyNothing = "I didn't catch that"
    /// The microphone audio is being copied to `AudioBackup`.
    private var backingUp = false
    /// The last utterance that came back empty, still saved.
    private var failedBackup: URL?

    /// The last `finish()` came back empty and its audio is still saved.
    var canRetry: Bool { failedBackup.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    func start(onPartial: @escaping (String) -> Void) throws {
        cancel()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw GlideError("Turn on Microphone in Glide's Settings > Permissions")
        }
        var apple: (SFSpeechRecognizer, SFSpeechAudioBufferRecognitionRequest)?
        do { apple = try prepare() } catch {
            guard SpeechModelStore.shared.selected != .apple else { throw error }
        }
        let r = apple?.1
        let backup = AudioBackup.shared
        audio.speechStarted()
        backup.begin()
        backingUp = true
        seen.withLock { $0 = 0 }
        feed.set(r)
        let format: AVAudioFormat
        do { format = try startEngine() } catch {
            feed.set(nil)
            backingUp = false
            backup.discard()
            throw error
        }
        recording = true
        self.onPartial = onPartial
        // A Bluetooth headset switching to its call profile, or a mic plugged in, stops the engine.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, self.recording, !self.ending, note.object as? AVAudioEngine === self.engine else { return }
                VoiceLog.add("key: the audio device changed, restarting the microphone")
                self.restartEngine()
            }
        }
        takes += 1
        restartWhileSilent(take: takes, tries: 3)
        VoiceLog.add("key: listening on \(AVCaptureDevice.default(for: .audio)?.localizedName ?? "unknown mic"), \(Int(format.sampleRate)) Hz\(apple == nil ? ", Apple speech unavailable" : "")")
        if let (recognizer, r) = apple { listen(recognizer, r) }
    }

    /// Counts the buffers with sound in them, to notice a microphone that is silent from the start.
    private let seen = OSAllocatedUnfairLock(initialState: 0)
    /// Which recording this is, so a check left over from the last one does nothing.
    private var takes = 0

    /// Some audio setups start with no buffers, or only silent ones: a real microphone is never exactly silent.
    private func restartWhileSilent(take: Int, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.takes == take, self.recording, !self.ending, self.seen.withLock({ $0 }) == 0 else { return }
                VoiceLog.add("key: no sound from the microphone, restarting it")
                self.restartEngine()
                if tries > 1 { self.restartWhileSilent(take: take, tries: tries - 1) }
            }
        }
    }

    /// The request the microphone feeds, swapped from the main thread while the audio thread appends.
    private final class Feed: @unchecked Sendable {
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?
        func set(_ r: SFSpeechAudioBufferRecognitionRequest?) { lock.withLock { request = r } }
        func append(_ b: AVAudioPCMBuffer) { lock.withLock { request?.append(b) } }
    }

    private let feed = Feed()
    private var observer: NSObjectProtocol?
    private var onPartial: (String) -> Void = { _ in }
    /// `finish()` has ended the audio; the recognition task ending now is expected.
    private var ending = false
    private var requestStarted = Date.distantPast
    private var format: AVAudioFormat?
    /// The chosen language has no recogniser on this Mac, so the system language is in use.
    private var languageMissing: String?

    /// Stops the microphone and starts it again on whatever device is current, once more after 0.5 s if that fails.
    private func restartEngine(retry: Bool = true) {
        // The engine may already be stopped by the change, with its tap still installed.
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        let before = format
        do {
            let now = try startEngine()
            // A new sample rate mid-request can confuse the recogniser, so the words so far are kept and a new one starts.
            if let before, before.sampleRate != now.sampleRate || before.channelCount != now.channelCount { renew() }
        } catch {
            VoiceLog.add("key: restart failed: \(error.localizedDescription)")
            guard retry else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.recording, !self.ending else { return }
                self.restartEngine(retry: false)
            }
        }
    }

    /// A fresh engine each time: a reused one keeps a stale tap after the microphone changes.
    private func startEngine() throws -> AVAudioFormat {
        engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw GlideError("No microphone found") }
        let audio = self.audio, backup = AudioBackup.shared, seen = self.seen, feed = self.feed
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            feed.append(buffer)
            audio.append(buffer)
            backup.append(buffer)
            if AudioLevel.report(buffer) > 0 { seen.withLock { $0 += 1 } }
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.format = format
        return format
    }

    /// Feeds an audio file through the same recognition path at real-time speed (`Glide --hear <file>`).
    func hear(_ url: URL) async throws -> String {
        cancel()
        let (recognizer, r) = try prepare()
        let file = try AVAudioFile(forReading: url)
        recording = true
        listen(recognizer, r)
        audio.speechStarted()
        let rate = file.processingFormat.sampleRate
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate / 10)) else { break }
            try file.read(into: buffer)
            r.append(buffer)
            audio.append(buffer)
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return await finish()
    }

    private func prepare() throws -> (SFSpeechRecognizer, SFSpeechAudioBufferRecognitionRequest) {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw GlideError("Turn on Speech Recognition in Glide's Settings > Permissions")
        }
        let chosen = SFSpeechRecognizer(locale: Locale(identifier: Prefs.language))
        if chosen == nil {
            languageMissing = Prefs.language
            VoiceLog.add("key: no Apple recogniser for \(Prefs.language), using the system language")
        }
        guard let recognizer = chosen ?? SFSpeechRecognizer(), recognizer.isAvailable
        else { throw GlideError("Speech recognition is not available right now") }
        self.recognizer = recognizer
        return (recognizer, Self.request(for: recognizer))
    }

    private static func request(for recognizer: SFSpeechRecognizer) -> SFSpeechAudioBufferRecognitionRequest {
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.shouldReportPartialResults = true
        r.addsPunctuation = true
        r.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        r.contextualStrings = Prefs.wordList
        return r
    }

    /// Server recognition stops after about a minute, so a long dictation goes on in a new request.
    /// What was heard so far is kept; the microphone is re-pointed through `feed` without a gap.
    private func renew() {
        guard request != nil, let recognizer, recognizer.isAvailable else { return }
        VoiceLog.add("key: recognition ended mid-dictation, continuing in a new request")
        let old = task
        committed = text
        lastSegment = ""
        let r = Self.request(for: recognizer)
        feed.set(r)
        listen(recognizer, r)
        old?.cancel()
    }

    private func listen(_ recognizer: SFSpeechRecognizer, _ r: SFSpeechAudioBufferRecognitionRequest) {
        request = r
        requestStarted = Date()
        task = recognizer.recognitionTask(with: r) { [weak self] result, error in
            let heard = result?.bestTranscription.formattedString
            // On device, a pause closes a segment and the next result starts again from empty.
            let segmentDone = result?.speechRecognitionMetadata != nil
            let ended = result?.isFinal == true || error != nil
            DispatchQueue.main.async {
                guard let self, self.request === r else { return }
                if let error {
                    self.failure = error.localizedDescription
                    VoiceLog.add("key: Apple speech error: \(VoiceLog.describe(error))")
                }
                if let heard, !heard.isEmpty, heard != self.lastSegment {
                    self.text = self.committed.isEmpty ? heard : self.committed + " " + heard
                    self.onPartial(self.text)
                    if segmentDone {
                        self.committed = self.text
                        self.lastSegment = heard
                    }
                }
                guard ended else { return }
                // A request that ends within seconds is broken, not timed out; renewing it would only loop.
                if self.recording, !self.ending, self.engine.isRunning, Date().timeIntervalSince(self.requestStarted) > 5 {
                    self.renew()
                } else {
                    self.release()
                }
            }
        }
    }

    func finish() async -> String {
        guard recording else { return "" }
        ending = true
        stopAudio()
        if let r = request {
            r.endAudio()
            await withCheckedContinuation { c in
                waiter = c
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    if self?.request === r { self?.release() }
                }
            }
        }
        let heard = text, failure = self.failure, languageMissing = self.languageMissing
        let samples = audio.take()
        let backup = backingUp ? AudioBackup.shared.end() : nil
        backingUp = false
        cancel()
        // Over two minutes the live copy is dropped; the saved file still holds all of it for a downloaded model.
        let whole = samples.isEmpty && SpeechModelStore.shared.selected != .apple ? backup.flatMap(AudioBackup.samples(of:)) ?? [] : samples
        // `heard` is the newest partial too, so a model that returns nothing falls back to it.
        var final = await SpeechModelStore.shared.service.text(for: whole, builtIn: heard)
        if final.isEmpty, let backup {
            final = await transcribe(backup)
            VoiceLog.add("key: retried from the saved audio, \(final.count) characters")
        }
        VoiceLog.add("key: \(VoiceLog.peak(samples)), Apple heard \(heard.count) characters, final \(final.count) characters")
        if final.isEmpty {
            whyNothing = Self.explain(samples: samples, failure: failure)
            if let languageMissing { whyNothing += ". Apple speech has no \(languageMissing) on this Mac, so the system language was used" }
            if keepFailed(backup) { whyNothing += Self.savedNote }
        } else if let backup {
            AudioBackup.shared.markSucceeded(backup)
        }
        return final
    }

    /// Transcribes the newest saved utterance again. Empty if that fails too.
    func retryLast() async -> String {
        guard let url = AudioBackup.shared.latest() else { return "" }
        let text = await transcribe(url)
        if text.isEmpty {
            whyNothing = "I didn't catch that" + (keepFailed(url) ? Self.savedNote : "")
        } else {
            AudioBackup.shared.markSucceeded(url)
            failedBackup = nil
        }
        return text
    }

    private static let savedNote = ". Your audio is saved for 24 hours"

    /// Keeps audio with speech in it for a later retry; silence is deleted.
    private func keepFailed(_ url: URL?) -> Bool {
        failedBackup = nil
        guard let url else { return false }
        guard let saved = AudioBackup.samples(of: url), SpeechAudio.worthTranscribing(saved) else {
            AudioBackup.shared.dismiss(url)
            return false
        }
        AudioBackup.shared.markFailed(url)
        failedBackup = url
        return true
    }

    /// Text for a saved utterance from the engine that was not used live, then from the selected one.
    private func transcribe(_ url: URL) async -> String {
        guard let samples = AudioBackup.samples(of: url), SpeechAudio.worthTranscribing(samples) else { return "" }
        let store = SpeechModelStore.shared
        if store.selected != .apple {
            let apple = await appleText(url)
            return apple.isEmpty ? await store.service.text(for: samples, builtIn: "") : apple
        }
        if let model = SpeechModel.listening.first(where: { $0 != .apple && store.state($0) == .installed }) {
            let text = await modelText(samples, model, folder: store.folder(model))
            if !text.isEmpty { return text }
        }
        return await appleText(url)
    }

    /// Loads a downloaded model just for this one utterance. A first load can compile the model for a minute,
    /// so the whole rescue is bounded by that plus the usual transcription time.
    // shortcut: a second copy of the model in memory, fine for a rare rescue; use SpeechService if it gets frequent.
    private func modelText(_ samples: [Float], _ model: SpeechModel, folder: URL) async -> String {
        let limit = 60 + 8 + Double(samples.count) / SpeechAudio.rate * 0.6
        let text = await SavedSpeech.firstAnswer(within: limit) { finish in
            let work = Task {
                guard let run = try? await SpeechBackend.load(model, from: folder), let text = try? await run(samples) else { return finish("") }
                finish(SpeechAudio.clean(text))
            }
            return { work.cancel() }
        }
        if text == nil { VoiceLog.add("key: the speech model did not answer on the saved audio in time") }
        return text ?? ""
    }

    /// Apple's recogniser on a saved file, on device when the Mac supports it, as live dictation does.
    private func appleText(_ url: URL) async -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: Prefs.language)) ?? SFSpeechRecognizer(),
              recognizer.isAvailable
        else { return "" }
        guard let text = await SavedSpeech.appleText(url, recognizer: recognizer) else {
            VoiceLog.add("key: Apple speech did not answer on the saved audio in time")
            return ""
        }
        return text
    }

    static func explain(samples: [Float], failure: String?, dictationOn: Bool = Permission.dictationOn,
                        micAllowed: Bool = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized) -> String {
        // A revoked permission delivers silence, which would otherwise read as the wrong mic.
        if !micAllowed { return "Glide can't use the microphone. Turn on Microphone in Glide's Settings > Permissions" }
        // Empty samples mean a recording too long to keep, which says nothing about the microphone.
        if !samples.isEmpty, samples.count >= Int(SpeechAudio.rate), !SpeechAudio.worthTranscribing(samples) {
            return "Your microphone is silent. Pick the right one in System Settings > Sound > Input"
        }
        if !dictationOn { return "Dictation is off on this Mac. Turn it on in System Settings > Keyboard" }
        if let failure, !failure.localizedCaseInsensitiveContains("no speech") {
            return "Your Mac couldn't turn that into text (\(failure)). Downloading a model in Settings > Voice usually fixes this"
        }
        return "I didn't catch that"
    }

    func cancel() {
        stopAudio()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        feed.set(nil)
        ending = false
        onPartial = { _ in }
        languageMissing = nil
        if backingUp { AudioBackup.shared.discard() }
        backingUp = false
        recording = false
        _ = audio.take()
        task?.cancel()
        task = nil
        request = nil
        text = ""
        committed = ""
        lastSegment = ""
        failure = nil
        release()
    }

    private func release() {
        waiter?.resume()
        waiter = nil
    }

    private func stopAudio() {
        guard engine.isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// Recognising a saved utterance again, for push-to-talk and hands-free alike.
enum SavedSpeech {
    /// Apple's recogniser on a saved file, on device when the Mac supports it. Nil when it did not answer within
    /// 10 s plus the clip's length: a recogniser that never answers must not hold up anything behind it.
    static func appleText(_ url: URL, recognizer: SFSpeechRecognizer) async -> String? {
        let r = SFSpeechURLRecognitionRequest(url: url)
        r.shouldReportPartialResults = false
        r.addsPunctuation = true
        r.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        r.contextualStrings = Prefs.wordList
        let seconds = Double((try? AVAudioFile(forReading: url).length) ?? 0) / SpeechAudio.rate
        return await firstAnswer(within: 10 + seconds) { finish in
            let task = recognizer.recognitionTask(with: r) { result, error in
                _ = recognizer
                if error != nil { finish("") } else if let result, result.isFinal { finish(result.bestTranscription.formattedString) }
            }
            return { task.cancel() }
        }
    }

    /// The first answer `start` reports, or nil (after calling the cancel `start` returned) once `seconds` pass.
    /// A late or second answer is ignored, so the continuation resumes exactly once.
    static func firstAnswer<T>(within seconds: TimeInterval,
                               _ start: (@escaping @Sendable (T) -> Void) -> (@Sendable () -> Void)) async -> T? {
        let done = OSAllocatedUnfairLock(initialState: false)
        return await withCheckedContinuation { c in
            let claim: @Sendable () -> Bool = {
                done.withLock { (was: inout Bool) -> Bool in
                    defer { was = true }
                    return !was
                }
            }
            let cancel = start { text in if claim() { c.resume(returning: text) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                guard claim() else { return }
                cancel()
                c.resume(returning: nil)
            }
        }
    }
}
