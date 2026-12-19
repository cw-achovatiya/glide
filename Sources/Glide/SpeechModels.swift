import FluidAudio
import Foundation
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
        case .systemVoice: return "No download. Speaks English and Hindi."
        case .kokoro: return "More natural, for English. Hindi still uses the Mac voice."
        case .apple: return "No download. Uses the language picked in Voice."
        case .whisperSmall: return "Accurate English, rough Hindi. About a second per sentence."
        case .whisperTurbo: return "Most accurate, including Hindi. About two seconds per sentence."
        case .parakeet: return "Fastest. English and European languages, no Hindi."
        }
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
    private let download: Downloader
    private let defaults: UserDefaults
    private var tasks: [SpeechModel: Task<Void, Never>] = [:]

    init(root: URL = SpeechModelStore.defaultRoot, defaults: UserDefaults = .standard,
         download: @escaping Downloader = { try await SpeechBackend.download($0, into: $1, progress: $2) },
         load: @escaping Loader = { try await SpeechBackend.load($0, from: $1) }) {
        self.root = root
        self.defaults = defaults
        self.download = download
        service = SpeechService(root: root, load: load)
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
        let target = folder(model)
        let download = self.download, service = self.service
        tasks[model] = Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try await download(model, target) { fraction in
                    Task { @MainActor [weak self] in self?.progress(model, fraction) }
                }
                try Task.checkCancellation()
                self?.states[model] = .preparing
                // Loading once proves the files work, and gets the slow first compile over with now.
                // A voice proves itself by speaking once, as part of its download.
                if !model.isVoice { try await service.verify(model) }
                try Task.checkCancellation()
                guard let self else { return }
                try Data().write(to: self.marker(model))
                self.states[model] = .installed
                self.select(model)
            } catch {
                try? FileManager.default.removeItem(at: target)
                let cancelled = error is CancellationError || Task.isCancelled
                self?.states[model] = cancelled ? .notInstalled : .failed(Self.explain(error))
                // Checking the new model may have replaced the one in use.
                if let selected = self?.selected { await service.use(selected) }
            }
            self?.tasks[model] = nil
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
        let service = self.service
        Task { await service.use(model) }
    }

    /// Loads the picked model in the background, so the first thing said after launch can already use it.
    func warm() {
        let service = self.service, model = selected
        Task { await service.use(model) }
    }

    nonisolated static func explain(_ error: Error) -> String {
        if let url = error as? URLError {
            return url.code == .notConnectedToInternet ? "No internet connection." : "The download didn't finish (\(url.localizedDescription))"
        }
        return error.localizedDescription
    }
}

/// Produces the final text for something that was said. It can always fall back to what the built-in
/// recogniser heard, so a model that is loading, slow or broken never costs the user their words.
actor SpeechService {
    private let root: URL
    private let load: SpeechModelStore.Loader
    private let timeout: TimeInterval
    private var wanted = SpeechModel.apple
    private var loaded: (model: SpeechModel, run: Transcribe)?
    private var loading: Task<Void, Never>?

    init(root: URL, timeout: TimeInterval = 8, load: @escaping SpeechModelStore.Loader) {
        self.root = root
        self.timeout = timeout
        self.load = load
    }

    func verify(_ model: SpeechModel) async throws {
        let run = try await load(model, root.appendingPathComponent(model.rawValue))
        _ = try await run([Float](repeating: 0, count: 16_000))
        loaded = (model, run)
    }

    func use(_ model: SpeechModel) {
        wanted = model
        if loaded?.model == model { return }
        loaded = nil
        loading?.cancel()
        guard model != .apple else { return }
        let load = self.load, folder = root.appendingPathComponent(model.rawValue)
        loading = Task {
            guard let run = try? await load(model, folder), !Task.isCancelled else { return }
            self.finishLoading(model, run)
        }
    }

    private func finishLoading(_ model: SpeechModel, _ run: @escaping Transcribe) {
        if wanted == model { loaded = (model, run) }
    }

    var isReady: Bool { loaded != nil && loaded?.model == wanted }

    func text(for samples: [Float], builtIn: String) async -> String {
        guard let loaded, loaded.model == wanted, SpeechAudio.worthTranscribing(samples) else { return builtIn }
        // A long dictation takes longer to transcribe than a short command.
        let run = loaded.run, limit = timeout + Double(samples.count) / SpeechAudio.rate * 0.6
        // Not a task group: that waits for every child, and a stuck model doesn't answer to cancellation.
        let once = Once()
        let heard: String? = await withCheckedContinuation { c in
            let work = Task {
                let text = try? await run(samples)
                if once.first() { c.resume(returning: text) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(limit * 1e9))
                guard once.first() else { return }
                work.cancel()
                c.resume(returning: nil)
            }
        }
        guard let clean = heard.map(SpeechAudio.clean), !clean.isEmpty else { return builtIn }
        return clean
    }
}
