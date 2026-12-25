import AppKit

/// How Glide reaches an AI. The first four run the claude command and differ in the account they give it.
enum Connection: String, CaseIterable, Codable, Identifiable, Sendable {
    case claudeCode
    /// The key or cloud account set up in the user's shell or in Claude Code's own settings file, as before Glide had choices.
    case terminalSetup
    case apiKey, bedrock, custom, codex, antigravity

    var id: String { rawValue }

    var provider: Provider {
        switch self {
        case .claudeCode, .terminalSetup, .apiKey, .bedrock: return .claude
        case .custom: return .custom
        case .codex: return .codex
        case .antigravity: return .antigravity
        }
    }

    var name: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .terminalSetup: return "From your Terminal setup"
        case .apiKey: return "Anthropic API key"
        case .bedrock: return "Amazon Bedrock"
        case .custom: return "OpenRouter or custom server"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    var detail: String {
        switch self {
        case .claudeCode: return "Your Claude sign-in"
        case .terminalSetup: return "The key or cloud account you set up in Terminal"
        case .apiKey: return "Pay per use"
        case .bedrock: return "Your AWS account"
        case .custom: return "Any server that works like Claude's"
        case .codex: return "Your ChatGPT plan (beta)"
        case .antigravity: return "Your Google account (Gemini)"
        }
    }

    /// Where Glide keeps this connection's key. Nil when it has none of its own.
    var keychainService: String? {
        switch self {
        case .apiKey: return "Glide Anthropic API key"
        case .bedrock: return "Glide Bedrock API key"
        case .custom: return "Glide custom endpoint"
        default: return nil
        }
    }

    /// The page that gives out the key.
    var keyPage: URL? {
        switch self {
        case .apiKey: return URL(string: "https://platform.claude.com/settings/keys")
        case .bedrock: return URL(string: "https://console.aws.amazon.com/bedrock/home#/api-keys")
        default: return nil
        }
    }

    /// Claude's own web search is not offered on Bedrock.
    var hasWebSearch: Bool { self != .bedrock }
}

/// The badge of a connection.
enum ConnectionState: Equatable, Sendable {
    case notSetUp, notChecked, checking, connected, signInNeeded, notInstalled, updateNeeded, keyRejected, cantReach, limitReached, noAnswer

    var label: String {
        switch self {
        case .notSetUp: return "Not set up"
        case .notChecked: return "Not checked"
        case .checking: return "Checking…"
        case .connected: return "Connected"
        case .signInNeeded: return "Not signed in"
        case .notInstalled: return "Not installed"
        case .updateNeeded: return "Outdated"
        case .keyRejected: return "Key rejected"
        case .cantReach: return "Can't reach"
        case .limitReached: return "Limit reached"
        case .noAnswer: return "Couldn't check"
        }
    }

    init(_ found: Detection) {
        switch found.problem {
        case nil: self = .connected
        case .missing: self = .notInstalled
        case .outdated: self = .updateNeeded
        case .signedOut, .paidKey: self = .signInNeeded
        case .noQuota: self = .limitReached
        case .noAnswer: self = .noAnswer
        case .notSetUp where found.trouble == .keyRejected: self = .keyRejected
        case .notSetUp where found.trouble == .awsSignedOut: self = .signInNeeded
        case .notSetUp: self = .notSetUp
        case .noServer: self = .cantReach
        case .stopped: self = .notChecked
        }
    }
}

/// Everything about the Bedrock connection except its key.
struct BedrockSetup: Codable, Equatable, Sendable {
    enum SignIn: String, Codable, Sendable { case apiKey, profile }

    var signIn = SignIn.apiKey
    var profile = ""
    /// Empty on a profile uses the profile's own region.
    var region = "us-east-1"
    /// Used for every Claude model name; empty leaves the choice to Claude Code.
    var model = ""
    /// For simple requests and tidying dictation; empty uses `model`.
    var fastModel = ""

    var trimmed: BedrockSetup {
        func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return BedrockSetup(signIn: signIn, profile: trim(profile), region: trim(region), model: trim(model), fastModel: trim(fastModel))
    }
}

enum ServerPreset: String, CaseIterable, Identifiable, Sendable {
    case openRouter, ollama, lmStudio, other

    var id: String { rawValue }

    var name: String {
        switch self {
        case .openRouter: return "OpenRouter"
        case .ollama: return "Ollama"
        case .lmStudio: return "LM Studio"
        case .other: return "Other"
        }
    }

    var address: String {
        switch self {
        case .openRouter: return "https://openrouter.ai/api"
        case .ollama: return "http://localhost:11434"
        case .lmStudio: return "http://localhost:1234"
        case .other: return ""
        }
    }

    var needsKey: Bool { self == .openRouter }
    var keyPage: URL? { self == .openRouter ? URL(string: "https://openrouter.ai/settings/keys") : nil }

    /// The preset a saved address belongs to.
    static func of(_ address: String) -> ServerPreset {
        allCases.first { $0 != .other && $0.address == KeyCheck.address(address) } ?? .other
    }
}

/// What Glide remembers about its connections between launches. Never a key: those are only in the Keychain.
final class ConnectionMemory: @unchecked Sendable {
    static let shared = ConnectionMemory()
    /// Posted on any thread after something here changed.
    static let changed = Notification.Name("glide.connectionChanged")

    let defaults: UserDefaults
    /// Never held while preferences are written: that tells observers, and one of them could wait for this lock.
    private let lock = NSLock()
    private var checks: [String: Detection]
    private var account: Connection?

    init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
        checks = Self.decode(defaults, "connectionChecks") ?? [:]
        account = (defaults.object(forKey: "claudeConnection") as? String).flatMap(Connection.init)
    }

    /// Writes what `value` is now, and again if another thread changed it meanwhile, so the last change wins.
    private func write<T: Equatable>(_ value: () -> T, _ save: (T) -> Void) {
        var written = lock.withLock(value)
        save(written)
        while case let latest = lock.withLock(value), latest != written {
            written = latest
            save(written)
        }
    }

    private static func decode<T: Decodable>(_ defaults: UserDefaults, _ key: String) -> T? {
        (defaults.object(forKey: key) as? Data).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func encode<T: Encodable>(_ value: T, _ key: String) { defaults.set(try? JSONEncoder().encode(value), forKey: key) }

    private func announce() { NotificationCenter.default.post(name: Self.changed, object: self) }

    // MARK: Results

    /// The last check, or nil when there was none.
    subscript(_ connection: Connection) -> Detection? { lock.withLock { checks[connection.rawValue] } }

    /// Nil forgets it.
    func save(_ found: Detection?, for connection: Connection) {
        lock.withLock { checks[connection.rawValue] = found }
        write({ checks }, { encode($0, "connectionChecks") })
        announce()
    }

    // MARK: The choice

    /// "auto", or a `Provider` raw value: the same setting as `Prefs.provider`.
    var provider: String { defaults.object(forKey: "provider") as? String ?? "auto" }

    /// The account the claude command uses. Nil until it is chosen or worked out.
    var claude: Connection? { lock.withLock { account } }

    /// `claude`, or the best guess before it is worked out: the account that was checked for someone's shell setup.
    var claudeNow: Connection { claude ?? (self[.terminalSetup] == nil ? .claudeCode : .terminalSetup) }

    /// The connection a provider runs on now, without working anything out.
    func connection(_ provider: Provider) -> Connection {
        switch provider {
        case .claude: return claudeNow
        case .custom: return .custom
        case .codex: return .codex
        case .antigravity: return .antigravity
        }
    }

    /// Someone who used Glide before it had connections, whose shell setup may be what makes it work.
    var isExistingUser: Bool {
        guard defaults.object(forKey: "startedWithConnections") as? Bool != true else { return false }
        return defaults.object(forKey: "guideDone") as? Bool == true || defaults.object(forKey: "tasksFinished") as? Int ?? 0 > 0
            || defaults.object(forKey: "provider") != nil
    }

    /// Whether to list `terminalSetup`: only for people who had such a setup, or have one on this Mac.
    var hasTerminalSetup: Bool { defaults.object(forKey: "hasTerminalSetup") as? Bool == true }

    func offerTerminalSetup() {
        defaults.set(true, forKey: "hasTerminalSetup")
        announce()
    }

    func use(_ connection: Connection) {
        if connection.provider == .claude {
            lock.withLock { account = connection }
            write({ account }, { defaults.set($0?.rawValue, forKey: "claudeConnection") })
        } else if !isExistingUser {
            // Before `provider` is written, which would make a new user look like one from before.
            _ = settle(.claudeCode)
        }
        defaults.set(connection.provider.rawValue, forKey: "provider")
        announce()
    }

    /// Glide picks again. The Claude account chosen before stays the one its command uses.
    func useAutomatic() {
        // Nothing saved already means Automatic, and writing it would make a new user look like one from before.
        guard provider != "auto" else { return }
        defaults.set("auto", forKey: "provider")
        announce()
    }

    /// The account worked out for someone who has not chosen one. A choice made meanwhile stays.
    func settle(_ connection: Connection) -> Connection {
        let (kept, isNew) = lock.withLock { () -> (Connection, Bool) in
            if let account { return (account, false) }
            account = connection
            return (connection, true)
        }
        guard isNew else { return kept }
        if connection == .terminalSetup { defaults.set(true, forKey: "hasTerminalSetup") }
        write({ account }, { defaults.set($0?.rawValue, forKey: "claudeConnection") })
        announce()
        return kept
    }

    // MARK: What was typed

    var bedrock: BedrockSetup {
        get { Self.decode(defaults, "bedrock") ?? BedrockSetup() }
        set { encode(newValue, "bedrock") }
    }

    func models(_ connection: Connection) -> [KeyCheck.Model] { Self.decode(defaults, "models.\(connection.rawValue)") ?? [] }
    func save(models: [KeyCheck.Model], for connection: Connection) { encode(models, "models.\(connection.rawValue)") }

    /// Changes whenever a session started before would be on another account, key or model. Holds no key.
    var stamp: String {
        let bedrock = bedrock
        return [claude?.rawValue ?? "", "\(defaults.object(forKey: "keyVersion") as? Int ?? 0)", bedrock.signIn.rawValue, bedrock.profile,
                bedrock.region, bedrock.model, bedrock.fastModel].joined(separator: "|")
    }

    func keyChanged() { defaults.set((defaults.object(forKey: "keyVersion") as? Int ?? 0) + 1, forKey: "keyVersion") }
}

/// The connections as the screens see them. Nothing is looked for or tested until `check`, a `save` or `fix` is called;
/// until then `state` comes from what the last check found, also after a restart.
@MainActor
final class Connections: ObservableObject {
    static let shared = Connections()

    /// A saved key, without the key.
    struct SavedKey: Equatable, Sendable {
        /// Its last four characters, when known.
        let ending: String?
    }

    /// The parts that leave the app, replaced in tests.
    struct Outside {
        var check: (_ connection: Connection, _ tested: KeyCheck.Outcome?, _ cancel: Codex.Cancel) -> Detection
        var test: (KeyCheck.Target, Codex.Cancel) -> KeyCheck.Outcome
        var testProfile: (BedrockSetup, Codex.Cancel) -> KeyCheck.Outcome
        var readKey: (_ service: String) -> String
        var writeKey: (_ key: String, _ service: String) -> Bool
        var savedKey: (_ service: String) -> SavedKey?

        static let real = Outside(
            check: { Providers.check($0.provider, as: $0, tested: $1, paid: true, cancel: $2) },
            test: { KeyCheck.run($0, cancel: $1) },
            testProfile: { Providers.testProfile($0, cancel: $1) },
            readKey: { Keychain.read(service: $0) },
            writeKey: { Keychain.write($0, service: $1) },
            savedKey: { Keychain.saved(service: $0) })
    }

    /// The connection in use. Nil on Automatic before anything was found.
    @Published private(set) var chosen: Connection?
    /// The user leaves the choice to Glide.
    @Published private(set) var isAutomatic = true
    /// The last check of each connection, with its path, version, reason (`message`) and time (`checkedAt`).
    @Published private(set) var results: [Connection: Detection] = [:]
    /// The connections being checked or tested now.
    @Published private(set) var busy: Set<Connection> = []
    /// What the last `save` found, for the line under its fields. Cleared when the next one starts.
    @Published private(set) var outcomes: [Connection: KeyCheck.Outcome] = [:]
    /// The connections with a key in the Keychain.
    @Published private(set) var savedKeys: [Connection: SavedKey] = [:]
    @Published private(set) var bedrock: BedrockSetup

    private let memory: ConnectionMemory
    private let outside: Outside
    private var running: [Connection: Codex.Cancel] = [:]
    /// Sent to Terminal or a download page by `fix`: checked once each time the user comes back, until it is ready.
    private var awaited: Set<Connection> = []
    private var awaitedSince = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    init(memory: ConnectionMemory = .shared, outside: Outside = .real) {
        self.memory = memory
        self.outside = outside
        bedrock = memory.bedrock
        reload()
        let center = NotificationCenter.default
        // Chat's model menu writes the choice straight to the preferences.
        for (name, object) in [(ConnectionMemory.changed, memory as AnyObject), (UserDefaults.didChangeNotification, memory.defaults)] {
            // Not `queue: .main`: the thread that posts would wait for the main thread.
            observers.append(center.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.reload() }
            })
        }
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cameBack() }
        })
        Task { await loadKeys() }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// The rows to show. "From your Terminal setup" is only for people who had one, or have one on this Mac.
    var shown: [Connection] { Connection.allCases.filter { $0 != .terminalSetup || chosen == $0 || memory.hasTerminalSetup } }

    func state(_ connection: Connection) -> ConnectionState {
        busy.contains(connection) ? .checking : settled(connection)
    }

    private func settled(_ connection: Connection) -> ConnectionState {
        if let found = results[connection] { return ConnectionState(found) }
        return isSetUp(connection) ? .notChecked : .notSetUp
    }

    /// Whether everything it needs has been filled in. A connection without fields always is.
    func isSetUp(_ connection: Connection) -> Bool {
        switch connection {
        case .apiKey: return savedKeys[.apiKey] != nil
        case .bedrock: return bedrock.signIn == .profile ? !bedrock.profile.isEmpty : savedKeys[.bedrock] != nil
        case .custom: return !customAddress.isEmpty && !customModel.isEmpty
        default: return true
        }
    }

    var customAddress: String { memory.defaults.object(forKey: "customURL") as? String ?? "" }
    var customModel: String { memory.defaults.object(forKey: "customModel") as? String ?? "" }

    /// The models found by the last test, kept between launches.
    func models(_ connection: Connection) -> [KeyCheck.Model] { memory.models(connection) }

    // MARK: Checking

    /// "Check this Mac": looks for the three programs. Nothing is sent to an AI.
    func checkThisMac() async {
        await check([.claudeCode, .codex, .antigravity])
        // Only now is it known whether claude runs on the user's own shell setup, or could.
        if chosen == .terminalSetup || memory.claudeNow == .terminalSetup || memory.hasTerminalSetup { await checkOne(.terminalSetup) }
    }

    /// "Check again". On Bedrock with an AWS profile this sends a short message, which may cost a little.
    func check(_ connection: Connection) async { await check([connection]) }

    func check(_ connections: [Connection]) async {
        // Read again, for a program installed or a profile changed since.
        Providers.loginShell.expire()
        await withTaskGroup(of: Void.self) { group in
            for connection in connections { group.addTask { await self.checkOne(connection) } }
        }
    }

    private func checkOne(_ connection: Connection) async {
        let outside = outside
        guard let found = await run(connection, { outside.check(connection, nil, $0) }) else { return }
        if found.ready { awaited.remove(connection) }
        reload()
    }

    /// "Copy details": what the last check did and where it looked. False when there was no check.
    @discardableResult
    func copyDetails(_ connection: Connection) -> Bool {
        guard let found = results[connection] else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString("\(connection.name)\n\(found.details)", forType: .string)
    }

    /// Ends a check or a test. What was known before stays.
    func cancel(_ connection: Connection) { running[connection]?.cancel() }
    func cancelAll() { running.values.forEach { $0.cancel() } }

    /// One thing at a time for each connection: nil when it is already busy.
    private func run<T>(_ connection: Connection, _ work: @escaping (Codex.Cancel) -> T) async -> T? {
        guard running[connection] == nil else { return nil }
        let cancel = Codex.Cancel()
        running[connection] = cancel
        busy.insert(connection)
        defer {
            running[connection] = nil
            busy.remove(connection)
        }
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: work(cancel)) }
        }
    }

    // MARK: Choosing

    /// "Use this". The next request runs on it.
    func use(_ connection: Connection) {
        memory.use(connection)
        reload()
    }

    /// Leaves the choice to Glide.
    func useAutomatic() {
        memory.useAutomatic()
        reload()
    }

    // MARK: Test and save

    /// Tests the key, and only when it works keeps it and switches to it. Nil when a check is still running.
    /// `anyway` is for "Save anyway": it also keeps what ended with an outcome that `canSaveAnyway`.
    @discardableResult
    func save(apiKey typed: String, anyway: Bool = false) async -> KeyCheck.Outcome? {
        let key = Self.trim(typed), outside = outside
        return await save(.apiKey, key: key, anyway: anyway, test: { outside.test(.anthropic(key: key), $0) }, keep: { _ in })
    }

    /// A nil `key` keeps the saved one. An AWS profile is tested with a short message, which may cost a little.
    @discardableResult
    func save(bedrock typed: BedrockSetup, key: String?, anyway: Bool = false) async -> KeyCheck.Outcome? {
        let setup = typed.trimmed, key = setup.signIn == .apiKey ? key.map(Self.trim) : nil, outside = outside
        return await save(.bedrock, key: key, anyway: anyway, test: { cancel in
            guard setup.signIn == .apiKey else { return outside.testProfile(setup, cancel) }
            guard let key = key ?? Self.saved(.bedrock, outside) else { return .keychainRefused }
            return outside.test(.bedrock(key: key, region: setup.region, model: setup.model, fastModel: setup.fastModel), cancel)
        }, keep: { $0.bedrock = setup })
    }

    /// A nil `key` keeps the saved one, but only for the address it was saved for. Without a model the outcome is
    /// `needsModel` with the list to pick from, and nothing is saved.
    @discardableResult
    func save(server typed: String, model: String, key: String?, anyway: Bool = false) async -> KeyCheck.Outcome? {
        let address = KeyCheck.address(typed) ?? "", model = Self.trim(model), outside = outside
        // The saved key belongs to the old server and must not be sent to another one.
        let key = key.map(Self.trim) ?? (address == KeyCheck.address(customAddress) ? nil : "")
        return await save(.custom, key: key, anyway: anyway, test: { cancel in
            guard let key = key ?? Self.saved(.custom, outside) else { return .keychainRefused }
            return outside.test(.server(address: address, key: key, model: model), cancel)
        }, keep: {
            $0.defaults.set(address, forKey: "customURL")
            $0.defaults.set(model, forKey: "customModel")
        })
    }

    private func save(_ connection: Connection, key: String?, anyway: Bool, test: @escaping (Codex.Cancel) -> KeyCheck.Outcome,
                      keep: @escaping (ConnectionMemory) -> Void) async -> KeyCheck.Outcome? {
        guard running[connection] == nil else { return nil }
        outcomes[connection] = nil
        let memory = memory, outside = outside
        let result = await run(connection) { cancel -> (outcome: KeyCheck.Outcome, found: Detection?) in
            let outcome = test(cancel)
            guard !cancel.isCancelled else { return (.stopped, nil) }
            if !outcome.models.isEmpty { memory.save(models: outcome.models, for: connection) }
            let forced = anyway && outcome.canSaveAnyway
            guard outcome.works || forced else { return (outcome, nil) }
            if let key, let service = connection.keychainService, !outside.writeKey(key, service) { return (.notSaved, nil) }
            memory.keyChanged()
            keep(memory)
            // The user vouches for a name the server does not list.
            if forced, case .noModel = outcome { return (outcome, outside.check(connection, .works([]), cancel)) }
            return (outcome, outside.check(connection, outcome, cancel))
        }
        guard let result else { return nil }
        outcomes[connection] = result.outcome
        await loadKeys()
        // Works, but Claude Code itself may still have to be installed or updated: the badge says so, and `fix` does it.
        if result.found?.ready == true || (result.found?.problem == .noServer && result.outcome == .offline) { use(connection) } else { reload() }
        return result.outcome
    }

    /// "Remove". The connection stays chosen, and requests say that the key is missing.
    func removeKey(_ connection: Connection) async {
        guard let service = connection.keychainService else { return }
        let outside = outside, memory = memory
        // A check that started while the question was open would keep the key in use.
        for _ in 0..<100 where running[connection] != nil {
            cancel(connection)
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let removed = await run(connection) { _ in
            guard outside.writeKey("", service) else { return false }
            memory.keyChanged()
            memory.save(nil, for: connection)
            return true
        }
        outcomes[connection] = removed == true ? nil : .notRemoved
        await loadKeys()
        reload()
    }

    /// The AWS profiles on this Mac, for a menu.
    func awsProfiles() async -> [String] {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: Providers.awsProfiles()) }
        }
    }

    // MARK: Fixing

    /// The button that gets a connection past its problem, or nil. Stays the same during a check, so nothing moves.
    func fixTitle(_ connection: Connection) -> String? {
        switch settled(connection) {
        case .notInstalled: return "Install"
        case .updateNeeded: return "Update"
        case .signInNeeded: return "Sign in"
        default: return nil
        }
    }

    /// Opens the download page, or Terminal with the real command. The connection is checked when the user comes back.
    func fix(_ connection: Connection) {
        switch (settled(connection), connection) {
        case (.notInstalled, .codex): CodexTerminal.openInstallPage()
        case (.notInstalled, .antigravity): ClaudeTerminal.openAntigravityPage()
        case (.notInstalled, _): ClaudeTerminal.openDownloadPage()
        case (.updateNeeded, _): ClaudeTerminal.run(["update"])
        case (.signInNeeded, .codex): CodexTerminal.signIn()
        case (.signInNeeded, .antigravity): ClaudeTerminal.open("agy", ["login"], file: "sign-in-antigravity.command")
        case (.signInNeeded, .bedrock):
            ClaudeTerminal.open("aws", ["sso", "login", "--profile", bedrock.profile.isEmpty ? "default" : bedrock.profile], file: "sign-in-aws.command")
        case (.signInNeeded, _): ClaudeTerminal.run([])
        default: return
        }
        awaitedSince = Date()
        awaited.insert(connection)
    }

    /// For the button under a failure in Chat, which can be newer than the last check: when that check found something
    /// else, the button's own command runs. The connection is checked when the user comes back either way.
    func fix(_ connection: Connection, _ title: String, otherwise usual: () -> Void) {
        if fixTitle(connection) == title { return fix(connection) }
        usual()
        awaitedSince = Date()
        awaited.insert(connection)
    }

    // A profile check costs a little, so it waits for the button.
    private var due: [Connection] { awaited.filter { !($0 == .bedrock && bedrock.signIn == .profile) } }

    private func cameBack() {
        guard !due.isEmpty else { return }
        Task { [due] in await check(due) }
    }

    /// For the guide, which waits behind the window `fix` opened. Does not read the login shell again, and gives up after
    /// ten minutes; coming back to Glide still checks.
    func checkAwaited(now: Date = Date()) {
        guard now.timeIntervalSince(awaitedSince) < 600 else { return }
        for connection in due where running[connection] == nil { Task { await checkOne(connection) } }
    }

    // MARK: Reading

    /// Only publishes what changed: preferences change often, for reasons that have nothing to do with this.
    private func reload() {
        var found: [Connection: Detection] = [:]
        for connection in Connection.allCases { found[connection] = memory[connection] }
        if found != results { results = found }
        let current = Self.chosen(in: memory)
        if current != chosen { chosen = current }
        let automatic = memory.provider == "auto"
        if automatic != isAutomatic { isAutomatic = automatic }
        if memory.bedrock != bedrock { bedrock = memory.bedrock }
    }

    nonisolated static func chosen(in memory: ConnectionMemory) -> Connection? {
        (Provider(rawValue: memory.provider) ?? Providers.remembered(memory)).map(memory.connection)
    }

    private func loadKeys() async {
        let outside = outside
        let found: [Connection: SavedKey] = await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                var found: [Connection: SavedKey] = [:]
                for connection in Connection.allCases {
                    if let service = connection.keychainService { found[connection] = outside.savedKey(service) }
                }
                done.resume(returning: found)
            }
        }
        if found != savedKeys { savedKeys = found }
    }

    private nonisolated static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Empty when no key is saved, nil when there is one that macOS did not let Glide read.
    private nonisolated static func saved(_ connection: Connection, _ outside: Outside) -> String? {
        guard let service = connection.keychainService else { return "" }
        let key = outside.readKey(service)
        return key.isEmpty && outside.savedKey(service) != nil ? nil : key
    }
}
