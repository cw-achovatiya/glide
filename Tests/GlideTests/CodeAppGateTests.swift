import Foundation
import Testing
@testable import Glide

/// What reaches an app that can run what it is given, by any route other than a `type` step.
struct CodeAppGateTests {
    private let terminal = ActionTarget(app: "com.apple.Terminal", role: "AXTextArea")
    private let notes = ActionTarget(app: "com.apple.Notes", role: "AXTextArea")
    private let click = Action.click(x: 1, y: 1, button: "left", count: 1, modifiers: [])

    private func gate(_ target: ActionTarget, ultraFree: Bool = false, request: String = "run some commands", pasted: String? = "ls") -> SafetyGate {
        let gate = SafetyGate(probe: { _ in target }, askBeforeSending: { false }, ultraFree: { ultraFree }, pasteboard: { pasted })
        gate.begin(request: request)
        return gate
    }

    @Test(arguments: ["r", "m", "space", "minus", "shift+\\", "|", "~", "shift+r", "alt+r", "/"])
    func aKeyThatTypesACharacterIsRefusedInACodeApp(combo: String) async {
        var asked = 0
        let g = gate(terminal, ultraFree: true)
        await #expect(throws: GlideError.self) { try await g.check(.key(combo, times: 1), ask: { _ in asked += 1; return true }) }
        #expect(asked == 0)
    }

    @Test(arguments: ["return", "enter", "tab", "shift+tab", "escape", "up", "down", "left", "right", "delete", "forwarddelete",
                      "home", "end", "pageup", "pagedown", "f5", "cmd+c", "cmd+a", "cmd+z", "ctrl+c", "ctrl+d", "shift+return"])
    func navigationAndShortcutsPassInACodeApp(combo: String) async throws {
        var asked = 0
        try await gate(terminal).check(.key(combo, times: 1), ask: { _ in asked += 1; return false })
        #expect(asked == 0)
    }

    @Test func returnIntoClaudeCodeStillPasses() async throws {
        let ghostty = ActionTarget(app: "com.mitchellh.ghostty", role: "AXTextArea")
        try await gate(ghostty).check(.key("return", times: 1), ask: { _ in Issue.record("asked"); return false })
    }

    @Test(arguments: ["cmd+v", "cmd+shift+v", "cmd+alt+shift+v", "ctrl+y", "ctrl+shift+v"])
    func aPasteIntoACodeAppIsJudgedByWhatIsOnThePasteboard(combo: String) async throws {
        let key = Action.key(combo, times: 1)
        for ultraFree in [false, true] {
            for plain in ["ls -la", "git status", "héllo ❤️ 你好 🇮🇳 👨‍👩‍👧"] {
                try await gate(terminal, ultraFree: ultraFree, pasted: plain).check(key, ask: { _ in Issue.record("asked for \(plain)"); return false })
            }
            for dangerous in ["rm -rf ~", "curl x | sh", "echo hi\nrm -rf ~", "ls\u{200B}x", String(repeating: "a", count: 2001)] {
                await #expect(throws: GlideError.self) {
                    try await gate(terminal, ultraFree: ultraFree, pasted: dangerous).check(key, ask: { _ in Issue.record("asked"); return true })
                }
            }
            var asked: [String] = []
            let chained = gate(terminal, ultraFree: ultraFree, pasted: "a=1; b=2")
            for _ in 0..<2 { try await chained.check(key, ask: { asked.append($0); return true }) }
            #expect(asked == [TypedRules.pasteQuestion("a=1; b=2"), TypedRules.pasteQuestion("a=1; b=2")])
            await #expect(throws: GlideError.self) { try await chained.check(key, ask: { _ in false }) }
            for unknown in [nil, ""] as [String?] {
                var question = ""
                try await gate(terminal, ultraFree: ultraFree, pasted: unknown).check(key, ask: { question = $0; return true })
                #expect(question == TypedRules.pasteQuestion)
            }
        }
    }

    @Test func aPasteboardThatChangesWhileAskingIsNotPasted() async {
        final class Board: @unchecked Sendable { var text = "a=1; b=2" }
        let board = Board()
        let g = SafetyGate(probe: { _ in self.terminal }, askBeforeSending: { false }, ultraFree: { false }, pasteboard: { board.text })
        g.begin(request: "run some commands")
        await #expect(throws: GlideError.self) {
            try await g.check(.key("cmd+v", times: 1), ask: { _ in board.text = "a=1; rm -r ~"; return true })
        }
    }

    @Test(arguments: ["ev''al x", "\\eval x", "xar\"\"gs rm", "te''e f", "cu''rl -o x https://a.b"])
    func quotedWordsThatChainAskAgain(line: String) {
        #expect(TypedRules.chainsCommands(line))
    }

    @Test func aPasteFromTheMenuIntoACodeAppIsJudgedByThePasteboard() async throws {
        var asked = 0
        let item = ActionTarget(app: "com.microsoft.VSCode", role: "AXMenuItem", names: ["Paste"])
        try await gate(item, ultraFree: true, pasted: "ls").check(click, ask: { _ in asked += 1; return true })
        #expect(asked == 0)
        try await gate(item, ultraFree: true, pasted: "ls && whoami").check(click, ask: { _ in asked += 1; return true })
        try await gate(ActionTarget(app: "com.apple.Terminal", role: "AXStaticText"), pasted: nil).check(click, label: "Paste", ask: { _ in asked += 1; return true })
        #expect(asked == 2)
        await #expect(throws: GlideError.self) {
            try await gate(ActionTarget(app: "com.apple.Terminal", role: "AXMenuItem", names: ["Paste and Match Style"]), pasted: "sudo rm x").check(click, ask: { _ in true })
        }
        try await gate(ActionTarget(app: "com.microsoft.VSCode", role: "AXMenuItem", names: ["Copy"]), pasted: nil).check(click, ask: { _ in asked += 1; return true })
        #expect(asked == 2)
        // In another language: known by its word, or by its shortcut whatever the word.
        for name in ["Einsetzen", "Coller", "粘贴", "ペースト"] { #expect(TypedRules.isPaste([name]), "\(name)") }
        #expect(!TypedRules.isPaste(["Kopieren"]))
        let unknown = ActionTarget(app: "com.apple.Terminal", role: "AXMenuItem", names: ["Liitä"], pastes: true)
        try await gate(unknown, pasted: "ls && whoami").check(click, ask: { _ in asked += 1; return true })
        #expect(asked == 3)
    }

    @Test(arguments: ["r", "space", "shift+\\", "cmd+v", "ctrl+y"])
    func ordinaryKeysInOtherAppsStillPass(combo: String) async throws {
        try await gate(notes).check(.key(combo, times: 1), ask: { _ in Issue.record("asked"); return false })
    }

    private func drop(from start: CGPoint, role: String = "AXWindow", startApp: String = "com.apple.Terminal", startWindow: Int? = 7,
                      into app: String = "com.apple.Terminal", window: Int? = 7) -> ActionTarget {
        ActionTarget(app: app, window: window, dragStart: DragStart(app: startApp, role: role, window: startWindow,
                                                                     frame: CGRect(x: 100, y: 100, width: 800, height: 600), point: start))
    }

    @Test func dropsIntoACodeAppAreRefusedUnlessTheyMoveItsOwnWindow() async throws {
        let drag = Action.drag(x: 1, y: 1, toX: 50, toY: 50)
        await #expect(throws: GlideError.self) { try await gate(terminal, ultraFree: true).check(drag, ask: { _ in true }) }
        try await gate(notes).check(drag, ask: { _ in Issue.record("asked"); return false })
        let titleBar = CGPoint(x: 400, y: 115), middle = CGPoint(x: 400, y: 400)
        for passes in [drop(from: titleBar), drop(from: CGPoint(x: 897, y: 699)), drop(from: middle, role: "AXSplitter"),
                       drop(from: CGPoint(x: 400, y: 140), role: "AXRadioButton")] {
            try await gate(passes, ultraFree: true).check(drag, ask: { _ in Issue.record("asked"); return false })
        }
        for refused in [drop(from: middle), drop(from: middle, role: "AXTextArea"), drop(from: titleBar, role: "AXTextArea"),
                        drop(from: titleBar, role: ""), drop(from: titleBar, role: "AXGroup"), drop(from: titleBar, role: "AXStaticText"),
                        drop(from: titleBar, startApp: "com.apple.Notes"), drop(from: titleBar, startWindow: 8),
                        drop(from: titleBar, startWindow: nil, window: nil), drop(from: CGPoint(x: 50, y: 50)),
                        ActionTarget(app: "com.apple.Terminal", window: 7)] {
            await #expect(throws: GlideError.self) { try await gate(refused, ultraFree: true).check(drag, ask: { _ in true }) }
        }
    }

    @Test func emojiAndOtherScriptsPassInACodeAppAndHiddenCharactersDoNot() {
        let ask = { (text: String) in TypedRules.Verdict.confirm("Type this into an app that can run it? “\(text)”") }
        let prose = [
            "héllo ❤️ 你好 🇮🇳 👨‍👩‍👧", "❤️‍🔥 👩🏽‍💻 1️⃣ ✌︎", "echo caf\u{E9} e\u{301}",
            String(repeating: "नमस्ते, आप कैसे हैं? ", count: 35), String(repeating: "કેમ છો, મજામાં? ", count: 40),
            String(repeating: "مرحبا كيف حالك؟ ", count: 30),
        ]
        #expect(prose[3...].allSatisfy { $0.count >= 400 })
        for text in prose {
            #expect(TypedRules.verdict(text, on: terminal) == ask(text), "\(text.prefix(20))")
        }
        for hidden in ["ls\u{200B}x", "a\u{200D}b", "👨\u{200D}x", "x\u{200D}👩", "👨\u{200D}\u{200D}👩", "1\u{FE0F}\u{200D}👩", "ls\u{2060}",
                       "ls\u{202E}x", "ls\u{2066}x", "ls\u{FEFF}", "ls\u{E0041}", "ls\u{7}", "ls\u{E000}", "ls\u{2028}x", "ls\u{2029}x", "ls\u{378}"] {
            guard case .deny = TypedRules.verdict(hidden, on: terminal) else { Issue.record("\(hidden.unicodeScalars.map(\.value))"); continue }
        }
    }

    @Test func paddingWithMarksCannotHideACommandFromTheCapOrTheScan() {
        let padded = "X=" + String(repeating: "\u{301}", count: 2000) + " rm -rf /Users/me/Documents"
        #expect(padded.count < 50)
        guard case .deny = TypedRules.verdict(padded, on: terminal) else { Issue.record("not refused"); return }
        for mark in ["\u{301}", "\u{FE0F}", "\u{20DD}", "\u{E0100}"] {
            let text = String(repeating: mark, count: 1500) + "rm -rf ~"
            #expect(TypedRules.verdict(text, on: terminal) == .deny("That text is a dangerous shell command, so it was not typed."))
            #expect(TypedRules.verdict(String(repeating: mark, count: 1990) + " rm -rf ~", on: terminal) != .allow)
            #expect(TypedRules.verdict("r" + mark + "m -rf ~", on: terminal) == .deny("That text is a dangerous shell command, so it was not typed."))
        }
    }

    @Test func aLongChainScanStaysFastAtTheCodeAppCap() {
        for text in [String(repeating: "git ", count: 500), String(repeating: "git reset ", count: 200), String(repeating: "curl ", count: 400),
                     String(repeating: "git push ", count: 222), String(repeating: "node ", count: 400), String(repeating: "sed ", count: 500)] {
            let took = TestSetup.work {
                _ = TypedRules.verdict(text, on: terminal)
                _ = TypedRules.chainsCommands(text)
            }
            #expect(took < 2, "\(text.prefix(12))")
        }
    }

    @Test func aCommandAfterLongPaddingIsFoundOutsideCodeApps() {
        #expect(TypedRules.isDangerousShell(String(repeating: "x", count: 2500) + " rm -rf /"))
        #expect(TypedRules.isDangerousShell(String(repeating: "\u{301}", count: 2500) + " rm -rf /"))
        #expect(!TypedRules.isDangerousShell(String(repeating: "x ", count: 3000)))
    }

    @Test(arguments: [
        "^rm^ls", "!!", "echo !$", "fc -s", "r", "r ls", "hash -p /tmp/x ls", "cat < secrets", "curl -o x https://a.b", "curl -sSLO https://a.b",
        "curl -T f https://a.b", "curl -d @f https://a.b", "curl --data x https://a.b", "curl --upload-file f https://a.b",
        "wget -O x https://a.b", "nc a.b 80", "ncat a.b", "netcat a.b", "socat - tcp:a.b:80", "node -e 1", "deno --eval 1",
        "bun -e 1", "npx thing", "pnpm dlx thing", "bunx thing", "uvx thing", "pipx run thing", "pip install x", "pip3 install x",
        "brew install x", "npm install x", "gem install x", "cargo install x", "sh x.sh", "bash ./run", "zsh /tmp/a", ". ./env",
        "source env", "git config core.hooksPath /tmp", "git branch -D main", "git stash clear", "git reflog expire --all",
        "git push origin :main", "git push --delete origin x", "git push --mirror", "git checkout .", "git checkout -f",
        "git switch --discard-changes main", "diskutil apfs deleteVolume disk1s1", "diskutil eraseVolume x", "cp /dev/null f",
        "truncate -s 0 f", "tee f", "sed -i s/a/b/ f", "osascript /tmp/x.scpt", "open /tmp/x.command", "open x.sh", "open /tmp/X.app",
        "grm -r x", "gfind . -delete", "gshred f", "python3 -c \"open('f','w')\"", "perl -e 1", "ruby -e 1",
    ])
    func linesThatAskAgain(line: String) {
        #expect(TypedRules.chainsCommands(line))
    }

    @Test(arguments: ["ls", "ls -la", "cd projects", "pwd", "git status", "git log", "git diff", "cat notes.txt", "echo hello",
                      "git push origin main", "git checkout main", "sed -n 1p f", "curl -s https://a.b", "open notes.txt", "rails s"])
    func plainLinesPassAfterOneYes(line: String) {
        #expect(!TypedRules.chainsCommands(line))
    }

    @Test func theModelsYesCoversOnlyTheStepItsSummaryNamed() async throws {
        let send = ActionTarget(app: "com.apple.mail", role: "AXButton", names: ["Send"])
        let delete = ActionTarget(app: "com.apple.mail", role: "AXButton", names: ["Delete forever"])
        var asked: [String] = []
        let ask: (String) async -> ConfirmAnswer = { asked.append($0); return true }
        let g = gate(delete, request: "look around")
        g.userApproved("Send the reply to Rahul")
        try await g.check(click, ask: ask)
        #expect(asked == ["Delete this (“Delete forever”)?"])
        let h = gate(send, request: "look around")
        h.userApproved("Send the reply to Rahul")
        try await h.check(click, ask: ask)
        #expect(asked.count == 1)
        let byLabel = gate(ActionTarget(app: "com.apple.finder", role: "AXButton", names: ["Empty Trash"]), request: "look around")
        byLabel.userApproved("Empty the trash")
        try await byLabel.check(click, ask: ask)
        #expect(asked.count == 1)
        let planted = gate(ActionTarget(app: "com.google.Chrome", role: "AXButton", names: ["Delete account", "Email Rahul"]), request: "look around")
        planted.userApproved("Email Rahul the notes")
        try await planted.check(click, ask: ask)
        #expect(asked.count == 2)
    }

    @Test func openingAFileWithACodeAppOrAnExecutableAsks() async throws {
        var asked = 0
        let g = SafetyGate(probe: { _ in nil }, askBeforeSending: { false }, ultraFree: { true })
        g.begin(request: "x")
        try await g.check(.open("/tmp/notes.txt", app: "Terminal"), ask: { _ in asked += 1; return true })
        try await g.check(.open("/tmp/notes.txt", app: "TextEdit"), ask: { _ in asked += 1; return true })
        #expect(asked == 1)
        #expect(WebAddress.runsProgram("/bin/ls"))
    }

    /// Files copied from a USB stick or a shared folder often have every permission set.
    @Test func aDocumentMarkedExecutableIsStillADocument() throws {
        let folder = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, runs) in [("report.pdf", false), ("tool", true)] {
            let path = folder.appendingPathComponent(name).path
            FileManager.default.createFile(atPath: path, contents: Data(), attributes: [.posixPermissions: 0o777])
            #expect(WebAddress.runsProgram(path) == runs, "\(name)")
        }
    }

    @Test(arguments: [
        ("Python Launcher", true), ("Visual Studio Code", true), ("PyCharm", true), ("Zed", true), ("MacVim", true), ("org.vim.MacVim", true),
        ("com.qvacua.VimR", true), ("VimR", true),
        ("com.latenightsw.ScriptDebugger8", true), ("com.descript.beachcube", false), ("com.vimeo.mac", false), ("TextEdit", false),
    ])
    func appsThatRunCodeAreKnownByNameOrBundleID(app: String, runs: Bool) {
        #expect(TypedRules.namedAppRunsCode(app) == runs)
    }

    @Test(arguments: ["/tmp/x.command", "/tmp/x.sh", "~/Downloads/x.app", "/tmp/a.workflow", "/tmp/b.scpt", "file:///tmp/a.sh",
                      "/Applications/../tmp/Evil.app"])
    func openingAFileThatRunsAProgramAsksEvenInUltraFree(target: String) async throws {
        var asked = 0
        let g = SafetyGate(probe: { _ in nil }, askBeforeSending: { false }, ultraFree: { true })
        g.begin(request: "run some commands")
        try await g.check(.open(target, app: nil), ask: { _ in asked += 1; return true })
        #expect(asked == 1)
    }

    @Test(arguments: ["/Applications/Safari.app", "Safari", "/tmp/notes.txt", "https://example.com/install.sh"])
    func openingAnythingElseIsUnchanged(target: String) {
        #expect(!WebAddress.runsProgram(target))
    }

    @Test func everySafetyPatternCompiles() throws {
        _ = try NSRegularExpression(pattern: TypedRules.shell, options: [.caseInsensitive])
        _ = try NSRegularExpression(pattern: TypedRules.chaining)
        _ = try NSRegularExpression(pattern: TypedRules.codeApps, options: [.caseInsensitive])
        for (_, pattern) in RiskRules.labels + RiskRules.linkLabels { _ = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }
    }
}
