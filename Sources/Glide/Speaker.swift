import AVFoundation
import FluidAudio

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
        guard let last = all.last, !acted || last.hasSuffix("?") else { return nil }
        // A list or code is for reading: one sentence points at it.
        let keep = limit <= 0 ? all.count : hasBlock ? 1 : limit
        guard all.count > keep else { return all.joined(separator: " ") }
        var picked = Array(all.prefix(keep))
        if last.hasSuffix("?") { picked = Array(all.prefix(max(1, keep - 1))) + [last] }
        return picked.joined(separator: " ")
    }

    /// Splits on . ? ! । and line breaks. A line with no end mark gets a full stop so the voice pauses.
    nonisolated static func sentences(in text: String) -> [String] {
        var out: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            var current = ""
            let chars = Array(line)
            for (i, c) in chars.enumerated() {
                current.append(c)
                if ".?!।".contains(c), i + 1 == chars.count || chars[i + 1].isWhitespace {
                    out.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                }
            }
            let rest = current.trimmingCharacters(in: .whitespaces)
            if let end = rest.last { out.append(":;,".contains(end) ? rest : rest + ".") }
        }
        return out.filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
    }

    override init() {
        super.init()
        system.delegate = self
    }

    static func download(into folder: URL) async throws {
        let manager = KokoroAneManager(directory: folder)
        try await manager.initialize()
        _ = try await manager.synthesize(text: "Ready.")
    }

    func forget() {
        kokoro = nil
    }

    /// Plays the text one sentence at a time, so skip() can jump ahead.
    func speak(_ text: String) {
        halt()
        queue = Self.sentences(in: text)
        guard !queue.isEmpty else { return stop() }
        if Date().timeIntervalSince(lastSpokeAt) >= 8 { spoken = "" }
        // The downloaded voice reads English; anything in another script goes to macOS.
        let english = text.unicodeScalars.allSatisfy { $0.value < 0x250 || (0x2000...0x206F).contains($0.value) }
        useKokoro = SpeechModelStore.shared.selectedVoice == .kokoro && english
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
            player.setVolume(0, fadeDuration: Self.cutInFade)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.cutInFade) { player.stop() }
        }
        queue = []
        halt()
        speaking = false
    }

    private func halt() {
        job?.cancel()
        job = nil
        player?.stop()
        player = nil
        utterance = nil
        if system.isSpeaking { system.stopSpeaking(at: .immediate) }
    }

    // shortcut: each sentence is made only when its turn comes, so the downloaded voice pauses briefly between
    // sentences; make the next one while the current plays if that gap is noticeable.
    private func playNext() {
        guard speaking, !queue.isEmpty else { return stop() }
        let sentence = queue.removeFirst()
        spoken = String((spoken.isEmpty ? sentence : spoken + " " + sentence).suffix(600))
        lastSpokeAt = Date()
        onSentence(sentence)
        guard useKokoro else { return sayWithSystem(sentence) }
        let folder = SpeechModelStore.shared.folder(.kokoro)
        job = Task { @MainActor in
            do {
                let manager: KokoroAneManager
                if let kokoro {
                    manager = kokoro
                } else {
                    manager = KokoroAneManager(directory: folder)
                    try await manager.initialize()
                    kokoro = manager
                }
                let wav = try await manager.synthesize(text: sentence)
                try Task.checkCancellation()
                let player = try AVAudioPlayer(data: wav)
                player.delegate = self
                self.player = player
                if !player.play() { throw GlideError("could not play") }
            } catch {
                guard !Task.isCancelled else { return }
                useKokoro = false
                sayWithSystem(sentence)
            }
        }
    }

    private func sayWithSystem(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        if TextPolish.hasDevanagari(text) { utterance.voice = AVSpeechSynthesisVoice(language: "hi-IN") }
        self.utterance = utterance
        system.speak(utterance)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in
            guard let current = self.player, ObjectIdentifier(current) == id else { return }
            self.player = nil
            self.playNext()
        }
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
