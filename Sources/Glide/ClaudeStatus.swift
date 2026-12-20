import AppKit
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

    /// Another AI chosen in Settings > AI, or picked by Automatic because Claude isn't ready: Claude's state doesn't matter then.
    static func otherProvider(_ status: ClaudeStatus, provider: String = Prefs.provider, lastChoice: Provider? = Providers.lastChoice) -> Provider? {
        switch provider {
        case "antigravity": return .antigravity
        case "custom": return .custom
        case "codex": return .codex
        case "auto" where status != .ready && status != .checking && lastChoice == .antigravity: return .antigravity
        default: return nil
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

/// Opens Terminal with claude already running, so nobody has to type a command.
enum ClaudeTerminal {
    static func openDownloadPage() {
        if let page = URL(string: "https://claude.com/claude-code") { NSWorkspace.shared.open(page) }
    }

    /// `[]` signs in, `["update"]` updates. A .command file opens in Terminal without Apple Events permission.
    static func run(_ arguments: [String]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let claude = Providers.find("claude") ?? "claude"
            let line = ([claude] + arguments).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
            let file = Journal.home.appendingPathComponent(arguments.isEmpty ? "sign-in.command" : "update-claude.command")
            do {
                try FileManager.default.createDirectory(at: Journal.home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try "#!/bin/sh\nclear\n\(line)\n".write(to: file, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            } catch {
                VoiceLog.add("Could not write \(file.lastPathComponent): \(error.localizedDescription)")
                return
            }
            DispatchQueue.main.async { NSWorkspace.shared.open(file) }
        }
    }
}

struct ClaudeStatusRow: View {
    @State private var status = ClaudeStatus.checking

    private var advice: String {
        switch status {
        case .checking, .ready: return "So Glide can think, using your Claude account"
        case .missing: return "Install Claude Code. It's free; you sign in with your Claude account."
        case .signedOut: return "Sign in opens Terminal. Follow the steps there, then come back."
        case .unknown: return "Glide couldn't check Claude. It tries again by itself."
        case .outdated: return "Update now opens Terminal and updates it."
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .foregroundStyle(.teal)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.teal.opacity(0.14)))
            if let other = ClaudeStatus.otherProvider(status) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(other == .custom ? "Custom endpoint" : other.name)
                    Text("Glide thinks with this AI, as set in Settings > AI.").font(.caption).foregroundStyle(.secondary)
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
                case .missing: Button("Open download page", action: ClaudeTerminal.openDownloadPage)
                case .signedOut: Button("Sign in") { ClaudeTerminal.run([]) }
                case .unknown: Label("Couldn't check", systemImage: "questionmark.circle.fill").foregroundStyle(.orange)
                case .outdated: Button("Update now") { ClaudeTerminal.run(["update"]) }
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
