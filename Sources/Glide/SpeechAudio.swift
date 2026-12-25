import AVFoundation
import Foundation

/// The audio of what is being said right now, as the 16 kHz mono samples the speech models take.
/// Fed from the audio thread, read from the main one.
final class SpeechAudio {
    static let rate = 16_000.0
    /// Kept from before the recogniser notices speech, so the first word is not clipped.
    private static let leadIn = Int(rate * 3)
    private static let longest = Int(rate * 120)
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!

    private let lock = NSLock()
    private var samples: [Float] = []
    private var speaking = false
    /// The start of this utterance no longer fits, so a model would return only the end of it.
    private var truncated = false
    private var converter: AVAudioConverter?

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            if converter?.inputFormat != buffer.format {
                converter = Self.converter(from: buffer.format)
            }
            guard let converter, let out = Self.convert(buffer, with: converter), let data = out.floatChannelData?[0] else { return }
            samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
            let keep = speaking ? Self.longest : Self.leadIn
            if samples.count > keep + Int(Self.rate) {
                samples.removeFirst(samples.count - keep)
                if speaking { truncated = true }
            }
        }
    }

    /// Call once words are arriving: from here the audio is kept whole.
    func speechStarted() {
        lock.withLock { speaking = true }
    }

    /// Everything since the last call, leaving nothing behind. Empty if it was too long to keep whole,
    /// which leaves the built-in recogniser's full text in use.
    func take() -> [Float] {
        lock.withLock {
            flush()
            defer {
                samples = []
                speaking = false
                truncated = false
            }
            return truncated ? [] : samples
        }
    }

    /// A copy of everything heard so far, left in place. Copied here, not on the audio thread's next append.
    func peek() -> [Float] {
        lock.withLock { truncated ? [] : samples.withUnsafeBufferPointer { Array($0) } }
    }

    private func flush() {
        guard let converter else { return }
        if let out = Self.drain(converter), let data = out.floatChannelData?[0] {
            samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
        }
    }

    static func converter(from: AVAudioFormat) -> AVAudioConverter? {
        let converter = AVAudioConverter(from: from, to: format)
        // Stereo is mixed, or a silent left channel loses the voice. With more channels, mixing gives pure
        // silence, so the first one is taken.
        if from.channelCount == 2 { converter?.downmix = true }
        if from.channelCount > 2 { converter?.channelMap = [0] }
        return converter
    }

    /// The first channel alone. Echo cancellation gives several, which the recognisers hear as silence.
    static func firstChannel(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let from = buffer.floatChannelData,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate,
                                       channels: 1, interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
              let to = out.floatChannelData else { return nil }
        out.frameLength = buffer.frameLength
        let step = buffer.stride
        for i in 0..<Int(buffer.frameLength) { to[0][i] = from[0][i * step] }
        return out
    }

    /// One microphone buffer as 16 kHz mono, through a converter made for its format.
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * rate / buffer.format.sampleRate) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }

    /// The converter holds back the newest few milliseconds, which are the end of the last word.
    /// Returns them and resets the converter for the next utterance.
    static func drain(_ converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        defer { converter.reset() }
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { return nil }
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            status.pointee = .endOfStream
            return nil
        }
        return error == nil ? out : nil
    }

    /// Silence makes speech models invent sentences, so audio with nothing in it is never sent to one.
    static func worthTranscribing(_ samples: [Float]) -> Bool {
        guard samples.count >= Int(rate * 0.3) else { return false }
        var peak: Float = 0
        for s in samples { peak = max(peak, abs(s)) }
        return peak > 0.01
    }

    /// What speech models typically invent from noise. Only trusted when the live recogniser heard words too.
    static func isNoiseHallucination(_ text: String) -> Bool {
        let said = EchoFilter.words(text).joined(separator: " ")
        return said.isEmpty || ["thank you", "thanks for watching", "you", "bye"].contains(said)
    }

    /// Lines Whisper learned from subtitles and writes on near-silent audio, spelled as `EchoFilter.words` gives them.
    private static let credits = Set([
        "thanks for watching", "thank you for watching", "thank you so much for watching", "please subscribe",
        "please subscribe to my channel", "please like and subscribe", "like and subscribe", "don't forget to like and subscribe",
        "subtitles by the amara.org community", "subtitles by amara.org",
        "untertitel der amara.org-community", "untertitel von stephanie geiges", "untertitel im auftrag des zdf für funk, 2017",
        "vielen dank fürs zuschauen",
        "sous-titres réalisés par la communauté d'amara.org", "sous-titres réalisés para la communauté d'amara.org",
        "merci d'avoir regardé cette vidéo",
        "subtítulos realizados por la comunidad de amara.org", "subtítulos por la comunidad de amara.org", "gracias por ver el video",
        "वीडियो देखने के लिए धन्यवाद", "देखने के लिए धन्यवाद", "कृपया सब्सक्राइब करें", "चैनल को सब्सक्राइब करें",
    ].map { EchoFilter.words($0).joined(separator: " ") })

    /// Text a model makes up when there is no speech: a subtitle credit, one word over and over, or only tags such as
    /// "(coughing)". True only when that is all there is, so brackets in real dictation stay.
    static func isInvented(_ text: String) -> Bool {
        let said = EchoFilter.words(text)
        if credits.contains(said.joined(separator: " ")) || (said.count >= 4 && Set(said).count == 1) { return true }
        let rest = text.replacingOccurrences(of: #"\([^)]*\)|\*[^*]*\*"#, with: "", options: .regularExpression)
        return !rest.contains { $0.isLetter || $0.isNumber }
    }

    /// Whisper given the word list as a prompt sometimes writes the list back out of silence: nothing but listed
    /// words, at least two of them. One listed word on its own is kept, since a name can be all someone says.
    static func repeatsPrompt(_ text: String, words list: [String]) -> Bool {
        let said = EchoFilter.words(text)
        let entries = list.map { EchoFilter.words($0) }.filter { !$0.isEmpty }
        guard !said.isEmpty, Set(said).isSubset(of: Set(entries.flatMap { $0 })) else { return false }
        return entries.filter { entry in entry.allSatisfy(said.contains) }.count >= 2
    }

    /// A model's output without the markers it uses for non-speech.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[[^\]]*\]|<\|[^|]*\|>|\((?:music|silence|inaudible|applause|laughter)\)"#,
                                  with: " ", options: [.regularExpression, .caseInsensitive])
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
