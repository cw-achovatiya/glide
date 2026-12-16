import SwiftUI

enum ClaudeStatus: Equatable {
    case checking, ready, signedOut, missing, unknown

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
        guard let claude = Agent.findClaude() else { return .missing }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = ["auth", "status"]
        let parent = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        for key in ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "CLAUDE_CONFIG_DIR"] { env[key] = parent[key] }
        env["PATH"] = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return .unknown }
        let timeout = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        defer { timeout.cancel() }
        // Signed out exits with 1 but still prints the JSON, so the exit code is not checked.
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return parse(data)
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
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .foregroundStyle(.teal)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.teal.opacity(0.14)))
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
