import AVFoundation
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
        // A fresh engine each time: a reused one keeps a stale tap after the microphone changes.
        engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw GlideError("No microphone found") }
        let audio = self.audio
        audio.speechStarted()
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            r?.append(buffer)
            audio.append(buffer)
            AudioLevel.report(buffer)
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        recording = true
        VoiceLog.add("key: listening on \(AVCaptureDevice.default(for: .audio)?.localizedName ?? "unknown mic"), \(Int(format.sampleRate)) Hz\(apple == nil ? ", Apple speech unavailable" : "")")
        if let (recognizer, r) = apple { listen(recognizer, r, onPartial) }
    }

    /// Feeds an audio file through the same recognition path at real-time speed (`Glide --hear <file>`).
    func hear(_ url: URL) async throws -> String {
        cancel()
        let (recognizer, r) = try prepare()
        let file = try AVAudioFile(forReading: url)
        recording = true
        listen(recognizer, r) { _ in }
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
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: Prefs.language)) ?? SFSpeechRecognizer(),
              recognizer.isAvailable
        else { throw GlideError("Speech recognition is not available right now") }
        self.recognizer = recognizer
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.shouldReportPartialResults = true
        r.addsPunctuation = true
        r.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        return (recognizer, r)
    }

    private func listen(_ recognizer: SFSpeechRecognizer, _ r: SFSpeechAudioBufferRecognitionRequest, _ onPartial: @escaping (String) -> Void) {
        request = r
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
                    onPartial(self.text)
                    if segmentDone {
                        self.committed = self.text
                        self.lastSegment = heard
                    }
                }
                if ended { self.release() }
            }
        }
    }

    func finish() async -> String {
        guard recording else { return "" }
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
        let heard = text, failure = self.failure
        let samples = audio.take()
        cancel()
        let final = await SpeechModelStore.shared.service.text(for: samples, builtIn: heard)
        VoiceLog.add("key: \(VoiceLog.peak(samples)), Apple heard \(heard.count) characters, final \(final.count) characters")
        if final.isEmpty { whyNothing = Self.explain(samples: samples, failure: failure) }
        return final
    }

    static func explain(samples: [Float], failure: String?, dictationOn: Bool = Permission.dictationOn) -> String {
        // Empty samples mean a recording too long to keep, which says nothing about the microphone.
        if !samples.isEmpty, samples.count >= Int(SpeechAudio.rate), !SpeechAudio.worthTranscribing(samples) {
            return "Your microphone is silent. Pick the right one in System Settings > Sound > Input"
        }
        if !dictationOn { return "Dictation is off on this Mac. Turn it on in System Settings > Keyboard" }
        if let failure, !failure.localizedCaseInsensitiveContains("no speech") {
            return "Your Mac couldn't turn that into text (\(failure)). Downloading a model in Settings > Models usually fixes this"
        }
        return "I didn't catch that"
    }

    func cancel() {
        stopAudio()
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
