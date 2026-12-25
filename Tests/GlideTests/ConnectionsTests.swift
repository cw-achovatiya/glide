import AppKit
import Testing
@testable import Glide

/// Preferences in memory that, like the real ones, any thread may use: a check writes off the main thread.
private final class SharedDefaults: UserDefaults {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }
}

struct ConnectionMemoryTests {
    @Test func aCheckIsRememberedAfterARestart() {
        let defaults = SharedDefaults()
        let found = Detection(provider: .claude, path: "/bin/claude", version: "2.1.300", checkedAt: Date(timeIntervalSince1970: 5))
        ConnectionMemory(defaults).save(found, for: .claudeCode)
        #expect(ConnectionMemory(defaults)[.claudeCode] == found)
        #expect(ConnectionMemory(defaults)[.apiKey] == nil)
    }

    @Test func aChoiceMadeMeanwhileBeatsTheOneWorkedOut() {
        let memory = ConnectionMemory(SharedDefaults())
        memory.use(.apiKey)
        #expect(memory.settle(.terminalSetup) == .apiKey)
        #expect(ConnectionMemory(memory.defaults).claude == .apiKey)
        #expect(!memory.hasTerminalSetup)
    }

    /// Choosing Codex writes the old setting, which alone would look like a user from before with a shell setup to keep.
    @Test func aNewUsersFirstChoiceDoesNotLetAStrayKeyIn() {
        let memory = ConnectionMemory(SharedDefaults())
        memory.use(.codex)
        #expect(memory.claude == .claudeCode)
        #expect(memory.provider == "codex")
        #expect(Connections.chosen(in: memory) == .codex)
    }

    @Test func automaticFollowsTheLastChecksWithoutRunningAnything() {
        let memory = ConnectionMemory(SharedDefaults())
        #expect(Connections.chosen(in: memory) == nil)
        memory.save(Detection(provider: .antigravity, path: "/bin/agy"), for: .antigravity)
        #expect(Connections.chosen(in: memory) == .antigravity)
        memory.save(Detection(provider: .claude, path: "/bin/claude"), for: .claudeCode)
        #expect(Connections.chosen(in: memory) == .claudeCode)
    }

    @Test func goingBackToAutomaticKeepsTheClaudeAccount() {
        let memory = ConnectionMemory(SharedDefaults())
        memory.useAutomatic()
        #expect(memory.defaults.object(forKey: "provider") == nil, "a new user must not look like one from before")
        memory.use(.apiKey)
        memory.use(.codex)
        memory.useAutomatic()
        memory.save(Detection(provider: .claude, path: "/bin/claude"), for: .apiKey)
        #expect(Connections.chosen(in: memory) == .apiKey)
    }

    @Test func aNewKeyChangesTheStampThatRestartsSessions() {
        let memory = ConnectionMemory(SharedDefaults())
        let before = memory.stamp
        memory.keyChanged()
        #expect(memory.stamp != before)
    }
}

struct ConnectionEnvironmentTests {
    @Test func strayCredentialsDoNotReachAChosenConnection() {
        let stray = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "ANTHROPIC_PROFILE", "CLAUDE_CODE_USE_BEDROCK",
                     "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_SKIP_BEDROCK_AUTH", "CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST", "AWS_PROFILE",
                     "AWS_BEARER_TOKEN_BEDROCK", "AWS_SECRET_ACCESS_KEY", "GOOGLE_APPLICATION_CREDENTIALS"]
        for connection in [Connection.claudeCode, .apiKey, .bedrock] {
            for key in stray { #expect(!Providers.passesThrough(key, provider: .claude, as: connection), "\(key) on \(connection)") }
            #expect(Providers.passesThrough("HTTPS_PROXY", provider: .claude, as: connection))
        }
        #expect(Providers.passesThrough("CLAUDE_CODE_OAUTH_TOKEN", provider: .claude, as: .claudeCode))
        #expect(!Providers.passesThrough("CLAUDE_CODE_OAUTH_TOKEN", provider: .claude, as: .apiKey))
        for key in stray { #expect(Providers.passesThrough(key, provider: .claude, as: .terminalSetup)) }
    }

    @Test func aMissingKeyNeverFallsBackToTheClaudeSignIn() {
        #expect(Providers.apiKeyEnvironment("")["ANTHROPIC_API_KEY"] == "none")
        #expect(Providers.apiKeyEnvironment("sk-1")["ANTHROPIC_API_KEY"] == "sk-1")
        #expect(Providers.bedrockEnvironment(BedrockSetup(), key: "")["AWS_BEARER_TOKEN_BEDROCK"] == "none")
    }

    @Test func bedrockUsesAKeyOrAProfileNeverBoth() {
        let keyed = Providers.bedrockEnvironment(BedrockSetup(profile: "work", model: "us.anthropic.a"), key: "k")
        #expect(keyed["AWS_BEARER_TOKEN_BEDROCK"] == "k" && keyed["AWS_PROFILE"] == nil && keyed["AWS_REGION"] == "us-east-1")
        #expect(keyed["ANTHROPIC_DEFAULT_HAIKU_MODEL"] == "us.anthropic.a", "simple requests must not go to a model the account may lack")
        let profile = Providers.bedrockEnvironment(BedrockSetup(signIn: .profile, profile: "work", region: "", fastModel: "h"), key: "k")
        #expect(profile["AWS_PROFILE"] == "work" && profile["AWS_BEARER_TOKEN_BEDROCK"] == nil && profile["AWS_REGION"] == nil)
        #expect(profile["CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST"] == nil, "claude refuses every AWS profile with it")
        #expect(profile["ANTHROPIC_DEFAULT_HAIKU_MODEL"] == "h" && profile["ANTHROPIC_DEFAULT_SONNET_MODEL"] == nil)
    }

    @Test func onlyARealShellSetupIsKeptForExistingUsers() {
        #expect(Providers.hasOwnSetup(["ANTHROPIC_API_KEY": "k"]))
        #expect(Providers.hasOwnSetup(["CLAUDE_CODE_USE_BEDROCK": "1"]))
        #expect(Providers.hasOwnSetup(["CLAUDE_CODE_USE_VERTEX": "1"]))
        #expect(Providers.hasOwnSetup(["ANTHROPIC_BASE_URL": "https://gateway.example"]))
        #expect(Providers.hasOwnSetup([:], arguments: ["--settings", "{}"]))
        #expect(!Providers.hasOwnSetup(["CLAUDE_CODE_USE_BEDROCK": "0", "ANTHROPIC_API_KEY": "", "CLAUDE_CODE_USE_POWERSHELL_TOOL": "1", "AWS_PROFILE": "x"]))
    }

    @Test func awsProfilesAreReadWithoutTheirKeys() {
        let text = "[default]\nregion = us-east-1\n[profile work]\n[sso-session corp]\n[services x]\naws_secret_access_key = [no]\n"
        #expect(Providers.awsProfiles(in: text) == ["default", "work"])
    }
}

@MainActor
struct ConnectionsTests {
    @Test func aFinishedSignInIsNoticedWhileGlideIsBehind() async {
        let model = connections(ConnectionMemory(SharedDefaults()), Box())
        model.checkAwaited()
        model.fix(.claudeCode, "Sign in") {}
        model.checkAwaited(now: Date().addingTimeInterval(601))
        #expect(model.busy.isEmpty)
        model.checkAwaited()
        #expect(await TestSetup.until(5) { model.results[.claudeCode]?.ready == true })
    }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var keys: [String: String] = [:]
        var targets: [KeyCheck.Target] = []
        var checks = 0
        var ready = true
        var keychainWorks = true
        /// The user pressed Deny when macOS asked.
        var refusesToRead = false
        /// Holds the test until it is signalled or cancelled.
        var hold = false
    }

    private func connections(_ memory: ConnectionMemory, _ box: Box, outcome: KeyCheck.Outcome = .works([])) -> Connections {
        Connections(memory: memory, outside: .init(
            check: { connection, tested, _ in
                box.lock.withLock { box.checks += 1 }
                var found = Detection(provider: connection.provider, path: "/bin/x", problem: box.ready ? nil : .missing, checkedAt: Date())
                if box.ready, let tested { Providers.note(tested, in: &found) }
                memory.save(found, for: connection)
                return found
            },
            test: { target, cancel in
                box.lock.withLock { box.targets.append(target) }
                while box.hold, !cancel.isCancelled { usleep(1000) }
                return outcome
            },
            testProfile: { _, _ in outcome },
            readKey: { service in box.refusesToRead ? "" : box.lock.withLock { box.keys[service] ?? "" } },
            writeKey: { key, service in
                guard box.keychainWorks else { return false }
                box.lock.withLock { box.keys[service] = key.isEmpty ? nil : key }
                return true
            },
            savedKey: { service in box.lock.withLock { box.keys[service].map { .init(ending: String($0.suffix(4))) } } }))
    }

    @Test func nothingIsCheckedUntilAsked() async {
        let box = Box(), memory = ConnectionMemory(SharedDefaults())
        memory.save(Detection(provider: .codex, path: "/bin/codex", version: "1"), for: .codex)
        let model = connections(memory, box)
        #expect(model.state(.codex) == .connected, "remembered from before")
        #expect(model.state(.claudeCode) == .notChecked)
        #expect(model.state(.apiKey) == .notSetUp)
        #expect(!model.shown.contains(.terminalSetup))
        #expect(box.checks == 0)
        await model.checkThisMac()
        #expect(box.checks == 3)
        #expect(model.state(.claudeCode) == .connected)
        #expect(model.busy.isEmpty)
    }

    @Test func aKeyThatWorksIsKeptAndUsed() async {
        let box = Box(), model = connections(ConnectionMemory(SharedDefaults()), box)
        #expect(await model.save(apiKey: " sk-ant-1234 \n") == .works([]))
        #expect(box.targets == [.anthropic(key: "sk-ant-1234")])
        #expect(box.keys == ["Glide Anthropic API key": "sk-ant-1234"])
        #expect(model.chosen == .apiKey)
        #expect(model.savedKeys[.apiKey]?.ending == "1234")
    }

    @Test func aRejectedKeyChangesNothing() async {
        let box = Box(), memory = ConnectionMemory(SharedDefaults())
        memory.use(.codex)
        let model = connections(memory, box, outcome: .rejected), stamp = memory.stamp
        #expect(await model.save(apiKey: "sk-bad", anyway: true) == .rejected)
        #expect(box.keys.isEmpty)
        #expect(model.chosen == .codex)
        #expect(model.outcomes[.apiKey] == .rejected)
        #expect(memory.stamp == stamp)
    }

    @Test func aKeyWaitsForClaudeCodeToBeInstalled() async {
        let box = Box(), memory = ConnectionMemory(SharedDefaults())
        memory.use(.codex)
        box.ready = false
        let model = connections(memory, box)
        #expect(await model.save(apiKey: "sk-1")?.works == true)
        #expect(model.chosen == .codex)
        #expect(model.state(.apiKey) == .notInstalled)
        #expect(model.fixTitle(.apiKey) == "Install")
    }

    @Test func aKeychainThatFailsIsSaid() async {
        let box = Box(), model = connections(ConnectionMemory(SharedDefaults()), box)
        box.keychainWorks = false
        #expect(await model.save(apiKey: "sk-1") == .notSaved)
        #expect(model.chosen == nil)
    }

    @Test func aSavedKeyThatMacOSKeepsBackIsNotTakenForAMissingOne() async {
        let box = Box(), model = connections(ConnectionMemory(SharedDefaults()), box)
        await model.save(bedrock: BedrockSetup(), key: "k")
        box.refusesToRead = true
        #expect(await model.save(bedrock: BedrockSetup(), key: nil) == .keychainRefused)
        #expect(box.targets.count == 1, "nothing is sent without it")
        #expect(box.keys.count == 1)
    }

    @Test func aSetupFoundInTheTerminalIsOfferedAndCheckedButNotChosen() async {
        let box = Box(), memory = ConnectionMemory(SharedDefaults()), model = connections(memory, box)
        _ = memory.settle(.claudeCode)
        memory.offerTerminalSetup()
        #expect(model.shown.contains(.terminalSetup))
        await model.checkThisMac()
        #expect(model.results[.terminalSetup]?.ready == true)
        #expect(memory.claude == .claudeCode && model.chosen == .claudeCode)
    }

    @Test func anOldServersKeyIsNotSentToANewOne() async {
        let box = Box(), memory = ConnectionMemory(SharedDefaults()), model = connections(memory, box)
        await model.save(server: "https://openrouter.ai/api/v1", model: "a", key: "sk-or")
        await model.save(server: "https://openrouter.ai/api", model: "b", key: nil)
        await model.save(server: "https://evil.example", model: "b", key: nil)
        #expect(box.targets == [.server(address: "https://openrouter.ai/api", key: "sk-or", model: "a"),
                                .server(address: "https://openrouter.ai/api", key: "sk-or", model: "b"),
                                .server(address: "https://evil.example", key: "", model: "b")])
        #expect(box.keys.isEmpty)
        #expect(model.customAddress == "https://evil.example" && model.customModel == "b")
    }

    @Test func aCancelledTestSavesNothing() async {
        let box = Box(), model = connections(ConnectionMemory(SharedDefaults()), box)
        box.hold = true
        async let outcome = model.save(apiKey: "sk-1")
        #expect(await TestSetup.until(5) { !box.lock.withLock { box.targets.isEmpty } })
        #expect(model.state(.apiKey) == .checking)
        #expect(await model.save(apiKey: "sk-2") == nil, "one at a time")
        model.cancel(.apiKey)
        #expect(await outcome == .stopped)
        #expect(box.keys.isEmpty && model.chosen == nil && model.busy.isEmpty)
    }

    @Test func aRemovedKeyIsForgottenEverywhere() async {
        let box = Box(), model = connections(ConnectionMemory(SharedDefaults()), box)
        await model.save(apiKey: "sk-1")
        await model.removeKey(.apiKey)
        #expect(box.keys.isEmpty)
        #expect(model.state(.apiKey) == .notSetUp)
    }

    @Test func removingAKeyWinsOverACheckThatIsRunning() async {
        let box = Box(), model = connections(ConnectionMemory(SharedDefaults()), box)
        await model.save(apiKey: "sk-1")
        box.hold = true
        async let test = model.save(apiKey: "sk-2")
        #expect(await TestSetup.until(5) { box.lock.withLock { box.targets.count == 2 } })
        await model.removeKey(.apiKey)
        #expect(await test == .stopped)
        #expect(box.keys.isEmpty)
        #expect(model.outcomes[.apiKey] == nil)
    }

    @Test func aKeyThatCouldNotBeRemovedIsSaid() async {
        let box = Box(), model = connections(ConnectionMemory(SharedDefaults()), box)
        await model.save(apiKey: "sk-1")
        box.keychainWorks = false
        await model.removeKey(.apiKey)
        #expect(model.outcomes[.apiKey] == .notRemoved)
        #expect(model.state(.apiKey) == .connected)
    }

    @Test func checkingThisMacAlsoChecksTheShellSetupInUse() async {
        let box = Box(), memory = ConnectionMemory(SharedDefaults()), model = connections(memory, box)
        _ = memory.settle(.terminalSetup)
        await model.checkThisMac()
        #expect(model.results[.terminalSetup]?.ready == true)
    }

    /// The badge can say "Not signed in" while the task failed because Claude Code is too old.
    @Test func aButtonInChatDoesWhatItSaysAndTheConnectionIsCheckedAfterwards() async {
        let box = Box(), memory = ConnectionMemory(SharedDefaults()), model = connections(memory, box)
        memory.save(Detection(provider: .claude, problem: .signedOut), for: .apiKey)
        #expect(await TestSetup.until(5) { model.fixTitle(.apiKey) == "Sign in" })
        var updated = false
        model.fix(.apiKey, "Update") { updated = true }
        #expect(updated)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(await TestSetup.until(5) { model.results[.apiKey]?.ready == true })
    }
}

struct RememberedFailureTests {
    @Test func aRefusedKeyIsRememberedAsThat() {
        let ready = Detection(provider: .claude, path: "/bin/claude", checkedAt: Date(timeIntervalSince1970: 5))
        func state(_ failure: String, profile: Bool = false) -> ConnectionState? {
            var last = ready
            guard Providers.remember(failure, in: &last, profile: profile) else { return nil }
            #expect(last.checkedAt != ready.checkedAt)
            #expect(!last.message.contains("custom server"))
            return ConnectionState(last)
        }
        #expect(state(FriendlyError.known("401 invalid api key", for: .apiKey) ?? "") == .keyRejected)
        #expect(state(FriendlyError.known("401", for: .bedrock) ?? "") == .keyRejected)
        #expect(state(FriendlyError.known("401", for: .bedrock) ?? "", profile: true) == .signInNeeded)
        #expect(state(FriendlyError.signedOut) == .signInNeeded)
        #expect(state(FriendlyError.update) == .updateNeeded)
        #expect(state(FriendlyError.offline) == nil)
    }

    /// Checking a profile costs money, so its problem is kept, but only what is about the profile.
    @Test func onlyAProfilesOwnProblemIsKeptWithoutAPaidTest() {
        func kept(_ outcome: KeyCheck.Outcome) -> Detection.Problem? {
            var last = Detection(provider: .claude), found = Detection(provider: .claude, path: "/bin/claude", version: "3")
            Providers.note(outcome, in: &last)
            Providers.keepProfileProblem(of: last, in: &found)
            return found.problem
        }
        #expect(kept(.awsSignedOut) == .notSetUp)
        #expect(kept(.offline) == nil)
        var found = Detection(provider: .claude, path: "/bin/claude", version: "3")
        Providers.keepProfileProblem(of: Detection(provider: .claude, version: "1", problem: .outdated), in: &found)
        #expect(found.ready)
    }
}
