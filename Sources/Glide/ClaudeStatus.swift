import AppKit

enum ClaudeStatus: Equatable {
    case ready, signedOut, unknown

    /// Only `loggedIn` is read; the rest of the reply is account details.
    static func parse(_ output: Data) -> ClaudeStatus {
        guard let loggedIn = Providers.object(in: output)?["loggedIn"] as? Bool else { return .unknown }
        return loggedIn ? .ready : .signedOut
    }

    /// Which account pays, and the variable an API key came from. An exported key beats the user's Claude plan.
    static func account(_ output: Data) -> (name: String?, keySource: String?) {
        let reply = Providers.object(in: output) ?? [:]
        switch reply["apiProvider"] as? String {
        case "bedrock": return ("Amazon Bedrock", nil)
        case "vertex": return ("Google Vertex", nil)
        case "foundry": return ("Microsoft Foundry", nil)
        default: break
        }
        if let source = reply["apiKeySource"] as? String, !source.isEmpty, source != "none" {
            return ("an API key (\(source)), charged per use", source)
        }
        return (reply["authMethod"] as? String == "claude.ai" ? "your Claude plan" : nil, nil)
    }
}

/// Opens Terminal with claude already running, so nobody has to type a command.
enum ClaudeTerminal {
    static func openDownloadPage() {
        if let page = URL(string: "https://claude.com/claude-code") { NSWorkspace.shared.open(page) }
    }

    static func openAntigravityPage() {
        if let page = URL(string: "https://antigravity.google/download") { NSWorkspace.shared.open(page) }
    }

    /// `[]` signs in, `["update"]` updates.
    static func run(_ arguments: [String]) {
        arguments.isEmpty ? open("claude", ["auth", "login"], file: "sign-in.command") : open("claude", arguments, file: "update-claude.command")
    }

    static func script(_ command: String, _ arguments: [String]) -> String {
        func quoted(_ words: [String]) -> String {
            words.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        }
        guard arguments == ["update"] else {
            return "#!/bin/sh\nclear\n\(quoted([command] + arguments)) && printf '\\nDone. You can go back to Glide.\\n'"
                + " || printf '\\nThat did not finish. Close this window, go back to Glide and press the button again.\\n'\n"
        }
        // A copy from Homebrew or one IT looks after only prints what to do instead, and can still end as if it had worked.
        return """
        #!/bin/sh
        clear
        \(quoted([command] + arguments))
        have=$(\(quoted([command, "--version"])) 2>/dev/null | awk '{ print $1; exit }')
        if awk -v have="$have" -v need='\(HealthCheck.minimumClaude)' 'BEGIN {
          split(have, h, "."); split(need, n, ".")
          for (i = 1; i <= 3; i++) if (h[i] + 0 != n[i] + 0) exit !(h[i] + 0 > n[i] + 0)
          exit 0
        }'; then
          printf '\\nDone. Claude Code is version %s. You can go back to Glide.\\n' "$have"
        else
          printf '\\nClaude Code was not updated (version %s). Glide needs \(HealthCheck.minimumClaude) or newer.\\n' "${have:-unknown}"
          printf 'If there are steps above, follow them. Otherwise download it again from claude.com/claude-code\\n'
        fi

        """
    }

    /// Runs a command in a Terminal window. A .command file opens there without Apple Events permission.
    static func open(_ command: String, _ arguments: [String], file name: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let script = script(Providers.find(command) ?? command, arguments)
            let file = Journal.home.appendingPathComponent(name)
            do {
                try FileManager.default.createDirectory(at: Journal.home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try script.write(to: file, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            } catch {
                VoiceLog.add("Could not write \(file.lastPathComponent): \(error.localizedDescription)")
                DispatchQueue.main.async { sayItDidNotOpen(command, arguments) }
                return
            }
            DispatchQueue.main.async {
                if !NSWorkspace.shared.open(file) { sayItDidNotOpen(command, arguments) }
            }
        }
    }

    @MainActor private static func sayItDidNotOpen(_ command: String, _ arguments: [String]) {
        let line = ([command] + arguments).joined(separator: " ")
        let alert = NSAlert()
        alert.messageText = "Glide couldn't open Terminal"
        alert.informativeText = "Open the Terminal app yourself, paste this and press Return:\n\n\(line)"
        alert.addButton(withTitle: "Copy command")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line, forType: .string)
    }
}
