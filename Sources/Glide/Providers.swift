import Foundation
import Security

/// Which agent CLI does the work. Custom is the claude CLI pointed at another Anthropic-compatible server.
enum Provider: String, Codable {
    case claude, antigravity, custom, codex

    var name: String {
        switch self {
        case .claude: return "Claude"
        case .antigravity: return "Antigravity"
        case .custom: return "The custom model"
        case .codex: return Codex.name
        }
    }

    var command: String {
        switch self {
        case .antigravity: return "agy"
        case .codex: return "codex"
        default: return "claude"
        }
    }

    /// The program to install, as its maker calls it.
    var program: String {
        switch self {
        case .claude, .custom: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .codex: return "Codex"
        }
    }

    /// Answers one prompt per turn over JSON-RPC, with no Claude tools of its own, instead of claude's stream-json.
    var usesTurns: Bool { self == .antigravity || self == .codex }
}

/// What a check of one AI found.
struct Detection: Codable, Equatable, Sendable {
    enum Problem: String, Codable, Sendable {
        case missing, outdated, signedOut, noQuota, noAnswer
        /// Codex signed in with an API key, which is charged per use.
        case paidKey
        /// Something has to be filled in or corrected in Settings, or nothing answers at the address.
        case notSetUp, noServer
        /// The check was cancelled.
        case stopped
    }

    /// Why a connection with its own key or account is `notSetUp`, where that has a fix of its own.
    enum Trouble: String, Codable, Sendable { case keyRejected, awsSignedOut }

    let provider: Provider
    var path: String?
    var version: String?
    /// Who pays, such as "your Claude plan", when the command says.
    var account: String?
    /// The variable Claude's API key came from.
    var keySource: String?
    var problem: Problem?
    /// The login shell could not be read, so a command only on its PATH, or a key set there, may have been missed.
    var shellFailed = false
    var trouble: Trouble?
    /// Said instead of the standard sentence for `problem`.
    var reason: String?
    var checkedAt: Date?
    /// Where the check looked and what each command did, one line each. Never what a command said about the account.
    var trace: [String]?

    mutating func add(_ line: String) { trace = (trace ?? []) + [line] }

    /// Everything the check did, for "Copy details". Without keys and the user's name.
    var details: String {
        let about = ["\(provider.name): \(message)", checkedAt.map { "Checked \($0.formatted(.iso8601))" } ?? "Not checked",
                     "\(glideVersion), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)", "Program: \(path ?? "none"), version \(version ?? "unknown")"]
        return Redact.clean((about + (trace ?? [])).joined(separator: "\n")).replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    var ready: Bool { problem == nil }
    /// Nil when the check did not get that far.
    var signedIn: Bool? { problem == nil ? true : problem == .signedOut ? false : nil }

    /// One or two plain sentences for the status row and the health check.
    var message: String {
        if let reason { return reason }
        let tool = provider.program
        let shown = version.map { "version \($0)" } ?? "unknown version"
        switch problem {
        case nil where provider == .custom: return "Your custom server answers. Claude Code is \(shown)."
        case nil: return "\(tool) is signed in\(account.map { " with \($0)" } ?? ""), \(shown)."
        case .missing: return "\(tool) is not installed.\(shellFailed ? " Your Terminal settings took too long to read, so Glide may have missed it." : "")"
        case .outdated: return "\(tool) is too old for Glide (\(shown)). Glide needs \(HealthCheck.minimumClaude) or newer."
        case .signedOut: return "\(tool) is not signed in."
        case .noQuota: return "\(tool) has reached its limit for now. It works again when the limit resets."
        case .noAnswer: return "\(tool) is on this Mac but did not answer, so Glide could not check it."
        case .paidKey: return "\(tool) is signed in with an API key, which is charged per use."
        case .notSetUp: return "The custom server needs an address and a model name."
        case .noServer: return "Your custom server did not answer."
        case .stopped: return "The check was stopped."
        }
    }
}

/// The environment of the user's login shell. A good read is kept. After a failed one nothing is kept, and the next
/// caller tries again once `retryAfter` has passed, so a profile that never works does not slow down every request.
final class LoginShell: @unchecked Sendable {
    struct Read {
        var env: [String: String] = [:]
        /// The user's own shell took too long and a simpler one answered: what only their profile sets is missing.
        var partial = false
    }

    private let lock = NSLock()
    /// Held while the shell runs, so callers at the same moment share one read. The main thread never takes it.
    private let reading = NSLock()
    private let retryAfter: TimeInterval
    private let read: (Codex.Cancel?) -> Read
    private var kept: [String: String] = [:]
    private var fresh = false
    private var failedAt: Date?

    init(retryAfter: TimeInterval = 60, read: @escaping (Codex.Cancel?) -> Read) {
        self.retryAfter = retryAfter
        self.read = read
    }

    /// The last good read, else a partial one, or empty. Never waits for a shell.
    var known: [String: String] { lock.withLock { kept } }
    /// The last read did not work, or only in part.
    var failed: Bool { lock.withLock { failedAt != nil } }

    /// The next caller reads the shell again. What is known stays until that works.
    func expire() {
        lock.withLock {
            fresh = false
            failedAt = nil
        }
    }

    /// Can take as long as the shell does, except on the main thread, which gets what is known.
    func environment(cancel: Codex.Cancel? = nil) -> [String: String] {
        if Thread.isMainThread { return known }
        if let current { return current }
        return reading.withLock {
            if let current { return current }
            let found = read(cancel)
            return lock.withLock {
                if !found.env.isEmpty, !found.partial {
                    kept = found.env
                    fresh = true
                    failedAt = nil
                } else if cancel?.isCancelled != true {
                    if kept.isEmpty { kept = found.env }
                    failedAt = Date()
                }
                return kept
            }
        }
    }

    /// What to use without reading the shell, or nil when it should be read.
    private var current: [String: String]? {
        lock.withLock {
            if fresh { return kept }
            guard let failedAt, Date().timeIntervalSince(failedAt) < retryAfter else { return nil }
            return kept
        }
    }
}

enum Providers {
    private static let lock = NSLock()
    private static var memory: ConnectionMemory { .shared }
    /// Where each command was found since launch.
    private static var paths: [Provider: String] = [:]
    /// What Automatic last picked.
    private static var picked: Provider?
    private static var claudeLimitedUntil: Date?

    /// The provider picked in Settings, or for Automatic the first one that worked at the last check. A request waits for a
    /// check only when Automatic knows of no AI that works, or never looked at the Claude account in use.
    /// Can read the disk, the Keychain and the login shell, so never call it on the main thread.
    static func resolve(_ fixed: Provider? = nil) throws -> (Provider, String) {
        if let fixed = fixed ?? Provider(rawValue: Prefs.provider) {
            // Claude picked by hand is wanted now, whatever Automatic remembers.
            if fixed == .claude { lock.withLock { claudeLimitedUntil = nil } }
            if fixed == .custom, Prefs.customURL.isEmpty || Prefs.customModel.isEmpty {
                throw GlideError("Enter your custom server's address and model name in Settings > AI.")
            }
            if fixed == .claude { try requireKey(claudeConnection()) }
            guard let path = place(fixed) else {
                throw GlideError("\(fixed.program) was not found on this Mac. Install it\([.claude, .custom].contains(fixed) ? "" : " and sign in"), or pick another AI in Settings > AI.")
            }
            return (fixed, path)
        }
        guard lastDetection(.claude) != nil || lastDetection(.antigravity) != nil || memory.isExistingUser else { throw GlideError(chooseFirst) }
        let automatic = Automatic(last: { memory[connection($0)] }, check: { check($0) }, checkLater: checkLater, place: place, isGone: { provider in
            memory.save(Detection(provider: provider, problem: .missing, checkedAt: Date()), for: connection(provider))
        })
        let (provider, path) = try automatic.pick(claudeLimited: claudeLimited)
        if provider == .claude { try requireKey(claudeConnection()) }
        lock.withLock { picked = provider }
        return (provider, path)
    }

    /// How Automatic picks. The parts that run commands or remember things are replaced in tests.
    struct Automatic {
        var last: (Provider) -> Detection?
        /// Checks now, and remembers the answer.
        var check: (Provider) -> Detection
        /// The same without holding up the request.
        var checkLater: (Provider) -> Void
        var place: (Provider) -> String?
        /// Remembers that the command is no longer there.
        var isGone: (Provider) -> Void

        private static let candidates = [Provider.claude, .antigravity]
        /// How long an AI that was not ready is taken for that: it may have been installed, signed in or reset since.
        static let staleAfter: TimeInterval = 600

        func pick(claudeLimited: Bool = false, now: Date = Date()) throws -> (Provider, String) {
            var checked: [Provider: Detection] = [:]
            func known(_ provider: Provider) -> Detection { checked[provider] ?? last(provider) ?? Detection(provider: provider, problem: .missing) }
            func checkOnce(_ provider: Provider) { if checked[provider] == nil { checked[provider] = check(provider) } }

            // Claude is not passed over for another company's AI only because its account in use was never checked.
            if last(.claude) == nil { checkOnce(.claude) }
            for _ in 0..<Self.candidates.count {
                for provider in Self.candidates where !Self.candidates.contains(where: { known($0).ready }) { checkOnce(provider) }
                let provider: Provider
                do {
                    provider = try Providers.pick(claudeLimited: claudeLimited, known).0
                } catch {
                    // Claude's own answer says more than a check does.
                    guard let path = place(.claude) else { throw error }
                    return (.claude, path)
                }
                if let path = place(provider) {
                    // For when the picked one fails or reaches its limit, or Claude is ready again.
                    for other in Self.candidates where other != provider && checked[other] == nil && isStale(last(other), now) { checkLater(other) }
                    return (provider, path)
                }
                isGone(provider)
                checked[provider] = Detection(provider: provider, problem: .missing)
            }
            throw GlideError(FriendlyError.noAI)
        }

        private func isStale(_ found: Detection?, _ now: Date) -> Bool {
            guard let found else { return true }
            return !found.ready && found.checkedAt.map { now.timeIntervalSince($0) > Self.staleAfter } != false
        }
    }

    private static var checkingLater: Set<Provider> = []

    private static func checkLater(_ provider: Provider) {
        guard lock.withLock({ checkingLater.insert(provider).inserted }) else { return }
        DispatchQueue.global(qos: .utility).async {
            _ = check(provider)
            lock.withLock { _ = checkingLater.remove(provider) }
        }
    }

    static let chooseFirst = "Choose how Glide connects in Settings > AI, then try again"

    /// Without this check a missing key would let claude use another account it finds.
    private static func requireKey(_ connection: Connection) throws {
        switch connection {
        case .apiKey where !hasKey(.apiKey):
            throw GlideError("Add your Anthropic API key in Settings > AI.")
        case .bedrock where memory.bedrock.signIn == .profile ? memory.bedrock.profile.isEmpty : !hasKey(.bedrock):
            throw GlideError("Finish setting up Amazon Bedrock in Settings > AI.")
        default: break
        }
    }

    /// Whether a key is saved. Never asks for it: after a read that came back empty, true means macOS refused it.
    static func hasKey(_ connection: Connection) -> Bool {
        connection.keychainService.map { Keychain.saved(service: $0) != nil } ?? false
    }

    /// The command where it was last found, or looked up again when it is no longer there.
    private static func place(_ provider: Provider) -> String? {
        var known = lock.withLock { paths[provider] }
        if known == nil, let last = lastDetection(provider), last.problem != .outdated { known = last.path }
        if let known, FileManager.default.isExecutableFile(atPath: known) { return known }
        let found = find(provider.command)
        lock.withLock { paths[provider] = found }
        return found
    }

    /// The account the claude command uses. For someone who never chose one it is worked out once: a key or cloud
    /// account in their shell or Claude settings goes on working, and everybody else gets their Claude sign-in.
    static func claudeConnection() -> Connection {
        if let chosen = memory.claude { return chosen }
        // Working it out can take as long as the login shell does.
        guard !Thread.isMainThread else { return memory.claudeNow }
        guard memory.isExistingUser else { return .claudeCode }
        if hasOwnSetup() { return memory.settle(.terminalSetup) }
        // The shell could not be read, so a key there may have been missed: as before for now, and looked at again next time.
        return loginShell.failed || loginShell.known.isEmpty ? .terminalSetup : memory.settle(.claudeCode)
    }

    /// `hasOwnSetup` for the user's shell and Claude settings file. Can take as long as the login shell does.
    private static func hasOwnSetup() -> Bool {
        let env = loginEnvironment.merging(ProcessInfo.processInfo.environment) { $1 }
        let settings = userSignIn(env)
        return hasOwnSetup(env.merging(settings.env) { $1 }, arguments: settings.arguments)
    }

    /// Whether these settings make claude use something else than the user's Claude sign-in.
    static func hasOwnSetup(_ env: [String: String], arguments: [String] = []) -> Bool {
        let names: Set<String> = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "ANTHROPIC_CUSTOM_HEADERS",
                                  "ANTHROPIC_PROFILE", "ANTHROPIC_FEDERATION_RULE_ID"]
        let clouds = ["BEDROCK", "MANTLE", "VERTEX", "FOUNDRY", "ANTHROPIC_AWS", "ANTHROPIC_GOOGLE_CLOUD"].map { "CLAUDE_CODE_USE_\($0)" }
        return !arguments.isEmpty || env.contains { key, value in
            names.contains(key) && !value.isEmpty || clouds.contains(key) && !["", "0", "false"].contains(value.lowercased())
        }
    }

    /// The connection a provider runs on now. Off the main thread it may read the login shell once; see `claudeConnection`.
    static func connection(_ provider: Provider) -> Connection {
        provider == .claude ? claudeConnection() : memory.connection(provider)
    }

    /// Part of what a session was started with: when it differs from now, the session must be replaced. Holds no key.
    static var connectionStamp: String { memory.stamp }

    /// The first ready AI for Automatic. When there is none, the error says what is wrong with Claude, in a sentence
    /// Chat has a button for. A signed-in Claude that is out of its limit comes last.
    static func pick(claudeLimited: Bool = false, _ check: (Provider) -> Detection) throws -> (Provider, String) {
        let claude = check(.claude)
        if !claudeLimited, claude.ready, let path = claude.path { return (.claude, path) }
        let antigravity = check(.antigravity)
        if antigravity.ready, let path = antigravity.path { return (.antigravity, path) }
        if claude.ready, let path = claude.path { return (.claude, path) }
        switch claude.problem {
        case .signedOut: throw GlideError(FriendlyError.signedOut)
        case .outdated: throw GlideError(FriendlyError.update)
        case .noAnswer: throw GlideError(FriendlyError.noAnswer)
        default: throw GlideError(FriendlyError.noAI)
        }
    }

    /// What Automatic last picked, or would pick from what is remembered, for Settings to show without running anything.
    static var lastChoice: Provider? { lock.withLock { picked } ?? remembered(memory) }

    /// What Automatic picks from the last checks. Nil when none of them found a ready AI.
    static func remembered(_ memory: ConnectionMemory) -> Provider? {
        try? pick(claudeLimited: claudeLimited) {
            memory[memory.connection($0)] ?? Detection(provider: $0, problem: .missing)
        }.0
    }

    /// After an unexpected failure, so the next request looks for the command again. `failure` is its plain sentence:
    /// after a usage limit, which the sign-in check does not show, Automatic prefers Antigravity for half an hour, and a
    /// Claude that is signed out, too old or refuses its key is remembered as that. `connection` is the one that failed,
    /// which may not be the one chosen by now.
    static func forget(after failure: String? = nil, on connection: Connection? = nil) {
        lock.withLock {
            paths = [:]
            if failure?.hasPrefix(FriendlyError.usageLimit) == true, connection ?? memory.claudeNow == memory.claudeNow {
                claudeLimitedUntil = Date().addingTimeInterval(1800)
            }
        }
        guard let failure, let connection = connection ?? memory.claude, var last = memory[connection],
              remember(failure, in: &last, profile: memory.bedrock.signIn == .profile) else { return }
        memory.save(last, for: connection)
    }

    /// Puts what a failed task said about the connection into its last check. False when it says nothing about that.
    static func remember(_ failure: String, in last: inout Detection, profile: Bool) -> Bool {
        switch failure {
        case FriendlyError.signedOut: (last.problem, last.trouble, last.reason) = (.signedOut, nil, nil)
        case FriendlyError.update: (last.problem, last.trouble, last.reason) = (.outdated, nil, nil)
        case FriendlyError.keyRefused: note(.rejected, in: &last)
        case FriendlyError.bedrockRefused: note(profile ? .awsSignedOut : .rejected, in: &last)
        default: return false
        }
        // As new as a check, so Automatic does not look again at the very next request.
        last.checkedAt = Date()
        return true
    }

    private static var claudeLimited: Bool { lock.withLock { claudeLimitedUntil.map { $0 > Date() } ?? false } }

    // MARK: Checking one AI

    /// Posted when Automatic was using Antigravity and Claude turns out to be ready again.
    static let claudeIsBack = Notification.Name("glide.claudeIsBack")

    /// The last check of each AI, also from before a restart, without running anything.
    static func lastDetection(_ provider: Provider) -> Detection? { memory[memory.connection(provider)] }

    /// Where the API key that Claude uses came from: the variable seen at the last check, or Glide's own settings.
    static var claudeKeySource: String? {
        guard ["auto", "claude"].contains(Prefs.provider) else { return nil }
        let own = memory.claude == .apiKey || (memory.claude == .bedrock && memory.bedrock.signIn == .apiKey)
        return own ? "Settings > AI" : lastDetection(.claude)?.keySource
    }

    /// `check`, off the main thread. Cancelling the task ends the command that is running and gives `.stopped`.
    /// `refresh` reads the login shell again, for a check the user asked for.
    static func detect(_ provider: Provider, refresh: Bool = false) async -> Detection {
        let cancel = Codex.Cancel()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                DispatchQueue.global(qos: .userInitiated).async {
                    if refresh { loginShell.expire() }
                    c.resume(returning: check(provider, cancel: cancel))
                }
            }
        } onCancel: {
            cancel.cancel()
        }
    }

    /// Whether this AI is installed, new enough and signed in, and remembers the answer. Runs commands, so never call it
    /// on the main thread. `wanted` is the connection to check, when it is not the one in use. `tested` is what a test of
    /// its key just found, so it is not sent again. Only `paid` lets it send a message that may cost something.
    static func check(_ provider: Provider, as wanted: Connection? = nil, tested: KeyCheck.Outcome? = nil, paid: Bool = false,
                      cancel: Codex.Cancel? = nil) -> Detection {
        // Read here first, so that a cancel can end it.
        _ = loginShell.environment(cancel: cancel)
        guard cancel?.isCancelled != true else { return Detection(provider: provider, problem: .stopped) }
        // For every provider: later, a finished setup would make a new user look like one from before.
        let claude = memory.isExistingUser ? claudeConnection() : memory.settle(.claudeCode)
        let connection = wanted ?? (provider == .claude ? claude : Self.connection(provider))
        let before = lastChoice
        // Only listed, not chosen: a key there can be charged per use.
        if provider == .claude, !memory.hasTerminalSetup, hasOwnSetup() { memory.offerTerminalSetup() }
        var found = Detection(provider: provider, path: find(provider.command, tooOld: { isTooOld($0, cancel: cancel) }))
        let shellPath = loginPath
        found.trace = whereLooked(provider.command, loginPath: shellPath)
        found.add("Terminal settings: \(loginShell.failed ? "took too long, or could not be read" : "read")")
        found.add("Proxy: \(proxyInUse())")
        if let path = found.path {
            probe(&found, path, connection, tested, paid, cancel)
        } else {
            found.problem = .missing
            found.reason = brokenCopy(provider.command, loginPath: shellPath).map {
                "\(provider.program) is at \(($0 as NSString).abbreviatingWithTildeInPath), but it can't be opened. Install it again."
            }
        }
        guard cancel?.isCancelled != true else { return Detection(provider: provider, problem: .stopped) }
        if connection == .claudeCode, found.problem == .signedOut, memory.hasTerminalSetup {
            found.reason = "Claude Code is not signed in. To use the key or account you set up in Terminal, pick \"\(Connection.terminalSetup.name)\"."
        }
        found.add("Result: \(found.problem?.rawValue ?? "ready")\(found.trouble.map { ", \($0.rawValue)" } ?? "")")
        found.shellFailed = loginShell.failed
        found.checkedAt = Date()
        lock.withLock { paths[provider] = found.path }
        memory.save(found, for: connection)
        if provider == .claude, connection == claude, found.ready, Prefs.provider == "auto", before == .antigravity, !claudeLimited {
            // Said once; the next pick sets it again.
            lock.withLock { picked = nil }
            NotificationCenter.default.post(name: claudeIsBack, object: nil)
        }
        return found
    }

    private static func probe(_ found: inout Detection, _ path: String, _ connection: Connection, _ tested: KeyCheck.Outcome?, _ paid: Bool,
                              _ cancel: Codex.Cancel?) {
        func ask(_ arguments: [String], within seconds: Double = 10) -> Data? {
            var went = "answered"
            let data = run(path, arguments, within: seconds, env: environment(for: path, provider: found.provider, as: connection), cancel: cancel) { went = $0 }
            found.add("\(found.provider.command) \(arguments.joined(separator: " ")): \(went)")
            return data
        }
        func version(_ text: String?) -> String? {
            text?.split(whereSeparator: \.isWhitespace).first { $0.first?.isNumber == true }.map(String.init)
        }
        switch found.provider {
        case .antigravity:
            found.version = version(ask(["--version"]).map { String(decoding: $0, as: UTF8.self) })
            guard let data = ask(["usage", "--json"], within: 20) else { return found.problem = .noAnswer }
            guard let json = object(in: data), !quotaLeft(json).isEmpty else {
                return found.problem = .signedOut
            }
            if !hasQuota(json) { found.problem = .noQuota }
        case .codex:
            let said = Codex.run(path, ["--version"], cancel: cancel)
            found.version = version(said?.text)
            found.add("codex --version: \(said.map { "ended with code \($0.status)" } ?? "could not be started, or gave no answer in 10 seconds")")
            guard found.version != nil else { return found.problem = .noAnswer }
            let signIn = Codex.signIn(path: path, cancel: cancel)
            found.add("codex login status: \(signIn)")
            switch signIn {
            case .chatgpt: found.account = "ChatGPT"
            case .apiKey: found.problem = .paidKey
            case .signedOut: found.problem = .signedOut
            case .unknown: found.problem = .noAnswer
            }
        case .claude, .custom:
            found.version = version(ask(["--version"]).map { String(decoding: $0, as: UTF8.self) })
            if let version = found.version, HealthCheck.versionAtLeast(version, HealthCheck.minimumClaude) == false {
                return found.problem = .outdated
            }
            // On Glide's own key or account the user's Claude sign-in does not matter.
            if [.custom, .apiKey, .bedrock].contains(connection), found.version == nil { return found.problem = .noAnswer }
            switch connection {
            case .custom:
                if let tested { return note(tested, in: &found) }
                guard !Prefs.customURL.isEmpty, !Prefs.customModel.isEmpty else { return found.problem = .notSetUp }
                let token = customToken
                if token.isEmpty, hasKey(.custom) { return note(.keychainRefused, in: &found) }
                let outcome = KeyCheck.run(.server(address: Prefs.customURL, key: token, model: Prefs.customModel), cancel: cancel)
                switch outcome {
                case .insecure where !token.isEmpty: note(outcome, in: &found)
                // Set up before Glide tested servers: any answer counted then, and the first task says what is wrong.
                case .insecure, .badAddress, .refused: if !serverAnswers(Prefs.customURL, cancel: cancel) { found.problem = .noServer }
                default: note(outcome, in: &found)
                }
                return
            case .apiKey:
                found.account = "your Anthropic API key"
                if let tested { return note(tested, in: &found) }
                let key = savedKey(.apiKey)
                if key.isEmpty, hasKey(.apiKey) { return note(.keychainRefused, in: &found) }
                return note(KeyCheck.run(.anthropic(key: key), cancel: cancel), in: &found)
            case .bedrock:
                found.account = "Amazon Bedrock"
                return checkBedrock(&found, path, tested, paid, cancel)
            default: break
            }
            // Signed out exits with 1 but still prints the JSON, so the exit code is not checked. Without its settings
            // file a key there does not hide the Claude sign-in; a version that refuses the flag is asked plainly.
            var reply = connection == .claudeCode ? ask(["--setting-sources=", "auth", "status"]) ?? Data() : Data()
            if ClaudeStatus.parse(reply) == .unknown { reply = ask(["auth", "status"]) ?? Data() }
            switch ClaudeStatus.parse(reply) {
            case .ready: (found.account, found.keySource) = ClaudeStatus.account(reply)
            case .signedOut: found.problem = .signedOut
            default: found.problem = .noAnswer
            }
        }
    }

    /// What a test of a key, server or AWS account means for the connection.
    static func note(_ outcome: KeyCheck.Outcome, in found: inout Detection) {
        switch outcome {
        case .works: return
        case .limited: break
        case .stopped: found.problem = .stopped
        case .unreachable, .unreachableRegion, .offline: found.problem = .noServer
        case .rejected:
            found.problem = .notSetUp
            found.trouble = .keyRejected
        case .awsSignedOut:
            found.problem = .notSetUp
            found.trouble = .awsSignedOut
        default: found.problem = .notSetUp
        }
        found.reason = outcome.message
    }

    // MARK: Amazon Bedrock

    private static func checkBedrock(_ found: inout Detection, _ path: String, _ tested: KeyCheck.Outcome?, _ paid: Bool, _ cancel: Codex.Cancel?) {
        let setup = memory.bedrock
        if let tested { return note(tested, in: &found) }
        if setup.signIn == .apiKey {
            let key = savedKey(.bedrock)
            if key.isEmpty, hasKey(.bedrock) { return note(.keychainRefused, in: &found) }
            return note(KeyCheck.run(.bedrock(key: key, region: setup.region, model: setup.model, fastModel: setup.fastModel), cancel: cancel), in: &found)
        }
        guard !setup.profile.isEmpty else {
            found.problem = .notSetUp
            return found.reason = "Choose an AWS profile first."
        }
        if paid { return note(bedrockTurn(path, setup, cancel), in: &found) }
        keepProfileProblem(of: memory[.bedrock], in: &found)
    }

    /// Only a paid message proves a profile, so what the last one showed about it stays. Anything else, such as being
    /// offline or an old Claude Code, was looked at again just now or has nothing to do with the profile.
    static func keepProfileProblem(of last: Detection?, in found: inout Detection) {
        guard let last, last.problem == .notSetUp else { return }
        (found.problem, found.trouble, found.reason) = (last.problem, last.trouble, last.reason)
    }

    /// Tests an AWS profile with one short message for each model, which may cost a little. For the main thread it takes too long.
    static func testProfile(_ setup: BedrockSetup, cancel: Codex.Cancel?) -> KeyCheck.Outcome {
        guard setup.region.isEmpty || KeyCheck.isRegion(setup.region) else { return .badRegion }
        _ = loginShell.environment(cancel: cancel)
        guard let path = find("claude", tooOld: { isTooOld($0, cancel: cancel) }), !isTooOld(path, cancel: cancel) else {
            return cancel?.isCancelled == true ? .stopped : .needsClaude
        }
        return bedrockTurn(path, setup, cancel)
    }

    private static func bedrockTurn(_ path: String, _ setup: BedrockSetup, _ cancel: Codex.Cancel?) -> KeyCheck.Outcome {
        let main = bedrockTurn(path, setup, "sonnet", named: setup.model, cancel)
        guard case .works = main, !setup.fastModel.isEmpty, setup.fastModel != setup.model else { return main }
        return bedrockTurn(path, setup, "haiku", named: setup.fastModel, cancel)
    }

    private static func bedrockTurn(_ path: String, _ setup: BedrockSetup, _ model: String, named name: String, _ cancel: Codex.Cancel?) -> KeyCheck.Outcome {
        let env = sharedEnvironment(for: path, provider: .claude, as: .bedrock).merging(bedrockEnvironment(setup, key: "")) { $1 }
        let output = run(path, ["-p", "Reply with OK.", "--output-format=json", "--tools=", "--safe-mode", "--no-chrome", "--strict-mcp-config",
                                "--no-session-persistence", "--setting-sources=", "--disable-slash-commands", "--effort=low", "--model=\(model)"],
                         within: 60, env: env, cancel: cancel)
        return cancel?.isCancelled == true ? .stopped : KeyCheck.bedrockTurn(output, model: name)
    }

    /// The names in the user's AWS files, without the keys beside them. Reads the disk.
    static func awsProfiles() -> [String] {
        let env = knownEnvironment, home = NSHomeDirectory()
        let files = [env["AWS_CONFIG_FILE"] ?? "\(home)/.aws/config", env["AWS_SHARED_CREDENTIALS_FILE"] ?? "\(home)/.aws/credentials"]
        let names = files.flatMap { awsProfiles(in: FileManager.default.contents(atPath: $0).map { String(decoding: $0, as: UTF8.self) } ?? "") }
        return Set(names).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func awsProfiles(in text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else { return nil }
            let words = line[line.index(after: line.startIndex)..<end].split(separator: " ", maxSplits: 1).map(String.init)
            if words.count == 2 { return words[0] == "profile" ? words[1].trimmingCharacters(in: .whitespaces) : nil }
            return words.first
        }
    }

    /// Whether anything answers at the address. Any reply counts, an error page too; only no connection does not.
    static func serverAnswers(_ address: String, cancel: Codex.Cancel? = nil) -> Bool {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        final class Reply: @unchecked Sendable { var answered = true }
        let reply = Reply(), done = DispatchSemaphore(value: 0)
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "HEAD"
        let task = URLSession.shared.dataTask(with: request) { _, _, error in
            let unreachable: [URLError.Code] = [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .timedOut, .notConnectedToInternet]
            if let code = (error as? URLError)?.code, unreachable.contains(code) { reply.answered = false }
            done.signal()
        }
        task.resume()
        let deadline = Date().addingTimeInterval(6)
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            guard cancel?.isCancelled != true, Date() < deadline else {
                task.cancel()
                return false
            }
        }
        return reply.answered
    }

    private static func quotaLeft(_ usage: [String: Any]) -> [Double] {
        let groups = ((usage["command"] as? [String: Any])?["data"] as? [String: Any])?["groups"] as? [[String: Any]] ?? []
        return groups.flatMap { $0["buckets"] as? [[String: Any]] ?? [] }.compactMap { $0["remaining_fraction"] as? Double }
    }

    /// The JSON object a command printed, also when it wrote a notice or a warning around it.
    static func object(in output: Data) -> [String: Any]? {
        if let whole = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any] { return whole }
        let lines = String(decoding: output, as: UTF8.self).components(separatedBy: "\n")
        guard let end = lines.lastIndex(where: { $0.hasSuffix("}") || $0.hasSuffix("}\r") }) else { return nil }
        for start in lines[...end].indices.filter({ lines[$0].hasPrefix("{") }).prefix(20) {
            let text = lines[start...end].joined(separator: "\n")
            if let found = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] { return found }
        }
        return nil
    }

    /// Every quota bucket of `agy usage --json` must have something left: an empty 5-hour bucket blocks too.
    static func hasQuota(_ usage: [String: Any]) -> Bool {
        let left = quotaLeft(usage)
        return !left.isEmpty && left.allSatisfy { $0 > 0 }
    }

    /// What a command prints, or nil when it did not start, took longer than `seconds` or was cancelled.
    /// Without `env` it gets Glide's own environment. `failure` hears what went wrong, also for one that printed something.
    private static func run(_ path: String, _ arguments: [String], within seconds: Double, env: [String: String]? = nil,
                            cancel: Codex.Cancel?, failure: ((String) -> Void)? = nil) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        if let env { p.environment = env }
        let out = Pipe()
        p.standardOutput = out
        let errors = failure == nil ? nil : ErrorFile()
        p.standardError = errors?.handle ?? FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard cancel?.isCancelled != true else { return nil }
        do { try p.run() } catch {
            failure?("could not be started: \(error.localizedDescription)")
            return nil
        }
        guard cancel?.track(p) ?? true else { return nil }
        defer { _ = cancel?.track(nil) }
        let data = output(of: p, out, within: seconds)
        guard cancel?.isCancelled != true else { return nil }
        if data == nil || p.terminationStatus != 0 {
            let said = errors?.lastLine ?? ""
            failure?((data == nil ? "gave no answer in \(Int(seconds)) seconds" : "ended with code \(p.terminationStatus)") + (said.isEmpty ? "" : ", and said: \(said)"))
        }
        return data
    }

    /// What a short command says about its own failure. A file, because a second pipe would need a reader of its own.
    private final class ErrorFile {
        let handle: FileHandle
        private let url = FileManager.default.temporaryDirectory.appendingPathComponent("glide-check-\(UUID().uuidString).log")

        init?() {
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]),
                  let handle = try? FileHandle(forWritingTo: url) else { return nil }
            self.handle = handle
        }

        deinit {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
        }

        var lastLine: String {
            guard let reader = try? FileHandle(forReadingFrom: url), let size = try? reader.seekToEnd() else { return "" }
            defer { try? reader.close() }
            try? reader.seek(toOffset: size > 4096 ? size - 4096 : 0)
            let data = (try? reader.readToEnd()) ?? Data()
            let line = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }
            return String(Redact.clean(String(line ?? "")).prefix(200))
        }
    }

    // MARK: Finding the commands

    /// The usual folders come first: reading the login shell's PATH can take seconds. For claude a copy too old for
    /// Glide is passed over while another one is new enough.
    static func find(_ command: String, folders: [String]? = nil, loginPath: @autoclosure () -> String = Providers.loginPath,
                     tooOld: (String) -> Bool = { isTooOld($0) }) -> String? {
        func copies(_ folders: [String]) -> [String] {
            folders.map { "\($0)/\(command)" }.filter { FileManager.default.isExecutableFile(atPath: $0) }
        }
        func good(_ path: String) -> Bool { command != "claude" || !tooOld(path) }
        let usual = copies(folders ?? usualFolders(for: command))
        if let first = usual.first(where: good) { return first }
        let others = copies(loginPath().split(separator: ":").map(String.init)).filter { !usual.contains($0) }
        return others.first(where: good) ?? usual.first ?? others.first
    }

    /// Every folder `find` looks in, once each.
    private static func searched(_ command: String, _ folders: [String]?, _ loginPath: String) -> [String] {
        var all: [String] = []
        for folder in (folders ?? usualFolders(for: command)) + loginPath.split(separator: ":").map(String.init) where !all.contains(folder) { all.append(folder) }
        return all
    }

    /// A copy that is there but does not run: without the right to, or a link left behind by an uninstall.
    private static func isBroken(_ path: String) -> Bool {
        let fm = FileManager.default
        return !fm.isExecutableFile(atPath: path) && (fm.fileExists(atPath: path) || (try? fm.destinationOfSymbolicLink(atPath: path)) != nil)
    }

    static func brokenCopy(_ command: String, folders: [String]? = nil, loginPath: String) -> String? {
        searched(command, folders, loginPath).map { "\($0)/\(command)" }.first(where: isBroken)
    }

    /// What is in each folder `find` looks in, for `Detection.details`.
    static func whereLooked(_ command: String, folders: [String]? = nil, loginPath: String) -> [String] {
        ["Looked for \(command) in:"] + searched(command, folders, loginPath).map { (folder: String) -> String in
            let path = "\(folder)/\(command)", fm = FileManager.default
            let there = fm.isExecutableFile(atPath: path) ? "found" : isBroken(path) ? "there, but can't be opened"
                : fm.fileExists(atPath: folder) ? "not there" : "no such folder"
            return "  \(folder): \(there)"
        }
    }

    /// Copies seen to be new enough, by file and change date. An old one is asked again, so an update is noticed.
    private static var newEnough: Set<String> = []

    private static func isTooOld(_ claude: String, cancel: Codex.Cancel? = nil) -> Bool {
        guard !Thread.isMainThread else { return false }
        let real = URL(fileURLWithPath: claude).resolvingSymlinksInPath().path
        let changed = (try? FileManager.default.attributesOfItem(atPath: real))?[.modificationDate] as? Date
        let key = "\(real)|\(changed?.timeIntervalSince1970 ?? 0)"
        if lock.withLock({ newEnough.contains(key) }) { return false }
        guard let data = run(claude, ["--version"], within: 10, env: environment(for: claude, as: .claudeCode), cancel: cancel) else { return false }
        let enough = HealthCheck.versionAtLeast(String(decoding: data, as: UTF8.self), HealthCheck.minimumClaude)
        if enough == true { lock.withLock { _ = newEnough.insert(key) } }
        return enough == false
    }

    /// `find` without the login shell's PATH, which can take seconds to read, so it is safe on the main thread.
    static func installedInUsualPlace(_ command: String) -> Bool {
        usualFolders(for: command).contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(command)") }
    }

    /// Where installers and package managers put commands, so most are found even when the login shell can't be read.
    static func usualFolders(for command: String, home: String = NSHomeDirectory()) -> [String] {
        /// `rest` inside each version kept in `folder`, the newest first.
        func versions(_ folder: String, _ rest: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: "\(home)/\(folder)")) ?? [])
                .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .map { "\(home)/\(folder)/\($0)/\(rest)" }
        }
        let fnm = ["Library/Application Support/fnm", ".local/share/fnm", ".fnm"]
        return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            + (command == "claude" ? ["\(home)/.claude/local"] : [])
            + (command == "codex" ? ["\(home)/.codex/packages/standalone/current/bin"] : [])
            + [".npm-global/bin", ".bun/bin", ".volta/bin", ".asdf/shims", ".local/share/mise/shims", "Library/pnpm", ".nix-profile/bin",
               ".npm-packages/bin", ".yarn/bin", "n/bin", "bin"].map { "\(home)/\($0)" }
            + ["/opt/local/bin"]
            + fnm.flatMap { ["\(home)/\($0)/aliases/default/bin"] + versions("\($0)/node-versions", "installation/bin") }
            + versions(".local/share/mise/installs/node", "bin") + versions(".nvm/versions/node", "bin")
            + (command == "codex" ? ["", home].map { "\($0)/Applications/Codex.app/Contents/Resources" } : [])
    }

    /// The PATH an interactive login shell sets up, so installs through nvm, volta or asdf are found.
    /// Glide is started by launchd and inherits none of it.
    static var loginPath: String { loginEnvironment["PATH"] ?? "" }

    /// The variables an interactive login shell sets up: PATH, and the API keys, cloud and proxy settings
    /// people export in their profile.
    static var loginEnvironment: [String: String] { loginShell.environment() }

    /// What is known of the user's environment now, without starting or waiting for a shell.
    static var knownEnvironment: [String: String] { loginShell.known.merging(ProcessInfo.processInfo.environment) { $1 } }

    static let loginShell = LoginShell(read: { readLoginShell($0) })

    /// `shells` are tried in turn, each for its own number of seconds.
    static func readLoginShell(_ cancel: Codex.Cancel?, shells: [(String, String, Double)]? = nil) -> LoginShell.Read {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        // csh and tcsh refuse joined flags, and read their startup file without any.
        let flags = shell.hasSuffix("csh") ? "-c" : "-ilc"
        // The second one is for a profile that starts another shell, and a shell that takes no such flags.
        var partial = false
        for (path, flags, seconds) in shells ?? [(shell, flags, 15.0), ("/bin/zsh", "-lc", 5.0)] where FileManager.default.isExecutableFile(atPath: path) {
            // A shell profile that waits for input, or leaves a child holding the pipe, must not hold up Glide.
            guard let data = run(path, [flags, "printf '<<glide>>'; /usr/bin/env; printf '<<glide>>'"], within: seconds, cancel: cancel) else {
                guard cancel?.isCancelled != true else { break }
                partial = true
                continue
            }
            let env = parseEnvironment(String(decoding: data, as: UTF8.self))
            if !env.isEmpty { return LoginShell.Read(env: env, partial: partial) }
        }
        return LoginShell.Read()
    }

    /// `env` output between the markers as a dictionary. A value spread over several lines keeps only its first.
    static func parseEnvironment(_ text: String) -> [String: String] {
        let parts = text.components(separatedBy: "<<glide>>")
        guard parts.count >= 3 else { return [:] }
        var env: [String: String] = [:]
        for line in parts[1].split(separator: "\n") {
            guard let eq = line.firstIndex(of: "="), eq != line.startIndex else { continue }
            env[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        return env
    }

    /// Everything the process prints, or nil when it runs longer than `seconds`; it and its process group are then killed.
    /// Returns within about `seconds` + 1 whatever the process does: a child it left holding the pipe is not waited for.
    static func output(of p: Process, _ out: Pipe, within seconds: Double) -> Data? {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var data = Data()
            var ended = false
            var closed = false
        }
        let box = Box(), reader = out.fileHandleForReading, fd = reader.fileDescriptor
        // Never blocks a read: a handler can still run after the source is woken with nothing left to read.
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        // A handler already on its way can run after the close below. `availableData` on a closed handle raises an
        // exception that ends the app, and a raw read could hit a reused descriptor, so it reads only under the lock
        // and only while the descriptor is still open.
        reader.readabilityHandler = { handle in
            box.lock.withLock {
                guard !box.closed, !box.ended else { return }
                var chunk = [UInt8](repeating: 0, count: 65_536)
                let n = read(fd, &chunk, chunk.count)
                if n > 0 {
                    box.data.append(contentsOf: chunk[0..<n])
                } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                    box.ended = true
                    handle.readabilityHandler = nil
                }
            }
        }
        defer {
            box.lock.withLock { box.closed = true }
            reader.readabilityHandler = nil
            try? reader.close()
        }
        let deadline = Date().addingTimeInterval(seconds)
        while p.isRunning, Date() < deadline { usleep(2_000) }
        guard !p.isRunning else {
            // Process runs each child in a group of its own, so this reaches what it started too.
            killpg(p.processIdentifier, SIGKILL)
            kill(p.processIdentifier, SIGKILL)
            return nil
        }
        // What is still in the pipe arrives at once; a child left holding it open gets a moment, not a wait.
        let drained = Date().addingTimeInterval(0.3)
        while !box.lock.withLock({ box.ended }), Date() < drained { usleep(5_000) }
        return box.lock.withLock { box.data }
    }

    /// How claude trusts a company network. They say nothing about the account.
    private static let certificates: Set<String> = ["CLAUDE_CODE_CERT_STORE", "CLAUDE_CODE_CLIENT_CERT", "CLAUDE_CODE_CLIENT_KEY",
                                                    "CLAUDE_CODE_CLIENT_KEY_PASSPHRASE"]

    /// Sign-in, cloud and proxy settings the CLI needs. Not for the custom server: the user's own Anthropic
    /// key or cloud account must not be sent there.
    /// Antigravity gets only Google's. On a connection chosen in Glide, claude gets none that could put it on another
    /// account; `terminalSetup` is the one that takes them all.
    static func passesThrough(_ key: String, provider: Provider, as connection: Connection = .terminalSetup) -> Bool {
        if ["NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE", "SSL_CERT_DIR"].contains(key) || key.uppercased().hasSuffix("_PROXY") { return true }
        switch provider {
        case .claude where connection == .claudeCode:
            return key.hasPrefix("CLAUDE_CODE_") && key != "CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST" && !key.hasSuffix("_FILE_DESCRIPTOR")
                && !["CLAUDE_CODE_USE_", "CLAUDE_CODE_SKIP_"].contains { key.hasPrefix($0) }
        case .claude where connection == .bedrock:
            return ["AWS_CONFIG_FILE", "AWS_SHARED_CREDENTIALS_FILE", "AWS_CA_BUNDLE"].contains(key) || certificates.contains(key)
        case .claude where connection == .apiKey: return certificates.contains(key)
        case .claude:
            return ["CLOUD_ML_REGION", "GCLOUD_PROJECT"].contains(key)
                || ["ANTHROPIC_", "CLAUDE_CODE_", "AWS_", "GOOGLE_", "VERTEX_REGION_", "CLOUDSDK_", "AZURE_"].contains { key.hasPrefix($0) }
        case .antigravity: return key.hasPrefix("GOOGLE_")
        case .custom, .codex: return false
        }
    }

    /// What a CLI child gets: only what it needs from Glide's own environment and the login shell's,
    /// and a PATH that finds node and friends. For claude it also puts it on the connection in use, or on `wanted`,
    /// with its key from the Keychain. Never call it on the main thread.
    static func environment(for path: String, provider: Provider = .claude, as wanted: Connection? = nil,
                            settings: [String: String]? = nil) -> [String: String] {
        let connection = wanted ?? Self.connection(provider)
        switch connection {
        case .claudeCode, .terminalSetup:
            let settings = settings ?? userSignIn(ProcessInfo.processInfo.environment.merging(loginEnvironment) { own, _ in own }).env
            return sharedEnvironment(for: path, provider: provider, as: connection, settings: settings)
        case .apiKey: return sharedEnvironment(for: path, provider: provider, as: connection).merging(apiKeyEnvironment(savedKey(.apiKey))) { $1 }
        case .bedrock:
            return sharedEnvironment(for: path, provider: provider, as: connection).merging(bedrockEnvironment(memory.bedrock, key: savedKey(.bedrock))) { $1 }
        case .custom, .codex, .antigravity: return sharedEnvironment(for: path, provider: provider, as: connection)
        }
    }

    /// `environment` without the account. `settings` come from Claude's settings file.
    private static func sharedEnvironment(for path: String, provider: Provider, as connection: Connection,
                                          settings: [String: String] = [:]) -> [String: String] {
        var env: [String: String] = [:]
        let parent = ProcessInfo.processInfo.environment, login = loginEnvironment
        for (key, value) in login.merging(parent, uniquingKeysWith: { $1 }) where passesThrough(key, provider: provider, as: connection) {
            env[key] = value
        }
        for key in ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "CLAUDE_CONFIG_DIR"] {
            env[key] = parent[key] ?? login[key]
        }
        let own = (path as NSString).deletingLastPathComponent
        env["PATH"] = [own, "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", login["PATH"] ?? ""]
            .filter { !$0.isEmpty }.joined(separator: ":")
        env.merge(textEncoding(for: env)) { $1 }
        // Before the proxy: the file can hold one, or exceptions that leave out Glide's own address.
        env.merge(settings.filter { passesThrough($0.key, provider: provider, as: connection) }) { $1 }
        return withProxy(env, server: provider == .custom ? KeyCheck.address(Prefs.customURL) : nil)
    }

    /// Terminal sets one of these, not the login shell. Without any, tools an AI runs garble accents and non-Latin letters.
    static func textEncoding(for env: [String: String]) -> [String: String] {
        ["LANG", "LC_ALL", "LC_CTYPE"].contains { env[$0]?.isEmpty == false } ? [:] : ["LC_CTYPE": "UTF-8"]
    }

    /// `env` with the proxy from System Settings. `server` is the custom server's address: one on the local network was
    /// always asked for directly, and the proxy usually can't reach it.
    static func withProxy(_ env: [String: String], server: String? = nil, system: [String: Any] = SystemProxy.settings) -> [String: String] {
        var added = SystemProxy.variables(for: env, system: system)
        if added["HTTPS_PROXY"] != nil, let host = server.flatMap({ URL(string: $0)?.host }), KeyCheck.isLocal(host) {
            for key in ["NO_PROXY", "no_proxy"] { added[key] = "\(added[key] ?? ""),\(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))" }
        }
        return env.merging(added) { $1 }
    }

    static func hasExportedProxy(_ env: [String: String]) -> Bool {
        env.contains { ["https_proxy", "http_proxy", "all_proxy"].contains($0.key.lowercased()) && !$0.value.isEmpty }
    }

    /// Where the proxy an AI gets comes from, without its address.
    private static func proxyInUse() -> String {
        if hasExportedProxy(knownEnvironment) { return "from your Terminal settings" }
        if withProxy([:])["HTTPS_PROXY"] != nil { return "from System Settings" }
        return FriendlyError.usesUnsupportedProxy() ? "automatic or SOCKS, which Glide can't pass on" : "none"
    }

    /// The Keychain can wait for the user, so the main thread gets nothing.
    private static func savedKey(_ connection: Connection) -> String {
        guard !Thread.isMainThread, let service = connection.keychainService else { return "" }
        return Keychain.read(service: service)
    }

    /// Settings files cannot replace the account, and commands claude runs do not get the key. Not for the Claude sign-in:
    /// claude does not look for that one when a host manages the account.
    private static let managed = ["CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST": "1", "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB": "1"]

    /// claude on an Anthropic API key. A key is always set: without one claude would use the user's Claude sign-in.
    static func apiKeyEnvironment(_ key: String) -> [String: String] {
        managed.merging(["ANTHROPIC_API_KEY": key.isEmpty ? "none" : key]) { $1 }
    }

    /// claude on the user's AWS account. Not `managed`: claude then refuses an AWS profile ("credentials are managed by
    /// the desktop app"). Every session leaves out the settings files, so those cannot replace the account either.
    static func bedrockEnvironment(_ setup: BedrockSetup, key: String) -> [String: String] {
        var env = ["CLAUDE_CODE_USE_BEDROCK": "1", "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB": "1"]
        if !setup.region.isEmpty { env["AWS_REGION"] = setup.region }
        switch setup.signIn {
        case .apiKey: env["AWS_BEARER_TOKEN_BEDROCK"] = key.isEmpty ? "none" : key
        case .profile: env["AWS_PROFILE"] = setup.profile
        }
        if !setup.model.isEmpty {
            env["ANTHROPIC_DEFAULT_SONNET_MODEL"] = setup.model
            env["ANTHROPIC_DEFAULT_OPUS_MODEL"] = setup.model
        }
        let fast = setup.fastModel.isEmpty ? setup.model : setup.fastModel
        if !fast.isEmpty { env["ANTHROPIC_DEFAULT_HAIKU_MODEL"] = fast }
        return env
    }

    /// How the user signs in to Claude, when they set it up in Claude Code's settings file. Glide skips that
    /// file so their hooks and permissions stay out, which would skip the sign-in too.
    static func signIn(fromSettings data: Data) -> (env: [String: String], arguments: [String]) {
        guard let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([:], []) }
        // Claude takes numbers and booleans here too, so one of them must not cost the key beside it.
        let env = (settings["env"] as? [String: Any] ?? [:]).filter { passesThrough($0.key, provider: .claude) }.compactMapValues { value -> String? in
            guard let number = value as? NSNumber else { return value as? String }
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
        }
        let helpers = settings.filter { ["apiKeyHelper", "awsAuthRefresh", "awsCredentialExport"].contains($0.key) }
        guard !helpers.isEmpty, let json = try? JSONSerialization.data(withJSONObject: helpers) else { return (env, []) }
        return (env, ["--settings", String(decoding: json, as: UTF8.self)])
    }

    static func userSignIn(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> (env: [String: String], arguments: [String]) {
        let folder = environment["CLAUDE_CONFIG_DIR"] ?? "\(NSHomeDirectory())/.claude"
        guard let data = FileManager.default.contents(atPath: "\(folder)/settings.json") else { return ([:], []) }
        return signIn(fromSettings: data)
    }

    /// Extra arguments every claude process needs to sign in on the connection in use. Only `terminalSetup` takes the
    /// user's own key commands; the others leave out the settings files, where a key could replace the account.
    static func signInArguments(_ provider: Provider) -> [String] {
        guard !provider.usesTurns else { return [] }
        guard connection(provider) == .terminalSetup else { return ["--setting-sources="] }
        return userSignIn(loginEnvironment.merging(ProcessInfo.processInfo.environment) { $1 }).arguments
    }

    /// The claude CLI sent to the custom server. A token is always set: without one claude would send the
    /// user's own Claude sign-in to that server. The key is never sent over plain http outside the local network.
    static func customEnvironment(url: String, model: String, token: String) -> [String: String] {
        let address = KeyCheck.address(url) ?? url
        let exposed = URL(string: address).map { $0.scheme == "http" && !KeyCheck.isLocal($0.host ?? "") } ?? false
        let token = exposed ? "" : token
        return managed.merging([
            "ANTHROPIC_BASE_URL": address,
            "ANTHROPIC_AUTH_TOKEN": token.isEmpty ? "none" : token,
            // OpenRouter asks for it to be empty rather than missing.
            "ANTHROPIC_API_KEY": "",
            "ANTHROPIC_DEFAULT_HAIKU_MODEL": model,
            "ANTHROPIC_SMALL_FAST_MODEL": model,
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
        ]) { $1 }
    }

    // MARK: The custom server's key, kept in the Keychain

    static var customToken: String {
        get { Keychain.read(service: "Glide custom endpoint") }
        set { Keychain.write(newValue, service: "Glide custom endpoint") }
    }
}

/// A secret Glide keeps in the login Keychain, one per service.
enum Keychain {
    private static func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "token"]
    }

    static func read(service: String) -> String {
        var query = query(service)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Changes the item in place, so a failure keeps the old key. An empty value removes it. False when it did not work.
    @discardableResult
    static func write(_ value: String, service: String) -> Bool {
        let item = query(service)
        guard !value.isEmpty else {
            return [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(item as CFDictionary))
        }
        // The last characters sit beside the key, where they can be shown without asking for it.
        let change: [String: Any] = [kSecValueData as String: Data(value.utf8), kSecAttrComment as String: ending(value)]
        let status = SecItemUpdate(item as CFDictionary, change as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(item.merging(change) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    /// Empty for a short key, which four characters would give away.
    static func ending(_ value: String) -> String { value.count >= 16 ? String(value.suffix(4)) : "" }

    /// Whether there is a key and how it ends. Never asks for the key itself, so macOS shows no prompt.
    static func saved(service: String) -> Connections.SavedKey? {
        var query = query(service)
        query[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let found = item as? [String: Any] else { return nil }
        let ending = found[kSecAttrComment as String] as? String ?? ""
        return Connections.SavedKey(ending: ending.isEmpty ? nil : ending)
    }
}

/// A CLI's stderr, kept in ~/Library/Logs/Glide so failures can be looked into, with the last line for messages.
final class StderrLog {
    let pipe = Pipe()
    private let url: URL
    private let lock = NSLock()
    private var tail = ""
    /// Kept until its line is complete: half a key is not recognised as one.
    private var unfinished = Data()
    private static let longestLine = 65_536

    init(_ name: String, in folder: URL? = nil) {
        let dir = folder ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Glide")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        url = dir.appendingPathComponent("\(name).log")
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self?.append(data, ended: data.isEmpty)
        }
    }

    /// With the line still arriving, and without keys: it is shown to the user. Call with the lock held.
    private var lines: [Substring] {
        (tail + Redact.clean(String(decoding: unfinished, as: UTF8.self))).split(separator: "\n")
    }

    var lastLine: String {
        lock.withLock {
            lines.last.map { String($0.trimmingCharacters(in: .whitespaces).prefix(200)) } ?? ""
        }
    }

    /// The last line, or the first `error:` line when the last one is only the CLI's "try '--help'" hint.
    var reason: String {
        let last = lastLine
        guard last.contains("'--help'") else { return last }
        let error = lock.withLock {
            lines.first { $0.lowercased().hasPrefix("error:") }.map { String($0.prefix(200)) }
        }
        return error ?? last
    }

    private func append(_ data: Data, ended: Bool) {
        lock.withLock {
            unfinished.append(data)
            let end = ended || unfinished.count > Self.longestLine ? unfinished.endIndex : unfinished.lastIndex(of: 0x0A).map { $0 + 1 }
            guard let end, end > unfinished.startIndex else { return }
            let text = Redact.clean(String(decoding: unfinished[..<end], as: UTF8.self))
            unfinished = Data(unfinished[end...])
            tail = String((tail + text).suffix(2000))
            let fm = FileManager.default
            // Capped at about 2 MB: one older file is kept beside the current one.
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
                let old = url.deletingPathExtension().appendingPathExtension("old.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
        }
    }
}

/// Agent Client Protocol (JSON-RPC over stdio), as `agy acp` speaks it, translated to and from the claude
/// stream-json events the rest of Glide already handles.
enum ACP {
    static let arguments = ["acp", "--include-default-customizations=false"]

    /// agy reads files in its workspace without asking, so it gets an empty folder rather than ~/.glide.
    static var workspace: String {
        let dir = Journal.home.appendingPathComponent("antigravity")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir.path
    }

    static func request(_ id: Int, _ method: String, _ params: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
    }

    static func newSession(cwd: String, port: UInt16, token: String, prompt: String) -> [String: Any] {
        [
            "cwd": cwd,
            "mcpServers": [["type": "http", "name": "glide", "url": "http://127.0.0.1:\(port)/mcp/normalized",
                            "headers": [["name": "Authorization", "value": "Bearer \(token)"]]] as [String: Any]],
            "_meta": ["antigravity": ["systemPrompt": ["append": prompt]]],
        ]
    }

    /// Claude message content blocks to ACP prompt blocks. Without `images`, pictures are left out and the model is told.
    static func prompt(_ content: [[String: Any]], images: Bool = true) -> [[String: Any]] {
        var dropped = 0
        var blocks: [[String: Any]] = content.compactMap { block in
            if block["type"] as? String == "document" { return ["type": "text", "text": Attachments.words(of: block)] }
            if let source = block["source"] as? [String: Any] {
                guard images else {
                    dropped += 1
                    return nil
                }
                return ["type": "image", "mimeType": source["media_type"] ?? "image/jpeg", "data": source["data"] ?? ""]
            }
            return block["type"] as? String == "text" ? block : nil
        }
        if dropped > 0 {
            blocks.append(["type": "text", "text": "(Glide left out \(dropped) picture\(dropped == 1 ? "" : "s") from this message: this session cannot take pictures, so you cannot see the screen or anything the user attached. If the request needs them, say so.)"])
        }
        return blocks
    }

    /// Whether agy's initialize reply says prompts may hold images. The protocol treats a missing value as no.
    static func takesImages(_ result: Any?) -> Bool {
        let capabilities = (result as? [String: Any])?["agentCapabilities"] as? [String: Any]
        return (capabilities?["promptCapabilities"] as? [String: Any])?["image"] as? Bool ?? false
    }

    /// Only Glide's own tools may run. Everything else agy asks about (shell, edits, reading outside its folder) is refused.
    static func permissionReply(_ message: [String: Any]) -> [String: Any] {
        let params = message["params"] as? [String: Any] ?? [:]
        let call = params["toolCall"] as? [String: Any] ?? [:]
        let glide = call["name"] as? String == "call_mcp_tool" && (call["rawInput"] as? [String: Any])?["ServerName"] as? String == "glide"
        let options = params["options"] as? [[String: Any]] ?? []
        let pick = options.first { ($0["kind"] as? String ?? "") == (glide ? "allow_once" : "reject_once") }
        let outcome: [String: Any] = pick.map { ["outcome": "selected", "optionId": $0["optionId"] ?? ""] } ?? ["outcome": "cancelled"]
        return ["jsonrpc": "2.0", "id": message["id"] ?? NSNull(), "result": ["outcome": outcome]]
    }

    /// A `session/update` as the claude event Agent.handle understands, or nil.
    static func event(_ update: [String: Any]) -> [String: Any]? {
        switch update["sessionUpdate"] as? String {
        case "tool_call":
            let raw = update["rawInput"] as? [String: Any] ?? [:]
            let glide = raw["ServerName"] as? String == "glide"
            let name = glide ? "mcp__glide__\(raw["ToolName"] as? String ?? "")" : update["name"] as? String ?? update["title"] as? String ?? "tool"
            let block: [String: Any] = ["type": "tool_use", "id": update["toolCallId"] ?? "", "name": name,
                                        "input": glide ? raw["Arguments"] ?? [:] : raw]
            return ["type": "assistant", "message": ["content": [block]]]
        case "tool_call_update" where ["failed", "completed"].contains(update["status"] as? String ?? ""):
            let failed = update["status"] as? String == "failed"
            let text = (update["content"] as? [[String: Any]] ?? [])
                .compactMap { ($0["content"] as? [String: Any])?["text"] as? String }.joined(separator: " ")
            return ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": update["toolCallId"] ?? "",
                                                             "is_error": failed, "content": text.isEmpty && failed ? "failed" : text] as [String: Any]]]]
        case "agent_thought_chunk":
            guard let text = (update["content"] as? [String: Any])?["text"] as? String, !text.isEmpty else { return nil }
            return Activity.streamEvent(.thinking(text))
        case "plan":
            let entries = (update["entries"] as? [[String: Any]] ?? []).compactMap { entry -> String? in
                guard let text = entry["content"] as? String, !text.isEmpty else { return nil }
                return entry["status"] as? String == "completed" ? "✓ \(text)" : text
            }
            return ["type": "system", "subtype": "plan", "entries": entries]
        case "usage_update":
            return ["type": "assistant", "message": ["content": [[String: Any]](), "usage": ["input_tokens": update["used"] ?? 0]]]
        default:
            return nil
        }
    }

    /// The reply to a `session/prompt` as a claude result event.
    static func result(_ response: [String: Any], text: String) -> [String: Any] {
        if let error = response["error"] as? [String: Any] {
            let why = error["message"] as? String ?? "unknown error"
            return ["type": "result", "is_error": true, "result": "Antigravity could not finish: \(why)"]
        }
        let result = response["result"] as? [String: Any] ?? [:]
        let u = result["usage"] as? [String: Any] ?? [:]
        let reason = result["stopReason"] as? String ?? ""
        let why = ["refusal": "Antigravity declined to do this. Try asking in another way.",
                   "max_tokens": "Antigravity's answer got too long, so it stopped. Ask for a smaller part.",
                   "max_turn_requests": "Antigravity reached its step limit before it finished. Ask it to carry on."][reason]
        return [
            "type": "result", "is_error": why != nil, "subtype": reason,
            "result": text.isEmpty ? why ?? text : text,
            "usage": ["input_tokens": u["inputTokens"] ?? 0, "output_tokens": u["outputTokens"] ?? 0,
                      "cache_read_input_tokens": u["cachedReadTokens"] ?? 0, "cache_creation_input_tokens": u["cachedWriteTokens"] ?? 0],
        ]
    }
}
