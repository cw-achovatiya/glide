import AVFoundation
import Foundation
import Testing
@testable import Glide

struct AudioBackupTests {
    private func makeFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glide-backup-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sine(seconds: Double = 0.5) -> AVAudioPCMBuffer {
        let rate = 48_000.0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = 0.5 * sin(Float(i) * 2 * .pi * 440 / Float(rate)) }
        return buffer
    }

    private func record(_ backup: AudioBackup) -> URL? {
        backup.begin()
        backup.append(sine())
        return backup.end()
    }

    private func age(_ url: URL, _ seconds: TimeInterval) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: url.path)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func expiryIsInclusiveOfTheLimit() {
        let now = Date()
        #expect(!AudioBackup.expired(now.addingTimeInterval(-899), now: now, keep: 900))
        #expect(AudioBackup.expired(now.addingTimeInterval(-900), now: now, keep: 900))
    }

    @Test func recordsAPrivate16kFile() throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let backup = AudioBackup(folder: dir, keep: { 0 })
        let url = try #require(record(backup))
        let samples = try #require(AudioBackup.samples(of: url))
        #expect(abs(samples.count - 8_000) < 1_200)
        #expect(backup.latest()?.lastPathComponent == url.lastPathComponent)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        backup.begin()
        #expect(backup.end() == nil)
    }

    @Test func understoodAudioIsDeletedAtOnceWhenOff() throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let off = AudioBackup(folder: dir, keep: { AudioBackupKeep.off.seconds })
        let gone = try #require(record(off))
        off.markSucceeded(gone)
        #expect(!exists(gone))

        let kept = AudioBackup(folder: dir, keep: { AudioBackupKeep.fiveMinutes.seconds })
        let url = try #require(record(kept))
        kept.markSucceeded(url)
        #expect(exists(url))
    }

    @Test func eachClassExpiresOnItsOwnClock() throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let backup = AudioBackup(folder: dir, keep: { 0 })
        let failedRecent = try #require(record(backup))
        let failedOld = try #require(record(backup))
        let unmarkedRecent = try #require(record(backup))
        let unmarkedOld = try #require(record(backup))
        backup.markFailed(failedRecent)
        backup.markFailed(failedOld)
        try age(failedRecent, 2 * 3600)
        try age(failedOld, AudioBackup.failedKeepSeconds + 60)
        try age(unmarkedRecent, 60)
        try age(unmarkedOld, AudioBackup.keepSeconds + 60)

        backup.begin()
        _ = backup.end()

        #expect(exists(failedRecent))
        #expect(!exists(failedOld))
        #expect(exists(unmarkedRecent))
        #expect(!exists(unmarkedOld))
    }

    @Test func capDeletesUnderstoodAudioBeforeFailures() throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let names = ["a.caf", "b.caf", "c.caf"]
        let urls = names.map { dir.appendingPathComponent($0) }
        for (url, seconds) in zip(urls, [30.0, 40, 10]) {
            try Data(count: 1_000).write(to: url)
            try age(url, seconds)
        }
        // b is the oldest, but it failed.
        try Data().write(to: urls[1].appendingPathExtension("failed"))

        let backup = AudioBackup(folder: dir, keep: { 3600 }, cap: 1_500)
        backup.begin()
        _ = backup.end()

        #expect(urls.map(exists) == [false, true, false])
    }

    @Test func audioNotActedOnOutlivesAShortKeepButUnderstoodAudioDoesNot() throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let backup = AudioBackup(folder: dir, keep: { AudioBackupKeep.fiveMinutes.seconds })
        let ignored = try #require(record(backup))
        let acted = try #require(record(backup))
        backup.markSucceeded(acted)
        try age(ignored, 600)
        try age(acted, 600)

        backup.begin()
        _ = backup.end()

        #expect(exists(ignored))
        #expect(!exists(acted))
    }

    @Test func twoRecordersOnOneFolderNeverDeleteEachOthersAudio() throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let handsFree = AudioBackup(folder: dir, keep: { 0 })
        // A tiny cap, so its clean-up would delete anything else it counted.
        let pushToTalk = AudioBackup(folder: dir, keep: { 0 }, cap: 1_000)
        let listening = handsFree.begin()
        handsFree.append(sine())
        _ = handsFree.latest()
        // A quick Option tap while hands-free is recording, thrown away.
        let tap = pushToTalk.begin()
        pushToTalk.append(sine())
        pushToTalk.discard(tap)
        handsFree.append(sine())

        let url = try #require(handsFree.end(listening))
        #expect(exists(url))
        let samples = try #require(AudioBackup.samples(of: url))
        #expect(samples.count > 15_000)
        // An id that is no longer open touches nothing.
        handsFree.discard(listening)
        #expect(exists(url))
    }

    @Test func purgeDeletesEverything() throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let backup = AudioBackup(folder: dir, keep: { 3600 })
        let url = try #require(record(backup))
        backup.markFailed(url)
        backup.purge()
        #expect(!exists(url))
        #expect(backup.latest() == nil)
    }
}
