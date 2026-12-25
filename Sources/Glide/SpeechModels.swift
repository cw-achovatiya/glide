import FluidAudio
import Foundation
import os
@preconcurrency import WhisperKit

/// What turns speech into text, and text into speech. `apple` and `systemVoice` are built into macOS;
/// the others are downloaded in Settings > Voice.
enum SpeechModel: String, CaseIterable, Identifiable {
    case apple, whisperSmall, whisperTurbo, parakeet
    case systemVoice, kokoro

    var id: String { rawValue }
    var isVoice: Bool { self == .systemVoice || self == .kokoro }
    var builtIn: Bool { self == .apple || self == .systemVoice }
    static var listening: [SpeechModel] { allCases.filter { !$0.isVoice } }
    static var speaking: [SpeechModel] { allCases.filter(\.isVoice) }

    var name: String {
        switch self {
        case .apple: return "Built into macOS"
        case .whisperSmall: return "Whisper Small"
        case .whisperTurbo: return "Whisper Large Turbo"
        case .parakeet: return "Parakeet v3"
        case .systemVoice: return "Mac voice"
        case .kokoro: return "Kokoro"
        }
    }

    var summary: String {
        switch self {
        case .systemVoice: return "No download. Speaks the languages your Mac has voices for."
        case .kokoro: return "More natural, for English. Other languages use the Mac voice."
        case .apple: return "No download. Uses the language picked in Voice."
        case .whisperSmall: return "Accurate for English, less so for other languages such as Hindi. Quick."
        case .whisperTurbo:
            return mayBeSlow() ? "Most accurate, for many languages. May be slow on this Mac; Whisper Small is lighter."
                : "Most accurate, for many languages including Hindi. Slower than the others."
        case .parakeet: return "Fastest. English and other European languages only, so no Hindi."
        }
    }

    /// The large model on a Mac with 8 GB of memory or less.
    func mayBeSlow(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        self == .whisperTurbo && memory <= 8 << 30
    }

    var megabytes: Int? {
        switch self {
        case .apple, .systemVoice: return nil
        case .whisperSmall: return 480
        case .whisperTurbo: return 610
        case .parakeet: return 470
        case .kokoro: return 145
        }
    }
}

typealias Transcribe = @Sendable ([Float]) async throws -> String

/// Downloading and loading, per library. Everything for one model lives inside the folder it is given.
enum SpeechBackend {
    private static let parakeetFolder = "parakeet-v3"

    private static func whisperVariant(_ model: SpeechModel) -> String {
        model == .whisperSmall ? "openai_whisper-small" : "openai_whisper-large-v3-v20240930_626MB"
    }

    /// Where WhisperKit's downloader puts a variant inside its download base.
    private static func whisperFolder(_ model: SpeechModel, in base: URL) -> URL {
        base.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(whisperVariant(model))")
    }

    static func download(_ model: SpeechModel, into base: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        switch model {
        case .apple, .systemVoice:
            return
        case .kokoro:
            try await Speaker.download(into: base)
        case .parakeet:
            _ = try await AsrModels.download(to: base.appendingPathComponent(parakeetFolder), version: .v3) { progress($0.fractionCompleted) }
        case .whisperSmall, .whisperTurbo:
            _ = try await WhisperKit.download(variant: whisperVariant(model), downloadBase: base) { progress($0.fractionCompleted) }
        }
    }

    /// Loads a downloaded model. The first load on a Mac also compiles it for that Mac, which can take a minute,
    /// and fetches Whisper's small tokenizer file into the same folder.
    static func load(_ model: SpeechModel, from base: URL) async throws -> Transcribe {
        switch model {
        case .apple, .systemVoice, .kokoro:
            throw GlideError("\(model.name) is not a downloaded speech recogniser")
        case .parakeet:
            let models = try await AsrModels.load(from: base.appendingPathComponent(parakeetFolder), version: .v3)
            let manager = AsrManager()
            try await manager.loadModels(models)
            return { samples in
                // Read each time, so a word added in Settings counts from the next sentence.
                await manager.setCustomVocabulary(Prefs.wordList.map { CustomVocabularyTerm(text: $0) })
                var state = try TdtDecoderState()
                return try await manager.transcribe(samples, decoderState: &state).text
            }
        case .whisperSmall, .whisperTurbo:
            let kit = try await WhisperKit(WhisperKitConfig(
                downloadBase: base, modelFolder: whisperFolder(model, in: base).path,
                verbose: false, logLevel: .error, load: true, download: false))
            let box = Unchecked(kit)
            return { samples in
                // Always detect the language. Told the audio is English, Whisper translates Hindi,
                // and a translated command can mean something else entirely.
                var options = DecodingOptions(detectLanguage: true, skipSpecialTokens: true, withoutTimestamps: true)
                let words = Prefs.wordList
                if !words.isEmpty, let tokenizer = box.value.tokenizer {
                    options.promptTokens = tokenizer.encode(text: " " + words.joined(separator: ", "))
                }
                let text = try await box.value.transcribe(audioArray: samples, decodeOptions: options).map(\.text).joined(separator: " ")
                return SpeechAudio.repeatsPrompt(text, words: words) ? "" : text
            }
        }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func first() -> Bool {
        lock.withLock {
            defer { done = true }
            return !done
        }
    }
}

private final class Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// Which models are on this Mac, and the downloads in progress. Settings shows this; nothing else writes it.
@MainActor
final class SpeechModelStore: ObservableObject {
    enum State: Equatable {
        case notInstalled
        case downloading(Double)
        case preparing
        case installed
        case failed(String)
    }

    static let shared = SpeechModelStore()

    nonisolated static var defaultRoot: URL {
        if let override = ProcessInfo.processInfo.environment["GLIDE_MODELS_DIR"] { return URL(fileURLWithPath: override) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Glide/models")
    }

    @Published private(set) var states: [SpeechModel: State] = [:]
    @Published private(set) var selected: SpeechModel
    @Published private(set) var selectedVoice: SpeechModel

    typealias Downloader = @Sendable (SpeechModel, URL, @escaping @Sendable (Double) -> Void) async throws -> Void
    typealias Loader = @Sendable (SpeechModel, URL) async throws -> Transcribe

    let root: URL
    let service: SpeechService
    /// A download that sends nothing for this long is given up on.
    private let stallLimit: TimeInterval
    private let freeSpace: @Sendable (URL) -> Int64?
    private let download: Downloader
    private let defaults: UserDefaults
    private let log: (String) -> Void
    private var tasks: [SpeechModel: Task<Void, Never>] = [:]

    init(root: URL = SpeechModelStore.defaultRoot, defaults: UserDefaults = .standard, stallLimit: TimeInterval = 90,
         freeSpace: @escaping @Sendable (URL) -> Int64? = { SpeechModelStore.freeSpace(at: $0) },
         download: @escaping Downloader = { try await SpeechBackend.download($0, into: $1, progress: $2) },
         load: @escaping Loader = { try await SpeechBackend.load($0, from: $1) },
         log: @escaping @Sendable (String) -> Void = { VoiceLog.add($0) }) {
        self.root = root
        self.defaults = defaults
        self.log = log
        self.stallLimit = stallLimit
        self.freeSpace = freeSpace
        self.download = download
        service = SpeechService(root: root, log: log, load: load)
        selected = defaults.string(forKey: "speechModel").flatMap(SpeechModel.init) ?? .apple
        selectedVoice = defaults.string(forKey: "voiceModel").flatMap(SpeechModel.init) ?? .systemVoice
        for model in SpeechModel.allCases {
            states[model] = model.builtIn || FileManager.default.fileExists(atPath: marker(model).path) ? .installed : .notInstalled
        }
        // A model that is picked but no longer on disk must not leave voice without an engine.
        if states[selected] != .installed || selected.isVoice { selected = .apple }
        if states[selectedVoice] != .installed || !selectedVoice.isVoice { selectedVoice = .systemVoice }
    }

    func folder(_ model: SpeechModel) -> URL { root.appendingPathComponent(model.rawValue) }
    /// Written last, so a download that was cut short never looks installed.
    private func marker(_ model: SpeechModel) -> URL { folder(model).appendingPathComponent(".ready") }

    func state(_ model: SpeechModel) -> State { states[model] ?? .notInstalled }

    func install(_ model: SpeechModel) {
        guard !model.builtIn, tasks[model] == nil, state(model) != .installed else { return }
        states[model] = .downloading(0)
        let target = folder(model), marker = marker(model)
        let download = self.download, service = self.service, freeSpace = self.freeSpace, root = self.root
        // The Mac voice's download reports no progress, so silence says nothing about it.
        let limit = model.isVoice ? .infinity : stallLimit
        tasks[model] = Task { [weak self] in
            do {
                let free = await Task.detached { freeSpace(root) }.value
                if let shortage = Self.shortage(for: model, free: free) { throw shortage }
                // A finished download that would not load is damaged: nothing of it is reused.
                if FileManager.default.fileExists(atPath: marker.path) { try FileManager.default.removeItem(at: target) }
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let steps = ProgressSteps()
                let report: @Sendable (Double) -> Void = { [weak self] fraction in
                    guard steps.isWorthShowing(fraction) else { return }
                    Task { @MainActor in self?.progress(model, fraction) }
                }
                try await Self.unlessStalled(limit, steps) { try await download(model, target, report) }
                try Task.checkCancellation()
                self?.states[model] = .preparing
                // Loading once proves the files work, and gets the slow first compile over with now.
                // A voice proves itself by speaking once, as part of its download.
                if !model.isVoice { try await service.verify(model) }
                try Task.checkCancellation()
                guard let self else { return }
                try Data().write(to: marker)
                self.states[model] = .installed
                self.select(model)
            } catch {
                let cancelled = error is CancellationError || Task.isCancelled
                // A download that broke off is kept, so trying again goes on from there. Without the marker it
                // never counts as installed. A voice is also tried out while downloading, so there only a
                // network error is known not to mean damaged files.
                let preparing = self?.state(model) == .preparing
                let brokeOff = !preparing && (!model.isVoice || error is URLError || error is NoSpace)
                if cancelled || !brokeOff { try? FileManager.default.removeItem(at: target) }
                if !cancelled { self?.log("speech model \(model.rawValue) was not installed: \(VoiceLog.describe(error))") }
                self?.states[model] = cancelled ? .notInstalled : .failed(Self.explain(error, preparing: preparing))
                // Checking the new model may have replaced the one in use.
                if let self { self.use(self.selected) }
            }
            self?.tasks[model] = nil
        }
    }

    struct NoSpace: LocalizedError {
        let errorDescription: String?
    }

    /// Room for the download and for unpacking it. Nil when there is enough, or when it is not known.
    nonisolated static func shortage(for model: SpeechModel, free: Int64?) -> NoSpace? {
        guard let megabytes = model.megabytes, let free, free > 0 else { return nil }
        let needed = Int64(megabytes) * 2_000_000
        guard free < needed else { return nil }
        let size = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        return NoSpace(errorDescription: "Not enough disk space. \(model.name) needs about \(size(needed)), and \(size(free)) is free. Free some up, then try again.")
    }

    /// Can take a moment: macOS counts what it could clear. Never on the main thread.
    nonisolated static func freeSpace(at folder: URL) -> Int64? {
        // The folder is only made by the first download.
        var existing = folder
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" { existing.deleteLastPathComponent() }
        return try? existing.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    /// Ends `work` when `steps` has heard nothing from it for `limit` seconds.
    private nonisolated static func unlessStalled(_ limit: TimeInterval, _ steps: ProgressSteps,
                                                  _ work: @escaping @Sendable () async throws -> Void) async throws {
        guard limit.isFinite else { return try await work() }
        let job = Task { try await work() }
        let watch = Task {
            while steps.idle < limit { try await Task.sleep(nanoseconds: UInt64(min(5, limit / 4) * 1e9)) }
            job.cancel()
        }
        defer { watch.cancel() }
        do {
            try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
        } catch {
            guard steps.idle >= limit, !Task.isCancelled else { throw error }
            throw GlideError("The download stalled. Try again.")
        }
    }

    private func progress(_ model: SpeechModel, _ fraction: Double) {
        guard case .downloading(let old) = state(model), fraction > old else { return }
        states[model] = .downloading(min(fraction, 1))
    }

    func cancel(_ model: SpeechModel) {
        tasks[model]?.cancel()
    }

    func delete(_ model: SpeechModel) {
        guard !model.builtIn, tasks[model] == nil else { return }
        if selected == model { select(.apple) }
        if selectedVoice == model { select(.systemVoice) }
        if model == .kokoro { Speaker.shared.forget() }
        try? FileManager.default.removeItem(at: folder(model))
        states[model] = .notInstalled
    }

    func select(_ model: SpeechModel) {
        guard state(model) == .installed else { return }
        if model.isVoice {
            selectedVoice = model
            defaults.set(model.rawValue, forKey: "voiceModel")
            return
        }
        selected = model
        defaults.set(model.rawValue, forKey: "speechModel")
        use(model)
    }

    /// Loads the picked model in the background, so the first thing said after launch can already use it.
    func warm() { use(selected) }

    private func use(_ model: SpeechModel) {
        Task {
            guard let error = await service.use(model)?.value else { return }
            log("speech model \(model.rawValue) did not load: \(VoiceLog.describe(error))")
            if state(model) == .installed { states[model] = .failed("Could not load. Download it again.") }
        }
    }

    /// `preparing`: the download was complete, and the model was being tried out.
    nonisolated static func explain(_ error: Error, preparing: Bool = false) -> String {
        if (error as? URLError)?.code == .notConnectedToInternet { return "No internet connection." }
        let known = error as NSError
        if (known.domain == NSCocoaErrorDomain && known.code == NSFileWriteOutOfSpaceError)
            || (known.domain == NSPOSIXErrorDomain && known.code == Int(ENOSPC)) {
            return "Not enough disk space. Free some up, then try again."
        }
        // Glide's own sentences; anything else is written for programmers.
        if error is GlideError || error is NoSpace { return error.localizedDescription }
        return preparing ? "This model didn't work on this Mac. Try again, or use another one."
            : "The download didn't finish. Check your internet, then try again."
    }
}

/// Download callbacks arrive by the thousand. This lets through about a hundred, and knows when the last one came.
final class ProgressSteps: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (shown: 0.0, at: ProcessInfo.processInfo.systemUptime))

    func isWorthShowing(_ fraction: Double) -> Bool {
        state.withLock { state in
            state.at = ProcessInfo.processInfo.systemUptime
            guard fraction >= state.shown + 0.01 || (fraction >= 1 && state.shown < 1) else { return false }
            state.shown = fraction
            return true
        }
    }

    /// Seconds since the last callback, or since the start.
    var idle: TimeInterval { state.withLock { ProcessInfo.processInfo.systemUptime - $0.at } }
}

/// Produces the final text for something that was said. It can always fall back to what the built-in
/// recogniser heard, so a model that is loading, slow or broken never costs the user their words.
actor SpeechService {
    private let root: URL
    private let load: SpeechModelStore.Loader
    private let timeout: TimeInterval
    private var wanted = SpeechModel.apple
    private var loaded: (model: SpeechModel, run: Transcribe)?
    private var loading: Task<Error?, Never>?
    private let log: @Sendable (String) -> Void
    /// Passes in a row that ran out of time.
    private var slowInARow = 0
    private var notice: String?

    init(root: URL, timeout: TimeInterval = 8, log: @escaping @Sendable (String) -> Void = { _ in }, load: @escaping SpeechModelStore.Loader) {
        self.root = root
        self.timeout = timeout
        self.log = log
        self.load = load
    }

    func verify(_ model: SpeechModel) async throws {
        let run = try await load(model, root.appendingPathComponent(model.rawValue))
        _ = try await run([Float](repeating: 0, count: 16_000))
        loaded = (model, run)
    }

    /// Starts loading the model. The task, if one was needed, gives the reason it could not be loaded.
    @discardableResult
    func use(_ model: SpeechModel) -> Task<Error?, Never>? {
        if wanted != model {
            slowInARow = 0
            notice = nil
        }
        wanted = model
        if loaded?.model == model { return nil }
        loaded = nil
        loading?.cancel()
        guard model != .apple else { return nil }
        let load = self.load, folder = root.appendingPathComponent(model.rawValue)
        let task = Task<Error?, Never> {
            do {
                let run = try await load(model, folder)
                if !Task.isCancelled { self.finishLoading(model, run) }
                return nil
            } catch {
                if Task.isCancelled || error is CancellationError { return nil }
                if self.wanted == model { self.notice = "\(model.name) could not load, so Glide uses the speech built into macOS. Download it again in Settings > Voice" }
                return error
            }
        }
        loading = task
        return task
    }

    private func finishLoading(_ model: SpeechModel, _ run: @escaping Transcribe) {
        if wanted == model { loaded = (model, run) }
    }

    var isReady: Bool { loaded != nil && loaded?.model == wanted }

    /// Why the picked model's text is not used, for the user. Given out once.
    func takeNotice() -> String? {
        defer { notice = nil }
        return notice
    }

    private func tookTooLong(_ model: SpeechModel, _ limit: TimeInterval) {
        log("speech model \(model.rawValue) did not answer within \(Int(limit)) s, using what macOS heard")
        guard model == wanted else { return }
        slowInARow += 1
        guard slowInARow == 3 else { return }
        notice = "\(model.name) is too slow on this Mac, so Glide uses the speech built into macOS. Pick another in Settings > Voice"
    }

    /// `builtIn` is what macOS heard, or nil when its recogniser did not run, so its silence proves nothing.
    func text(for samples: [Float], builtIn: String?) async -> String {
        let fallback = builtIn ?? ""
        guard let loaded, loaded.model == wanted, SpeechAudio.worthTranscribing(samples) else { return fallback }
        // A long dictation takes longer to transcribe than a short command.
        let run = loaded.run, limit = timeout + Double(samples.count) / SpeechAudio.rate * 0.6
        // Whisper never decodes the last second of a clip, which can be all of a short "yes".
        let whisper = loaded.model == .whisperSmall || loaded.model == .whisperTurbo
        let clip = whisper ? samples + [Float](repeating: 0, count: Int(SpeechAudio.rate)) : samples
        // Not a task group: that waits for every child, and a stuck model doesn't answer to cancellation.
        let once = Once()
        let log = self.log
        let work = Task { () -> String? in
            do { return try await run(clip) } catch {
                if !Task.isCancelled { log("speech model \(loaded.model.rawValue) failed: \(VoiceLog.describe(error))") }
                return nil
            }
        }
        let (heard, late): (String?, Bool) = await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                Task {
                    let text = await work.value
                    if once.first() { c.resume(returning: (text, false)) }
                }
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(limit * 1e9))
                    guard once.first() else { return }
                    work.cancel()
                    c.resume(returning: (nil, true))
                }
            }
        } onCancel: {
            work.cancel()
        }
        if late { tookTooLong(loaded.model, limit) } else if heard != nil { slowInARow = 0 }
        guard let clean = heard.map(SpeechAudio.clean), !clean.isEmpty, !SpeechAudio.isInvented(clean) else { return fallback }
        // macOS listened and heard nothing, so "Thank you." is the model's idea of a noise.
        if builtIn?.isEmpty == true, SpeechAudio.isNoiseHallucination(clean) { return "" }
        return clean
    }
}
