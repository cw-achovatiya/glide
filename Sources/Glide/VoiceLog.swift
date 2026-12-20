import AVFoundation
import AppKit
import Speech

/// What the microphone and speech-to-text did, for working out why Glide did not hear someone on a Mac
/// we can't see. Never holds the words that were said.
enum VoiceLog {
    private static let queue = DispatchQueue(label: "glide.voicelog")
    private static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".glide/voice.log")
    private static let keep = 400

    static func add(_ event: String) {
        let at = Date()
        queue.async {
            let stamp = at.formatted(.iso8601.dateSeparator(.dash).time(includingFractionalSeconds: false).timeZone(separator: .omitted))
            var lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").suffix(keep - 1).map(String.init)
            lines.append("\(stamp)  \(event)")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    static func describe(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.domain) \(e.code): \(e.localizedDescription)"
    }

    static func peak(_ samples: [Float]) -> String {
        let loudest = samples.reduce(Float(0)) { max($0, abs($1)) }
        return String(format: "%.1fs of audio, loudest %.3f", Double(samples.count) / SpeechAudio.rate, loudest)
    }

    @MainActor static func copyReport() {
        let power = Power.saved
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: Prefs.language))
        let lines = [
            "Glide voice report",
            glideVersion,
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Microphone: \(AVCaptureDevice.default(for: .audio)?.localizedName ?? "none found")",
            "Missing: \(Permission.missing.map(\.title).joined(separator: ", "))",
            "Language: \(Prefs.language), on device: \(recognizer?.supportsOnDeviceRecognition == true), available: \(recognizer?.isAvailable == true)",
            "Speech model: \(SpeechModelStore.shared.selected.name)",
            "Assistant: \(power.assistantActive()), voice typing: \(power.dictationActive()), paused: \(power.paused()), hands-free: \(Prefs.handsFree)",
            "",
            queue.sync { (try? String(contentsOf: url, encoding: .utf8)) ?? "(no voice activity logged yet)" },
        ]
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(lines.joined(separator: "\n"), forType: .string)
    }
}

/// How long each step between speech and a started request took. Only times, never words.
enum SpeechTiming {
    /// What the hands-free listener measured before the words reached the app.
    struct Delivered {
        var waited: TimeInterval
        var transcribed: Duration
    }

    static func ms(_ d: Duration) -> Int {
        let c = d.components
        return Int(c.seconds * 1000 + c.attoseconds / 1_000_000_000_000_000)
    }

    static func handsFree(_ d: Delivered, decided: Duration, verdict: String, early: Bool, started: Duration?) -> String {
        var line = String(format: "timing: hands-free waited %.1fs (pause rule), re-transcribed %d ms, decided %d ms (%@%@)",
                          d.waited, ms(d.transcribed), ms(decided), verdict, early ? ", from the early check" : "")
        if let started { line += ", started task \(ms(started)) ms after" }
        return line
    }

    static func key(transcribed: Duration, submitted: Duration) -> String {
        "timing: key transcribed \(ms(transcribed)) ms, submitted \(ms(submitted)) ms after"
    }
}
