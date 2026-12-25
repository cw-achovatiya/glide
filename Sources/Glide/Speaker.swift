@preconcurrency import AVFoundation
import FluidAudio
import NaturalLanguage

/// Makes a sentence's audio before its turn comes. One is made at a time: the voice is slower with two.
@MainActor
final class SentenceAhead {
    private let make: (String) async throws -> Data
    private var next: (text: String, job: Task<Data, Error>)?
    private var last: Task<Data, Error>?

    init(make: @escaping (String) async throws -> Data) { self.make = make }

    func prepare(_ text: String) {
        guard next?.text != text else { return }
        drop()
        next = (text, start(text))
    }

    /// The audio made ahead when it is for this text, made now otherwise.
    func audio(for text: String) async throws -> Data {
        if let ready = next, ready.text == text {
            next = nil
            // A failure is tried once more, as if nothing had been made ahead.
            if let audio = try? await ready.job.value { return audio }
            try Task.checkCancellation()
        }
        drop()
        let job = start(text)
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    func drop() {
        next?.job.cancel()
        next = nil
    }

    private func start(_ text: String) -> Task<Data, Error> {
        let before = last
        let job = Task {
            _ = await before?.result
            try Task.checkCancellation()
            // Bounded, or one that never answers would hold up every reply after it.
            let made: Result<Data, Error>? = await SavedSpeech.firstAnswer(within: 60) { finish in
                let work = Task { @MainActor in
                    do { finish(.success(try await self.make(text))) } catch { finish(.failure(error)) }
                }
                return { work.cancel() }
            }
            guard let made else { throw GlideError("the voice did not answer") }
            return try made.get()
        }
        last = job
        return job
    }
}

/// Says Glide's replies out loud, with the downloaded voice if there is one and the macOS voice otherwise.
@MainActor
final class Speaker: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()

    /// Told when speech starts and ends, so the microphone can be closed in between.
    var onChange: (Bool) -> Void = { _ in }
    /// Told as each sentence starts, and when speech ends for any reason.
    var onSentence: (String) -> Void = { _ in }
    var onFinished: () -> Void = {}
    private(set) var speaking = false {
        didSet {
            guard speaking != oldValue else { return }
            if !speaking { lastSpokeAt = Date() }
            onChange(speaking)
            if !speaking { onFinished() }
        }
    }
    /// When a sentence last started or speech last ended.
    private(set) var lastSpokeAt = Date.distantPast
    /// The last words said, kept a few seconds after speech ends, so the open microphone can ignore its own echo.
    var recentlySpoken: String {
        speaking || Date().timeIntervalSince(lastSpokeAt) < 8 ? spoken : ""
    }
    private var spoken = ""
    private var queue: [String] = []
    private var useKokoro = false
    private var utterance: AVSpeechUtterance?

    private let system = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    /// Core Audio can hold play and stop for seconds while the output device wakes, so the player is told both here,
    /// never on the main thread.
    private var audio = DispatchQueue(label: "glide.speaker")
    private static let startLimit: TimeInterval = 3
    private var job: Task<Void, Never>?
    private var kokoro: KokoroAneManager?

    /// What to say for a finished request, or nil to stay quiet: Glide only talks back to someone who talked
    /// to it, and only when there is an answer or a question. "Done" after an action is noise.
    /// Only a short summary is read out (the full reply stays on screen); a closing question is always kept.
    nonisolated static func line(for reply: String, request: String?, acted: Bool, enabled: Bool,
                                 sentences limit: Int = Prefs.spokenSentences) -> String? {
        guard enabled, let request, request.range(of: #"^\((spoken|heard hands-free)\)"#, options: .regularExpression) != nil else { return nil }
        let hasBlock = reply.contains("```") || reply.range(of: #"(?m)^\s*([-*+]|\d+[.)])\s+\S"#, options: .regularExpression) != nil
        let text = reply.replacingOccurrences(of: #"(?s)```.*?(```|$)"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"https?://\S+"#, with: "a link", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^\s*([-*+]|\d+[.)])\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[*_`#>|]"#, with: "", options: .regularExpression)
        let all = sentences(in: text)
        guard let last = all.last, !acted || last.endsInQuestion else { return nil }
        // A list or code is for reading: one sentence points at it.
        let keep = limit <= 0 ? all.count : hasBlock ? 1 : limit
        guard all.count > keep else { return all.joined(separator: " ") }
        var picked = Array(all.prefix(keep))
        if last.endsInQuestion { picked = Array(all.prefix(max(1, keep - 1))) + [last] }
        return picked.joined(separator: " ")
    }

    /// Splits on . ? ! । ؟ before a space, on 。！？ anywhere, since no space follows those, and on line breaks. A line
    /// with no end mark gets a full stop so the voice pauses.
    nonisolated static func sentences(in text: String) -> [String] {
        var out: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            var current = ""
            let chars = Array(line)
            for (i, c) in chars.enumerated() {
                current.append(c)
                let ends = "。！？".contains(c) || (".?!।؟".contains(c) && (i + 1 == chars.count || chars[i + 1].isWhitespace))
                if ends,
                   c != "." || !isAbbreviation(current, next: chars[(i + 1)...].first { !$0.isWhitespace }) {
                    out.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                }
            }
            let rest = current.trimmingCharacters(in: .whitespaces)
            if let end = rest.last { out.append(":;,".contains(end) ? rest : rest + ".") }
        }
        return out.filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
    }

    /// Whether the full stop at the end of `text` belongs to "Dr." or "e.g." and the sentence goes on with `next`.
    private nonisolated static func isAbbreviation(_ text: String, next: Character?) -> Bool {
        guard let next, let last = text.dropLast().split(whereSeparator: \.isWhitespace).last else { return false }
        let word = last.drop { "([\"'“‘".contains($0) }.lowercased()
        if ["etc", "no", "approx", "a.m", "p.m"].contains(word) { return !next.isUppercase }
        // "I" ends a sentence far more often than it is an initial.
        if word.count == 1 { return word != "i" && word.first?.isLetter == true }
        return ["mr", "mrs", "ms", "dr", "prof", "jr", "sr", "st", "vs", "e.g", "i.e"].contains(word)
    }

    /// A Mac voice, as far as choosing one goes.
    struct Voice: Equatable, Sendable {
        var id: String
        var language: String
        /// 1 is the basic one, 2 enhanced and 3 premium.
        var quality: Int
        var name = ""
        var novelty = false
        /// Old voices Apple keeps for people who rely on them; they sound like a machine.
        var robotic: Bool { id.contains(".eloquence.") || id.contains(".speech.synthesis.voice.") }
    }

    /// Every voice on this Mac, for choosing one and for the picker in Settings. Slow, so never on the main thread.
    nonisolated static func installedVoices() -> [Voice] {
        AVSpeechSynthesisVoice.speechVoices().map {
            Voice(id: $0.identifier, language: $0.language, quality: $0.quality.rawValue, name: $0.name,
                  novelty: $0.voiceTraits.contains(.isNoveltyVoice))
        }
    }

    private nonisolated static func base(_ language: String) -> String { String(language.prefix { $0 != "-" && $0 != "_" }).lowercased() }

    /// The language to read `text` in. `spoken` is the one the user talks to Glide in, which short text goes by.
    nonisolated static func language(of text: String, spoken: String) -> String {
        if TextPolish.hasDevanagari(text) { return "hi" }
        // Hindi in Roman letters is read by the default voice.
        let usual = base(spoken) == "hi" ? "en" : base(spoken)
        guard text.count >= 30 else { return usual }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (top, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= 0.95 else { return usual }
        let found = base(top.rawValue)
        // Hindi in Roman letters is taken for other languages, most often Indonesian; real ones score near 1.
        return ["id", "ms"].contains(found) && found != usual ? usual : found
    }

    /// The voice for a language, or nil to leave it to macOS. `usual` is the one macOS would take.
    nonisolated static func voice(for language: String, in all: [Voice], picked: String, region: String, usual: Voice?) -> String? {
        let fitting = all.filter { base($0.language) == base(language) }
        if fitting.contains(where: { $0.id == picked }) { return picked }
        // The voice chosen in macOS stays, unless it is the basic one and a better one is installed.
        let speaksIt = usual.map { base($0.language) == base(language) } ?? false
        if speaksIt, let usual, usual.quality > 1 { return nil }
        let rank = { (voice: Voice) in (voice.language == region ? 1 : 0, voice.quality) }
        return fitting.filter { !$0.novelty && !$0.robotic && ($0.quality > 1 || !speaksIt) }.max { rank($0) < rank($1) }?.id
    }

    /// Empty until they have been listed, a moment after launch.
    private var voices: [Voice] = []
    /// The one macOS takes when none is named.
    private var usualVoice: Voice?
    /// The language of the reply being read.
    private var replyLanguage = "en"

    private func listVoices() {
        Task.detached(priority: .utility) {
            let all = Self.installedVoices(), usual = AVSpeechSynthesisVoice(language: nil)?.identifier
            await MainActor.run {
                self.voices = all
                self.usualVoice = all.first { $0.id == usual }
            }
        }
    }

    override init() {
        super.init()
        system.delegate = self
        listVoices()
        NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.listVoices() }
        }
    }

    static func download(into folder: URL) async throws {
        let manager = KokoroAneManager(directory: folder)
        try await manager.initialize()
        _ = try await manager.synthesize(text: "Ready.")
    }

    func forget() {
        kokoro = nil
        ahead.drop()
        // The rest of a reply being read would download the deleted voice again.
        useKokoro = false
    }

    /// Plays the text one sentence at a time, so skip() can jump ahead.
    func speak(_ text: String) {
        halt()
        queue = Self.sentences(in: text)
        guard !queue.isEmpty else { return stop() }
        if Date().timeIntervalSince(lastSpokeAt) >= 8 { spoken = "" }
        // The downloaded voice reads English; anything in another script goes to macOS.
        let english = text.unicodeScalars.allSatisfy { $0.value < 0x250 || (0x2000...0x206F).contains($0.value) }
        replyLanguage = Self.language(of: text, spoken: Prefs.language)
        useKokoro = SpeechModelStore.shared.selectedVoice == .kokoro && english && replyLanguage == "en"
        speaking = true
        playNext()
    }

    /// Cuts the current sentence and goes on with the next one.
    func skip() {
        guard speaking else { return }
        halt()
        playNext()
    }

    /// How long the downloaded voice fades out when the user talks over it: quick enough to feel instant,
    /// long enough not to click. The macOS voice has no fade and stops at once.
    nonisolated static let cutInFade: TimeInterval = 0.1

    /// `fading` is for the user cutting in. Nothing left in the reply is said afterwards either way.
    func stop(fading: Bool = false) {
        if fading, let player {
            self.player = nil
            audio.async { player.setVolume(0, fadeDuration: Self.cutInFade) }
            audio.asyncAfter(deadline: .now() + Self.cutInFade) { player.stop() }
        }
        queue = []
        halt()
        ahead.drop()
        speaking = false
    }

    private func halt() {
        job?.cancel()
        job = nil
        dropPlayer()
        utterance = nil
        if system.isSpeaking { system.stopSpeaking(at: .immediate) }
    }

    /// Queued behind a start that is still waiting, so a late one is silenced at once.
    private func dropPlayer() {
        guard let player else { return }
        self.player = nil
        audio.async { player.stop() }
    }

    /// What `play` answered, or nil when it has not in `seconds`.
    nonisolated static func start(within seconds: TimeInterval, on queue: DispatchQueue, _ play: @escaping () -> Bool) async -> Bool? {
        await SavedSpeech.firstAnswer(within: seconds) { finish in
            queue.async { finish(play()) }
            return {}
        }
    }

    /// The next sentence, made by the downloaded voice while the current one plays, so there is no gap.
    private lazy var ahead = SentenceAhead { [weak self] in try await self?.synthesize($0) ?? Data() }

    private func synthesize(_ sentence: String) async throws -> Data {
        if let kokoro { return try await kokoro.synthesize(text: sentence) }
        let manager = KokoroAneManager(directory: SpeechModelStore.shared.folder(.kokoro))
        try await manager.initialize()
        kokoro = manager
        return try await manager.synthesize(text: sentence)
    }

    private func playNext() {
        guard speaking, !queue.isEmpty else { return stop() }
        let sentence = queue.removeFirst()
        spoken = String((spoken.isEmpty ? sentence : spoken + " " + sentence).suffix(600))
        lastSpokeAt = Date()
        onSentence(sentence)
        guard useKokoro else { return sayWithSystem(sentence) }
        job = Task { @MainActor in
            do {
                let wav = try await ahead.audio(for: sentence)
                try Task.checkCancellation()
                let player = try AVAudioPlayer(data: wav)
                player.delegate = self
                self.player = player
                let rate = VoicePrefs.replyRate, length = player.duration / rate
                let started = await Self.start(within: Self.startLimit, on: audio) {
                    player.enableRate = rate != 1
                    player.rate = Float(rate)
                    return player.play()
                }
                try Task.checkCancellation()
                guard started == true else {
                    dropPlayer()
                    if started == nil {
                        VoiceLog.add("speaker: the sound output did not start in time")
                        // The old queue is still held by the stuck start.
                        audio = DispatchQueue(label: "glide.speaker")
                    }
                    throw GlideError("could not play")
                }
                if let next = queue.first { ahead.prepare(next) }
                // The end is normally reported by the player; a report that never comes must not leave Glide "speaking".
                try await Task.sleep(nanoseconds: UInt64((length + 2) * 1_000_000_000))
                finished(player)
            } catch {
                guard !Task.isCancelled else { return }
                VoiceLog.add("speaker: the downloaded voice failed, using the Mac voice: \(VoiceLog.describe(error))")
                useKokoro = false
                sayWithSystem(sentence)
            }
        }
    }

    private func sayWithSystem(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        let language = TextPolish.hasDevanagari(text) ? "hi" : replyLanguage
        let mac = usualVoice?.language ?? AVSpeechSynthesisVoice.currentLanguageCode()
        let region = [Prefs.language, mac].first { Self.base($0) == language } ?? (language == "hi" ? "hi-IN" : language)
        if let id = Self.voice(for: language, in: voices, picked: VoicePrefs.replyVoice, region: region, usual: usualVoice) {
            utterance.voice = AVSpeechSynthesisVoice(identifier: id)
        } else if Self.base(mac) != language {
            utterance.voice = AVSpeechSynthesisVoice(language: region)
        }
        utterance.rate = min(max(AVSpeechUtteranceDefaultSpeechRate * Float(VoicePrefs.replyRate), AVSpeechUtteranceMinimumSpeechRate),
                             AVSpeechUtteranceMaximumSpeechRate)
        self.utterance = utterance
        system.speak(utterance)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in
            guard let current = self.player, ObjectIdentifier(current) == id else { return }
            self.finished(current)
        }
    }

    private func finished(_ player: AVAudioPlayer) {
        guard self.player === player else { return }
        dropPlayer()
        playNext()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let current = self.utterance, ObjectIdentifier(current) == id else { return }
            self.utterance = nil
            self.playNext()
        }
    }
}
