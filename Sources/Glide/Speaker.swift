import AVFoundation
import FluidAudio

/// Says Glide's replies out loud, with the downloaded voice if there is one and the macOS voice otherwise.
@MainActor
final class Speaker: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()

    /// Told when speech starts and ends, so the microphone can be closed in between.
    var onChange: (Bool) -> Void = { _ in }
    private(set) var speaking = false {
        didSet { if speaking != oldValue { onChange(speaking) } }
    }

    private let system = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var job: Task<Void, Never>?
    private var kokoro: KokoroAneManager?

    /// What to say for a finished request, or nil to stay quiet: Glide only talks back to someone who talked
    /// to it, and only when there is an answer or a question. "Done" after an action is noise.
    nonisolated static func line(for reply: String, request: String?, acted: Bool, enabled: Bool) -> String? {
        guard enabled, let request, request.range(of: #"^\((spoken|heard hands-free)\)"#, options: .regularExpression) != nil else { return nil }
        let text = reply.replacingOccurrences(of: #"https?://\S+"#, with: "a link", options: .regularExpression)
            .replacingOccurrences(of: #"[*_`#>]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !acted || text.hasSuffix("?") else { return nil }
        guard text.count > 400 else { return text }
        let head = text.prefix(400)
        guard let stop = head.lastIndex(where: { ".?!।".contains($0) }) else { return String(head) }
        return String(head[...stop])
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

    func speak(_ text: String) {
        stop()
        speaking = true
        let store = SpeechModelStore.shared
        // The downloaded voice reads English; anything in another script goes to macOS.
        let english = text.unicodeScalars.allSatisfy { $0.value < 0x250 || (0x2000...0x206F).contains($0.value) }
        guard store.selectedVoice == .kokoro, english else { return sayWithSystem(text) }
        let folder = store.folder(.kokoro)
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
                let wav = try await manager.synthesize(text: text)
                try Task.checkCancellation()
                let player = try AVAudioPlayer(data: wav)
                player.delegate = self
                self.player = player
                if !player.play() { throw GlideError("could not play") }
            } catch {
                guard !Task.isCancelled else { return }
                sayWithSystem(text)
            }
        }
    }

    func stop() {
        job?.cancel()
        job = nil
        player?.stop()
        player = nil
        if system.isSpeaking { system.stopSpeaking(at: .immediate) }
        speaking = false
    }

    private func sayWithSystem(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        if TextPolish.hasDevanagari(text) { utterance.voice = AVSpeechSynthesisVoice(language: "hi-IN") }
        system.speak(utterance)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in
            if let current = self.player, ObjectIdentifier(current) == id { self.stop() }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if !self.system.isSpeaking { self.speaking = false }
        }
    }
}
