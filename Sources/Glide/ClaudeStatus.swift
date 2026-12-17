import SwiftUI

enum ClaudeStatus: Equatable {
    case checking, ready, signedOut, missing, unknown, outdated

    /// Only `loggedIn` is read; the rest of the reply is account details.
    static func parse(_ output: Data) -> ClaudeStatus {
        struct Reply: Decodable { let loggedIn: Bool }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: output) else { return .unknown }
        return reply.loggedIn ? .ready : .signedOut
    }

    static func check() async -> ClaudeStatus {
        await withCheckedContinuation { c in
            DispatchQueue.global().async { c.resume(returning: run()) }
        }
    }

    private static func run() -> ClaudeStatus {
        guard let claude = Providers.find("claude") else { return .missing }
        if let version = output(claude, ["--version"]),
           HealthCheck.versionAtLeast(String(decoding: version, as: UTF8.self), HealthCheck.minimumClaude) == false {
            return .outdated
        }
        // Signed out exits with 1 but still prints the JSON, so the exit code is not checked.
        guard let data = output(claude, ["auth", "status"]) else { return .unknown }
        return parse(data)
    }

    private static func output(_ claude: String, _ arguments: [String]) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = arguments
        p.environment = Providers.environment(for: claude)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        return Providers.output(of: p, out, within: 10)
    }
}

struct ClaudeStatusRow: View {
    @State private var status = ClaudeStatus.checking

    private var advice: String {
        switch status {
        case .checking, .ready: return "So Glide can think, using your Claude account"
        case .missing: return "Install Claude Code from claude.com/claude-code, then sign in."
        case .signedOut: return "Open the Terminal app, type claude, and sign in."
        case .unknown: return "Open the Terminal app, type claude, and check that it starts."
        case .outdated: return "Open the Terminal app and run: claude update"
        }
    }

    /// Another AI chosen in Settings > Brain, or picked by Automatic because Claude isn't ready: Claude's state doesn't matter then.
    private var otherProvider: Provider? {
        switch Prefs.provider {
        case "antigravity": return .antigravity
        case "custom": return .custom
        case "auto" where status != .ready && status != .checking && Providers.lastChoice == .antigravity: return .antigravity
        default: return nil
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .foregroundStyle(.teal)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.teal.opacity(0.14)))
            if let other = otherProvider {
                VStack(alignment: .leading, spacing: 1) {
                    Text(other == .custom ? "Custom endpoint" : other.name)
                    Text("Glide thinks with this AI, as set in Settings > Brain.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Claude Code")
                    Text(advice).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                switch status {
                case .checking: Text("Checking…").foregroundStyle(.secondary)
                case .ready: Label("Signed in", systemImage: "checkmark.circle.fill").foregroundStyle(.teal)
                case .missing: Label("Not installed", systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
                case .signedOut: Label("Not signed in", systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
                case .unknown: Label("Couldn't check", systemImage: "questionmark.circle.fill").foregroundStyle(.orange)
                case .outdated: Label("Update needed", systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
                }
            }
        }
        .frame(height: 50)
        .task {
            // Keeps looking until it is fine, so the row updates while the user installs or signs in.
            while !Task.isCancelled {
                status = await ClaudeStatus.check()
                if status == .ready { return }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }
}
