import AVFoundation
import Foundation
import os

/// How long audio that was understood is kept, for trying again after a mishearing.
enum AudioBackupKeep: String, CaseIterable {
    case off, fiveMinutes, hour

    var seconds: TimeInterval {
        switch self {
        case .off: return 0
        case .fiveMinutes: return 300
        case .hour: return 3600
        }
    }
}

/// A short-lived copy of each utterance's audio, so a failed transcription never costs the user what they said.
/// Audio that was understood is deleted at once (or after the time picked in Prefs); audio that wasn't is kept
/// a day, until it is retried or dismissed. It stays on this Mac, as 16 kHz mono (about 2 MB a minute).
/// Each recorder (push-to-talk, hands-free) has its own instance on the same folder, so one never closes or
/// deletes what the other is recording.
final class AudioBackup: @unchecked Sendable {
    static let shared = AudioBackup()
    /// How long an utterance nobody has marked yet is kept, at least: it may hold speech that was not acted on.
    static let keepSeconds: TimeInterval = 900
    static let failedKeepSeconds: TimeInterval = 86_400
    static let capBytes = 200_000_000

    static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glide/audio-backup")
    }

    private static let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: SpeechAudio.rate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
    ]

    private let folder: URL
    private let keep: () -> TimeInterval
    private let cap: Int
    private let queue = DispatchQueue(label: "glide.audio-backup")
    private struct Gate {
        var next = 0
        var open: Int?
    }

    /// Read on the audio thread, so buffers outside an utterance are dropped before any copying.
    private let gate = OSAllocatedUnfairLock(initialState: Gate())
    /// Files any instance is still writing, which no instance's clean-up may delete.
    private static let writing = OSAllocatedUnfairLock(initialState: Set<String>())
    /// The utterance the queue is writing; buffers tagged with another one are dropped.
    private var accepting: Int?
    private var file: AVAudioFile?
    private var url: URL?
    private var last: URL?
    private var converter: AVAudioConverter?

    init(folder: URL = AudioBackup.defaultFolder, keep: @escaping () -> TimeInterval = { Prefs.audioBackupKeep.seconds },
         cap: Int = AudioBackup.capBytes) {
        self.folder = folder
        self.keep = keep
        self.cap = cap
        queue.async { self.purgeExpired() }
    }

    static func expired(_ created: Date, now: Date, keep: TimeInterval) -> Bool {
        now.timeIntervalSince(created) >= keep
    }

    /// Starts a new utterance and returns its id, which `end(_:)` and `discard(_:)` can be limited to.
    @discardableResult
    func begin() -> Int {
        let id = gate.withLock { g -> Int in
            g.next += 1
            g.open = g.next
            return g.next
        }
        queue.async {
            self.close()
            self.purgeExpired()
            self.accepting = id
        }
        return id
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let id = gate.withLock({ $0.open }), let copy = Self.copy(buffer) else { return }
        queue.async { if self.accepting == id { self.write(copy) } }
    }

    /// Closes the utterance, or with an id only that one if it is still open. Nil when no audio came in.
    func end(_ id: Int? = nil) -> URL? {
        gate.withLock { if id == nil || $0.open == id { $0.open = nil } }
        return queue.sync { id == nil || accepting == id ? close() : nil }
    }

    /// Deletes the open utterance, or the last one if none is open. With an id, only that utterance while it is open.
    func discard(_ id: Int? = nil) {
        gate.withLock { if id == nil || $0.open == id { $0.open = nil } }
        queue.sync {
            if let id, accepting != id { return }
            accepting = nil
            if let url {
                file = nil
                converter = nil
                self.url = nil
                Self.writing.withLock { _ = $0.remove(url.lastPathComponent) }
                remove(url)
            } else if id == nil, let last {
                remove(last)
            }
            if id == nil { last = nil }
        }
    }

    /// Transcription failed: keep it a day.
    func markFailed(_ url: URL) {
        queue.sync {
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            try? FileManager.default.removeItem(at: Self.understoodMarker(url))
            FileManager.default.createFile(atPath: Self.marker(url).path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
    }

    /// Transcription worked and was acted on: gone now, or after the time picked in Prefs.
    func markSucceeded(_ url: URL) {
        queue.sync {
            try? FileManager.default.removeItem(at: Self.marker(url))
            guard keep() > 0 else { return remove(url) }
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            FileManager.default.createFile(atPath: Self.understoodMarker(url).path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
    }

    func dismiss(_ url: URL) {
        queue.sync { remove(url) }
    }

    /// The newest closed utterance that has not expired.
    func latest() -> URL? {
        queue.sync {
            let now = Date()
            return saved().filter { !isExpired($0, now: now) }.max { $0.date < $1.date }?.url
        }
    }

    /// Deletes every backup, the open one included.
    func purge() {
        gate.withLock { $0.open = nil }
        queue.sync {
            accepting = nil
            file = nil
            converter = nil
            if let url { Self.writing.withLock { _ = $0.remove(url.lastPathComponent) } }
            url = nil
            last = nil
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// A saved utterance as the 16 kHz mono samples the speech models take.
    static func samples(of url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil,
              let data = buffer.floatChannelData?[0]
        else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
    }

    // MARK: - On the queue

    private func write(_ buffer: AVAudioPCMBuffer) {
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: SpeechAudio.format)
            converter?.downmix = true
        }
        guard let converter, let out = SpeechAudio.convert(buffer, with: converter), out.frameLength > 0 else { return }
        if file == nil { create() }
        try? file?.write(from: out)
    }

    private func create() {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let target = folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8)).caf")
        // Marked before the file exists, so another recorder's clean-up never sees it as closed.
        Self.writing.withLock { _ = $0.insert(target.lastPathComponent) }
        guard let made = try? AVAudioFile(forWriting: target, settings: Self.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        else {
            Self.writing.withLock { _ = $0.remove(target.lastPathComponent) }
            return
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        file = made
        url = target
    }

    @discardableResult
    private func close() -> URL? {
        accepting = nil
        if let converter, let file, let rest = SpeechAudio.drain(converter), rest.frameLength > 0 {
            try? file.write(from: rest)
        }
        let frames = file?.length ?? 0
        converter = nil
        // Releasing the file closes it.
        file = nil
        guard let closed = url else { return nil }
        url = nil
        Self.writing.withLock { _ = $0.remove(closed.lastPathComponent) }
        guard frames > 0 else {
            remove(closed)
            return nil
        }
        last = closed
        enforceCap()
        queue.asyncAfter(deadline: .now() + unmarkedKeep + 1) { self.purgeExpired() }
        return closed
    }

    private var unmarkedKeep: TimeInterval { max(keep(), Self.keepSeconds) }

    private func remove(_ target: URL) {
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.removeItem(at: Self.marker(target))
        try? FileManager.default.removeItem(at: Self.understoodMarker(target))
        if last?.lastPathComponent == target.lastPathComponent { last = nil }
    }

    private static func marker(_ url: URL) -> URL { url.appendingPathExtension("failed") }
    private static func understoodMarker(_ url: URL) -> URL { url.appendingPathExtension("understood") }

    private struct Saved {
        let url: URL
        let date: Date
        let size: Int
        let failed: Bool
        let understood: Bool
    }

    /// Closed utterances on disk; files any instance is still writing are left out.
    private func saved() -> [Saved] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        let names = Set(all.map(\.lastPathComponent))
        let open = Self.writing.withLock { $0 }
        return all.compactMap { item in
            guard item.pathExtension == "caf", !open.contains(item.lastPathComponent), let values = try? item.resourceValues(forKeys: Set(keys)) else { return nil }
            return Saved(url: item, date: values.contentModificationDate ?? .distantPast, size: values.fileSize ?? 0,
                         failed: names.contains(Self.marker(item).lastPathComponent),
                         understood: names.contains(Self.understoodMarker(item).lastPathComponent))
        }
    }

    private func isExpired(_ item: Saved, now: Date) -> Bool {
        let limit = item.failed ? Self.failedKeepSeconds : item.understood ? keep() : unmarkedKeep
        return Self.expired(item.date, now: now, keep: limit)
    }

    private func purgeExpired() {
        let now = Date()
        for item in saved() where isExpired(item, now: now) { remove(item.url) }
        enforceCap()
    }

    /// Over the cap, the oldest understood audio goes first, then audio nobody marked, and failures last.
    private func enforceCap() {
        var items = saved()
        var total = items.reduce(0) { $0 + $1.size }
        guard total > cap else { return }
        let rank = { (item: Saved) in item.failed ? 2 : item.understood ? 0 : 1 }
        items.sort { (rank($0), $0.date) < (rank($1), $1.date) }
        for item in items where total > cap {
            remove(item.url)
            total -= item.size
        }
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0, let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (source, target) in zip(from, to) {
            guard let src = source.mData, let dst = target.mData else { continue }
            memcpy(dst, src, Int(min(source.mDataByteSize, target.mDataByteSize)))
        }
        return copy
    }
}
