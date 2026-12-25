import AVFoundation
import os
import Speech

/// Voice settings that Settings > Voice shows.
enum VoicePrefs {
    private static var d: UserDefaults { .standard }

    /// The microphone picked for Glide; empty for Automatic.
    static var microphoneUID: String {
        get { d.string(forKey: "microphoneUID") ?? "" }
        set { d.set(newValue, forKey: "microphoneUID") }
    }
    /// Set by the first launch of a new install. Someone who already used Glide keeps the older defaults.
    private static var newInstall: Bool { d.bool(forKey: "startedWithConnections") }
    /// Hands-free acts only on what is said to "Glide".
    static var handsFreeNeedsName: Bool {
        get { d.object(forKey: "handsFreeNeedsName") as? Bool ?? newInstall }
        set { d.set(newValue, forKey: "handsFreeNeedsName") }
    }
    /// Voice typing writes Hindi in Roman letters ("Chrome kholo") instead of Hindi script.
    static var hindiInRoman: Bool {
        get { d.object(forKey: "hindiInRoman") as? Bool ?? hindiInRomanByDefault(newInstall: newInstall, language: Prefs.language) }
        set { d.set(newValue, forKey: "hindiInRoman") }
    }
    static func hindiInRomanByDefault(newInstall: Bool, language: String) -> Bool { !(newInstall && language.hasPrefix("hi")) }
    /// "French (France)" for fr-FR, as messages say it.
    static func languageName(_ id: String = Prefs.language) -> String { Locale(identifier: "en").localizedString(forIdentifier: id) ?? id }
    /// The identifier of the Mac voice that reads replies; empty for Automatic.
    static var replyVoice: String {
        get { d.string(forKey: "replyVoice") ?? "" }
        set { d.set(newValue, forKey: "replyVoice") }
    }
    static let replyRates = 0.8...1.4
    static var replyRate: Double {
        get { (d.object(forKey: "replyRate") as? Double).map { min(max($0, replyRates.lowerBound), replyRates.upperBound) } ?? 1 }
        set { d.set(newValue, forKey: "replyRate") }
    }
}

/// Notices that the speaker has paused, from the microphone level alone, so a speech model can start before the key is
/// let go. A pass started at a pause is only good for as long as nothing louder than that pause has been heard since.
struct SpeechPause {
    static let level: Float = 0.05
    static let quietFor = 0.25
    static let speechFor = 0.5
    /// A longer recording would keep the model busy with passes that are thrown away.
    static let longest = 20.0
    private var length = 0.0, voiced = 0.0, quiet = 0.0
    private var loudestOfPause: Float = 0
    /// Changes when sound comes back after a pause.
    private(set) var stretch = 0
    var isPaused: Bool { quiet >= Self.quietFor }

    /// True once in each pause that is worth starting a pass for.
    mutating func add(_ sound: Float, seconds: Double) -> Bool {
        length += seconds
        // In a pause even a softly spoken word counts, so it is measured against the room, not against speech.
        if sound > (isPaused ? min(Self.level, max(0.01, loudestOfPause * 2)) : Self.level) {
            if isPaused { stretch += 1 }
            voiced += seconds
            quiet = 0
            loudestOfPause = 0
            return false
        }
        let paused = isPaused
        quiet += seconds
        loudestOfPause = max(loudestOfPause, sound)
        return !paused && isPaused && voiced >= Self.speechFor && length <= Self.longest
    }
}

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

    /// The microphone went away while recording and did not come back. The recording is still open: `finish()`
    /// returns what was heard before.
    var onMicrophoneLost: (() -> Void)?
    /// The microphone really delivers sound: until then the user may be talking to nothing. Called again when sound
    /// comes back after a restart.
    var onFirstSound: (() -> Void)?
    /// The microphone stays silent although it was restarted. The recording goes on.
    var onSilent: (() -> Void)?
    private let backup: AudioBackup
    private let models: SpeechModelStore
    /// How long the microphone stays open after the key is let go: a word ending just then, and the buffer still on
    /// its way, would be cut off.
    private let tail: TimeInterval
    /// Stands in for the microphone and Apple's recogniser in tests, which have no permission to use either.
    private let testMicrophone: (() throws -> AVAudioFormat)?

    init(backup: AudioBackup = .shared, models: SpeechModelStore? = nil, tail: TimeInterval = 0.15,
         testMicrophone: (() throws -> AVAudioFormat)? = nil) {
        self.backup = backup
        self.models = models ?? .shared
        self.tail = tail
        self.testMicrophone = testMicrophone
        guard testMicrophone == nil else { return }
        // The one that was silent may work again.
        AudioRoute.onInputChange { [weak self] in MainActor.assumeIsolated { self?.silentMicrophone = nil } }
    }

    /// The last `finish()` came back empty and its audio is still saved.
    var canRetry: Bool { failedBackup.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    func start(onPartial: @escaping (String) -> Void) throws {
        // The recording before may still wait for its last words in `finish()`: they are set aside for it.
        if ending { interrupted = takeHeard() }
        takes += 1
        cancel()
        guard testMicrophone != nil || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw GlideError("Turn on Microphone in Glide's Settings > Permissions")
        }
        var apple: (SFSpeechRecognizer?, SFSpeechAudioBufferRecognitionRequest)?
        do { apple = try prepare() } catch {
            guard models.selected != .apple else { throw error }
        }
        let r = apple?.1
        appleListens = r != nil
        audio.speechStarted()
        backup.begin()
        backingUp = true
        seen.withLock { $0 = 0 }
        pause.withLock { $0 = SpeechPause() }
        heardSound = false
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
                // Pointing the engine at another microphone can report a change of its own as it starts.
                if self.redirected != nil, Date().timeIntervalSince(self.engineStarted) < 1 { return }
                self.log("key: the audio device changed, restarting the microphone")
                self.restartEngine()
            }
        }
        restartWhileSilent(take: takes, tries: 3)
        watchForStop()
        log("key: listening on \(AudioRoute.microphoneName(redirected)), \(Int(format.sampleRate)) Hz\(apple == nil ? ", Apple speech unavailable" : "")")
        if let (recognizer, r) = apple { listen(recognizer, r) }
    }

    /// Sound that stops coming in the middle of a recording, which no notification reports.
    private func watchForStop() {
        var stops = 0
        stopWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                guard self.recording, !self.ending, self.pulse.stopped() else { return }
                stops += 1
                self.log("key: the microphone stopped sending audio")
                guard stops <= 5 else {
                    timer.invalidate()
                    self.onMicrophoneLost?()
                    return
                }
                self.restartEngine()
            }
        }
    }

    /// Tests must not write into the user's voice report.
    private func log(_ event: @autoclosure () -> String) {
        if testMicrophone == nil { VoiceLog.add(event()) }
    }

    /// Counts the buffers with sound in them, to notice a microphone that is silent from the start.
    private let seen = OSAllocatedUnfairLock(initialState: 0)
    /// Which recording this is, so a check left over from the last one does nothing.
    private(set) var takes = 0
    private let pulse = MicrophonePulse()
    private var stopWatch: Timer?
    /// The microphone the engine was pointed at instead of the Mac's own choice; see `AudioRoute.preferredInput`.
    private var redirected: AudioDeviceID?
    /// One of those that gave no sound, not used again until the Mac's microphone changes.
    private var silentMicrophone: AudioDeviceID?
    private var engineStarted = Date.distantPast
    /// This recording has had sound in it.
    private(set) var heardSound = false

    /// Some audio setups start with no buffers, or only silent ones: a real microphone is never exactly silent.
    private func restartWhileSilent(take: Int, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.takes == take, self.recording, !self.ending, self.seen.withLock({ $0 }) == 0 else { return }
                guard tries > 0 else {
                    // It worked before in this recording and now sends nothing at all.
                    if self.heardSound, !self.pulse.delivers { self.onMicrophoneLost?() }
                    return
                }
                self.log("key: no sound from the microphone, restarting it")
                if let redirected = self.redirected { self.silentMicrophone = redirected }
                self.restartEngine(watching: false)
                if tries == 1 { self.onSilent?() }
                self.restartWhileSilent(take: take, tries: tries - 1)
            }
        }
    }

    /// `take` is the recording the sound belongs to; it can arrive after a newer one has begun.
    func soundCameIn(take: Int) {
        guard takes == take, recording, !ending else { return }
        heardSound = true
        onFirstSound?()
    }

    /// What happens to each buffer of this recording, on the audio thread.
    func intake() -> (AVAudioPCMBuffer) -> Void {
        let audio = self.audio, backup = self.backup, seen = self.seen, feed = self.feed, pulse = self.pulse, pause = self.pause
        let take = takes
        return { [weak self] buffer in
            pulse.beat()
            feed.append(buffer)
            audio.append(buffer)
            backup.append(buffer)
            let level = AudioLevel.report(buffer)
            let first = level > 0 && seen.withLock { count in
                count += 1
                return count == 1
            }
            let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
            let paused = pause.withLock { $0.add(level, seconds: seconds) }
            guard first || paused else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if first { self?.soundCameIn(take: take) }
                    if paused { self?.startEarlyPass(take: take) }
                }
            }
        }
    }

    private let pause = OSAllocatedUnfairLock(initialState: SpeechPause())
    /// A speech model pass started at a pause, used if nothing more is said. `stretch` is that pause.
    private var earlyPass: (stretch: Int, task: Task<String?, Never>)?

    private func startEarlyPass(take: Int) {
        guard takes == take, recording, !ending, models.selected != .apple else { return }
        let now = pause.withLock { $0 }
        let samples = audio.peek()
        guard now.isPaused, !samples.isEmpty else { return }
        let before = earlyPass?.task
        before?.cancel()
        let service = models.service, builtIn = appleListens ? "" : nil
        earlyPass = (now.stretch, Task {
            // The model does one job at a time.
            _ = await before?.value
            guard !Task.isCancelled, await service.isReady else { return nil }
            return await service.text(for: samples, builtIn: builtIn)
        })
    }

    /// The early pass, and whether it still covers everything that was said. One that does not is cancelled.
    private func takeEarlyPass() -> (task: Task<String?, Never>, whole: Bool)? {
        defer { earlyPass = nil }
        guard let earlyPass else { return nil }
        let whole = pause.withLock { $0.isPaused && $0.stretch == earlyPass.stretch }
        if !whole { earlyPass.task.cancel() }
        return (earlyPass.task, whole)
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
    /// `watching` checks that the new one is not silent; false when that check is what restarted it.
    func restartEngine(retry: Bool = true, watching: Bool = true) {
        if testMicrophone == nil {
            // The engine may already be stopped by the change, with its tap still installed.
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        let before = format, take = takes
        do {
            let now = try startEngine()
            if watching {
                seen.withLock { $0 = 0 }
                restartWhileSilent(take: take, tries: 3)
            }
            // A new sample rate mid-request can confuse the recogniser, so the words so far are kept and a new one starts.
            if let before, before.sampleRate != now.sampleRate || before.channelCount != now.channelCount { renew() }
        } catch {
            log("key: restart failed: \(error.localizedDescription)")
            guard retry else {
                onMicrophoneLost?()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.takes == take, self.recording, !self.ending else { return }
                self.restartEngine(retry: false, watching: watching)
            }
        }
    }

    /// A fresh engine each time: a reused one keeps a stale tap after the microphone changes.
    private func startEngine(redirecting: Bool = true) throws -> AVAudioFormat {
        pulse.reset()
        if let testMicrophone { return try testMicrophone() }
        engine = AVAudioEngine()
        let engine = self.engine, input = engine.inputNode
        redirected = redirecting ? AudioRoute.redirect(input, except: silentMicrophone) : nil
        let format = AudioRoute.format(of: input, redirected: redirected != nil), take = intake()
        do {
            guard format.sampleRate > 0, format.channelCount > 0 else { throw GlideError(AudioRoute.noMicrophone) }
            try catching {
                input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in take(buffer) }
                engine.prepare()
                try engine.start()
            }
        } catch {
            input.removeTap(onBus: 0)
            guard redirected != nil else {
                log("key: the microphone did not start: \(VoiceLog.describe(error))")
                throw AudioRoute.startFailure(error)
            }
            return try startEngine(redirecting: false)
        }
        engineStarted = Date()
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

    private func prepare() throws -> (SFSpeechRecognizer?, SFSpeechAudioBufferRecognitionRequest) {
        if testMicrophone != nil { return (nil, SFSpeechAudioBufferRecognitionRequest()) }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            // Never asked, when setup was skipped. Outside the app bundle macOS ends a process that asks.
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined, Bundle.main.bundleIdentifier != nil {
                SFSpeechRecognizer.requestAuthorization { @Sendable _ in }
            }
            throw GlideError("Turn on Speech Recognition in Glide's Settings > Permissions")
        }
        let chosen = SFSpeechRecognizer(locale: Locale(identifier: Prefs.language))
        if chosen == nil {
            languageMissing = Prefs.language
            VoiceLog.add("key: no Apple recogniser for \(Prefs.language), using the system language")
        }
        guard let recognizer = chosen ?? SFSpeechRecognizer(), recognizer.isAvailable
        else { throw GlideError("Your Mac can't turn speech into text right now. Check your internet, then try again in a minute") }
        self.recognizer = recognizer
        return (recognizer, Self.request(for: recognizer))
    }

    private static func request(for recognizer: SFSpeechRecognizer) -> SFSpeechAudioBufferRecognitionRequest {
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.shouldReportPartialResults = true
        r.addsPunctuation = true
        r.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        // The names of open apps stay on this Mac.
        r.contextualStrings = r.requiresOnDeviceRecognition ? Prefs.recogniserWords : Prefs.wordList
        return r
    }

    /// Server recognition stops after about a minute, so a long dictation goes on in a new request.
    /// What was heard so far is kept; the microphone is re-pointed through `feed` without a gap.
    private func renew() {
        guard request != nil, let recognizer, recognizer.isAvailable else {
            cutShort = true
            return
        }
        VoiceLog.add("key: recognition ended mid-dictation, continuing in a new request")
        let old = task
        committed = text
        lastSegment = ""
        let r = Self.request(for: recognizer)
        feed.set(r)
        listen(recognizer, r)
        old?.cancel()
    }

    private func listen(_ recognizer: SFSpeechRecognizer?, _ r: SFSpeechAudioBufferRecognitionRequest) {
        request = r
        requestStarted = Date()
        task = recognizer?.recognitionTask(with: r) { [weak self] result, error in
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
                if let heard { self.heard(heard, segmentDone: segmentDone) }
                guard ended else { return }
                // A request that ends within seconds is broken, not timed out; renewing it would only loop.
                if self.recording, !self.ending, self.engine.isRunning, Date().timeIntervalSince(self.requestStarted) > 5 {
                    self.renew()
                } else {
                    if self.recording, !self.ending { self.cutShort = true }
                    self.release()
                }
            }
        }
    }

    func heard(_ words: String, segmentDone: Bool) {
        guard !words.isEmpty, words != lastSegment else { return }
        text = committed.isEmpty ? words : committed + " " + words
        onPartial(text)
        if segmentDone {
            committed = text
            lastSegment = words
        }
    }

    /// Recognition ended while the user was still talking and did not go on, so `text` misses the rest.
    private var cutShort = false

    /// All that is known about a recording when it ends.
    private struct Heard {
        var text: String
        var failure: String?
        var languageMissing: String?
        var cutShort: Bool
        var samples: [Float]
        var backup: URL?
        var early: (task: Task<String?, Never>, whole: Bool)?
        /// What the speech model falls back to; nil when Apple's recogniser could not run.
        var builtIn: String?
    }

    /// Apple's recogniser runs alongside this recording.
    private var appleListens = true

    /// Set by a `start()` that came while `finish()` was waiting for the last words of the recording before.
    private var interrupted: Heard?

    private func takeHeard() -> Heard {
        defer { backingUp = false }
        return Heard(text: text, failure: failure, languageMissing: languageMissing, cutShort: cutShort,
                     samples: audio.take(), backup: backingUp ? backup.end() : nil,
                     early: takeEarlyPass(), builtIn: appleListens ? text : nil)
    }

    /// Whether to try the saved audio: nothing was heard, or only the built-in recogniser answered and it stopped early.
    static func needsSavedAudio(final: String, heard: String, cutShort: Bool) -> Bool {
        final.isEmpty || (cutShort && final == heard)
    }

    /// The live copy is dropped once a recording is over two minutes, which must not read as a dead microphone.
    static func audioNote(_ samples: [Float], heard: String) -> String {
        samples.isEmpty && !heard.isEmpty ? "over 2 min, live copy dropped" : VoiceLog.peak(samples)
    }

    func finish() async -> String {
        guard recording, !ending else { return "" }
        let take = takes
        ending = true
        if tail > 0 { try? await Task.sleep(nanoseconds: UInt64(tail * 1e9)) }
        // A new recording may have begun meanwhile, and then the microphone is its own.
        if takes == take { stopAudio() }
        if takes == take, let r = request {
            r.endAudio()
            await withCheckedContinuation { c in
                waiter = c
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    if self?.request === r { self?.release() }
                }
            }
        }
        let said: Heard
        if takes == take {
            said = takeHeard()
            cancel()
        } else {
            // A new recording has begun: its words, audio and microphone are not touched.
            guard let interrupted else { return "" }
            self.interrupted = nil
            said = interrupted
        }
        let heard = said.text, samples = said.samples, saved = said.backup
        // Over two minutes the live copy is dropped; the saved file still holds all of it for a downloaded model.
        let whole = samples.isEmpty && models.selected != .apple ? saved.flatMap(AudioBackup.samples(of:)) ?? [] : samples
        // `heard` is the newest partial too, so a model that returns nothing falls back to it.
        // Waited for even when it is out of date: the model does one job at a time.
        let early = await said.early?.task.value
        var final: String
        if said.early?.whole == true, let early {
            final = early.isEmpty ? heard : early
            log("key: used the speech model's pass from the pause before the key was let go")
        } else {
            final = await models.service.text(for: whole, builtIn: said.builtIn)
        }
        if let saved, Self.needsSavedAudio(final: final, heard: heard, cutShort: said.cutShort) {
            let again = await transcribe(saved)
            if again.count > final.count { final = again }
            log("key: retried from the saved audio, \(again.count) characters")
        }
        log("key: \(Self.audioNote(samples, heard: heard)), Apple heard \(heard.count) characters, final \(final.count) characters")
        if final.isEmpty {
            whyNothing = Self.explain(samples: samples, failure: said.failure)
            if let missing = said.languageMissing {
                whyNothing += ". Your Mac can't turn \(VoicePrefs.languageName(missing)) into text, so it listened in its own language. Pick another in Settings > Voice"
            }
            if keepFailed(saved) { whyNothing += Self.savedNote }
        } else if let saved {
            backup.markSucceeded(saved)
        }
        return final
    }

    /// Why the speech model picked in Settings is not used, told once.
    func modelNotice() async -> String? { await models.service.takeNotice() }

    /// Transcribes the utterance that came back empty again. Empty if that fails too.
    func retryLast() async -> String {
        guard let url = failedBackup else { return "" }
        let text = await transcribe(url)
        if text.isEmpty {
            whyNothing = "I didn't catch that" + (keepFailed(url) ? Self.savedNote : "")
        } else {
            backup.markSucceeded(url)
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
            backup.dismiss(url)
            return false
        }
        backup.markFailed(url)
        failedBackup = url
        return true
    }

    /// Text for a saved utterance from the engine that was not used live, then from the selected one.
    private func transcribe(_ url: URL) async -> String {
        guard let samples = AudioBackup.samples(of: url), SpeechAudio.worthTranscribing(samples) else { return "" }
        let store = models
        if store.selected != .apple {
            let apple = await appleText(url)
            let appleRuns = SFSpeechRecognizer.authorizationStatus() == .authorized
            return apple.isEmpty ? await store.service.text(for: samples, builtIn: appleRuns ? "" : nil) : apple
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
            return AudioRoute.silentMicrophone
        }
        // "Siri and Dictation are disabled" is Apple's name for the same switch.
        if !dictationOn || failure?.localizedCaseInsensitiveContains("disabled") == true {
            return "Dictation is off on this Mac. Turn it on in System Settings > Keyboard"
        }
        if let failure, !failure.localizedCaseInsensitiveContains("no speech") {
            return "Your Mac couldn't turn that into text. Try again. If it keeps happening, download a speech to text model in Settings > Voice"
        }
        return "I didn't catch that"
    }

    func cancel() {
        stopAudio()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        stopWatch?.invalidate()
        stopWatch = nil
        earlyPass?.task.cancel()
        earlyPass = nil
        feed.set(nil)
        ending = false
        onPartial = { _ in }
        languageMissing = nil
        if backingUp { backup.discard() }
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
        cutShort = false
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
        r.contextualStrings = r.requiresOnDeviceRecognition ? await Prefs.recogniserWords : Prefs.wordList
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
