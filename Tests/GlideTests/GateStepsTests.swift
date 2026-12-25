import CoreGraphics
import Foundation
import Testing
@testable import Glide

private func click(x: Double = 10) -> Action { .click(x: x, y: 10, button: "left", count: 1, modifiers: []) }
private func key(_ combo: String, times: Int = 1) -> Action { .key(combo, times: times) }

/// What the gate remembers from one step to the next, and the steps it leaves to the user.
struct GateStepsTests {
    private final class Screen {
        var target: ActionTarget?
        var asked: [String] = []
        var answer = ConfirmAnswer.yes
        var frames: [CGRect?] = []
        init(_ target: ActionTarget?) { self.target = target }
        func ask(_ question: String) async -> ConfirmAnswer {
            asked.append(question)
            frames.append(SafetyGate.askingAbout)
            return answer
        }
    }

    private func gate(_ screen: Screen, ultraFree: Bool = false, unrestricted: Bool = false, request: String = "look around",
                      pasted: String? = nil, secureInput: Bool = false, systemPrompt: Bool = false) -> SafetyGate {
        let gate = SafetyGate(probe: { _ in screen.target }, askBeforeSending: { false }, ultraFree: { ultraFree }, unrestricted: { unrestricted },
                              pasteboard: { pasted }, secureInput: { secureInput }, systemPrompt: { systemPrompt })
        gate.begin(request: request)
        return gate
    }

    private func refused(_ gate: SafetyGate, _ action: Action, _ screen: Screen, userAsked: Bool = false) async -> String? {
        do {
            try await gate.check(action, userAsked: userAsked, ask: screen.ask)
            return nil
        } catch { return (error as? GlideError)?.message ?? "\(error)" }
    }

    // MARK: Dialogs

    private func button(_ name: String, in dialog: String) -> ActionTarget {
        ActionTarget(app: "com.example.docs", role: "AXButton", names: [name], dialog: dialog)
    }

    @Test(arguments: [
        ("OK", "Delete Report 12? This cannot be undone.", Risk.delete), ("Yes", "This can\u{2019}t be undone.", .delete),
        ("Remove", "Report 12 will be deleted from all your devices.", .delete), ("Continue", "You will be charged $12.99 today.", .pay),
        ("Confirm", "Do you want to send this to 40 people?", .send), ("Yes, go ahead", "Publish this page?", .post),
        ("Aceptar", "¿Eliminar el informe?", .delete), ("Oui", "Voulez-vous supprimer ce fichier ?", .delete), ("Ja", "Möchten Sie „Bericht“ wirklich löschen?", .delete),
        ("OK", "Der Bericht wird endgültig entfernt.", .delete), ("Conferma", "Vuoi eliminare il file?", .delete), ("Sim", "Deseja excluir o arquivo?", .delete),
        ("确定", "确定要删除此文件吗", .delete), ("はい", "このファイルを削除しますか", .delete), ("확인", "파일을 삭제하시겠습니까?", .delete),
        ("نعم", "هل تريد حذف الملف؟", .delete), ("Да", "Удалить файл?", .delete), ("हाँ", "फ़ाइल हटाना चाहते हैं?", .delete), ("Evet", "Dosyayı silmek istiyor musunuz?", .delete),
        ("Doorgaan", "Wil je dit bestand verwijderen?", .delete), ("Tak", "Czy chcesz usunąć plik?", .delete), ("Lanjutkan", "Hapus file ini?", .delete),
        ("Weiter", "Möchten Sie jetzt 12 € bezahlen?", .pay), ("Continuer", "Voulez-vous envoyer ce message ?", .send), ("Bestätigen", "Beitrag veröffentlichen?", .post),
    ])
    func aButtonThatOnlySaysYesIsJudgedByItsDialog(name: String, dialog: String, risk: Risk) {
        #expect(RiskRules.risk(of: click(), on: button(name, in: dialog)) == risk)
        let byReturn = ActionTarget(app: "com.example.docs", role: "AXTextField", defaultButton: name, dialog: dialog)
        #expect(RiskRules.risk(of: key("return"), on: byReturn) == risk)
    }

    @Test(arguments: [
        ("Cancel", "Delete Report 12? This cannot be undone."), ("Keep", "Delete Report 12?"), ("Close", "This cannot be undone."),
        ("OK", "Your report is ready."), ("Continue", "Glide wants to use your calendar"), ("OK", ""),
        ("OK", "General Keep messages for one year Delete old attachments"), ("OK", "Recently deleted items are kept for 30 days."),
        ("OK", "This app is free of charge. Payment settings are in your account."), ("Continue", "The invitation was sent."),
        ("Abbrechen", "Möchten Sie „Bericht“ wirklich löschen?"), ("Weiter", "Die Route wird berechnet."), ("OK", "Mensajes eliminados recientemente"),
        ("确定", "已删除的项目保留30天"), ("OK", "最近削除した項目は30日間保存されます。"),
    ])
    func otherButtonsAndPlainDialogsDoNotAsk(name: String, dialog: String) {
        #expect(RiskRules.risk(of: click(), on: button(name, in: dialog)) == nil)
    }

    @Test func theQuestionQuotesTheDialogAndPointsAtTheButton() async throws {
        let screen = Screen(button("OK", in: "Delete Report 12?"))
        screen.target?.frame.rect = CGRect(x: 5, y: 6, width: 70, height: 20)
        let gate = gate(screen)
        try await gate.check(click(), ask: { question in
            // The window moved a little while the user was reading; it is still the same button.
            screen.target?.frame.rect = CGRect(x: 9, y: 6, width: 70, height: 20)
            return await screen.ask(question)
        })
        #expect(screen.asked == ["Delete this (“OK”)? The box says: “Delete Report 12?”"])
        #expect(screen.frames == [CGRect(x: 5, y: 6, width: 70, height: 20)])
        #expect(SafetyGate.askingAbout == nil)
        await #expect(throws: GlideError.self) {
            try await gate.check(click(), ask: { _ in
                screen.target = self.button("OK", in: "Delete Report 13?")
                return .yes
            })
        }
    }

    // MARK: Keys only the user presses

    @Test(arguments: ["ctrl+cmd+q", "cmd+shift+q", "cmd+option+shift+q", "cmd+option+esc", "fn+cmd+shift+q"])
    func lockLogOutAndForceQuitAreLeftToTheUser(combo: String) async throws {
        let screen = Screen(ActionTarget(app: "com.apple.Notes", role: "AXTextArea"))
        #expect(await refused(gate(screen), key(combo), screen) == TypedRules.sessionRefusal)
        #expect(await refused(gate(screen, unrestricted: true), key(combo), screen) == TypedRules.sessionRefusal)
        #expect(screen.asked.isEmpty)
    }

    @Test(arguments: ["cmd+q", "cmd+w", "escape", "cmd+option+q", "ctrl+q"])
    func ordinaryQuitKeysAreUnchanged(combo: String) async {
        let screen = Screen(ActionTarget(app: "com.apple.Notes", role: "AXTextArea"))
        #expect(await refused(gate(screen), key(combo), screen) == nil)
        #expect(screen.asked.isEmpty)
    }

    @Test func commandDeleteAsksForFilesInFinderOnly() {
        let risk = { (app: String, role: String) in RiskRules.risk(of: key("cmd+delete"), on: ActionTarget(app: app, role: role)) }
        #expect(risk("com.apple.finder", "AXOutline") == .delete)
        #expect(risk("com.apple.finder", "AXTextField") == nil)
        #expect(risk("com.apple.TextEdit", "AXTextArea") == nil)
        #expect(FocusProbe.needsFocus(key("cmd+delete")))
        #expect(RiskRules.granted(by: "move the old invoices to the trash", askBeforeSending: false) == [.delete])
        #expect(RiskRules.granted(by: "open the trash", askBeforeSending: false) == [])
    }

    // MARK: Passwords and macOS's own questions

    @Test func nothingTypesIntoAPasswordField() async {
        let screen = Screen(ActionTarget(app: "com.apple.Safari", role: "AXTextField", subrole: "AXSecureTextField"))
        for combo in ["a", "shift+a", "space", "comma", "cmd+v"] {
            #expect(await refused(gate(screen, pasted: "x"), key(combo), screen) == TypedRules.passwordRefusal, "\(combo)")
            #expect(FocusProbe.needsFocus(key(combo)))
        }
        for combo in ["tab", "delete", "return", "cmd+a"] { #expect(await refused(gate(screen), key(combo), screen) == nil, "\(combo)") }
        #expect(await refused(gate(screen), key("a"), screen, userAsked: true) == nil)
        #expect(await refused(gate(screen, unrestricted: true), key("a"), screen) == nil)
    }

    @Test func aFieldThatCannotBeReadIsAPasswordWhenMacOSSaysSo() async {
        let unread = Screen(ActionTarget(app: "com.apple.Safari"))
        #expect(await refused(gate(unread, secureInput: true), .type("hello"), unread) == TypedRules.passwordRefusal)
        #expect(await refused(gate(unread, secureInput: true), key("a"), unread) == TypedRules.passwordRefusal)
        #expect(await refused(gate(unread), .type("hello"), unread) == nil)
        // Another field that was read is not the password field, and Terminal can hold secure input all day.
        for known in [ActionTarget(app: "com.apple.Safari", role: "AXTextField"), ActionTarget(app: "com.apple.Terminal")] {
            let screen = Screen(known)
            #expect(await refused(gate(screen, secureInput: true), .type("hello"), screen) == nil)
        }
    }

    @Test(arguments: ["com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent", "com.apple.UserNotificationCenter"])
    func onlyTheUserAnswersMacOS(app: String) async {
        let screen = Screen(ActionTarget(app: app, role: "AXButton", names: ["Allow"]))
        for action in [click(), key("return"), .type("x")] { #expect(await refused(gate(screen), action, screen) == SystemPrompt.refusal) }
        #expect(screen.asked.isEmpty)
    }

    @Test func aPasswordPromptStopsKeysButNotClicksElsewhere() async {
        let screen = Screen(ActionTarget(app: "com.apple.Notes", role: "AXTextArea"))
        for action in [key("return"), .type("x")] { #expect(await refused(gate(screen, systemPrompt: true), action, screen) == SystemPrompt.refusal) }
        #expect(await refused(gate(screen, systemPrompt: true), click(), screen) == nil)
    }

    @Test func aPromptIsFoundAmongTheWindows() {
        func window(_ pid: pid_t, layer: Int) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
             kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 100, height: 100).dictionaryRepresentation]
        }
        let bundles: [pid_t: String] = [900_001: "com.apple.SecurityAgent", 900_002: "com.apple.UserNotificationCenter", 900_003: "com.apple.Safari"]
        let bundle = { (pid: pid_t) in bundles[pid] }
        let safari = window(900_003, layer: 0), inside = CGPoint(x: 50, y: 50)
        #expect(SystemPrompt.takesKeys(in: [window(900_001, layer: 1000), safari], bundle: bundle))
        #expect(!SystemPrompt.takesKeys(in: [window(900_002, layer: 8), safari], bundle: bundle))
        #expect(!SystemPrompt.takesKeys(in: [safari], bundle: bundle))
        #expect(SystemPrompt.app(at: inside, in: [window(900_002, layer: 8), safari], bundle: bundle) == "com.apple.UserNotificationCenter")
        #expect(SystemPrompt.app(at: CGPoint(x: 500, y: 50), in: [window(900_002, layer: 8), safari], bundle: bundle) == nil)
        #expect(SystemPrompt.app(at: inside, in: [safari, window(900_002, layer: 0)], bundle: bundle) == nil)
    }

    // MARK: What is being sent

    private let field = ActionTarget(app: "com.example.chat", role: "AXTextArea")
    private let send = ActionTarget(app: "com.example.chat", role: "AXButton", names: ["Send"])

    private func type(_ text: String, _ gate: SafetyGate, _ screen: Screen) async throws {
        screen.target = field
        try await gate.check(click(), ask: screen.ask)
        try await gate.check(.type(text), ask: screen.ask)
    }

    @Test func theSendQuestionShowsTheText() async throws {
        let screen = Screen(field)
        let gate = gate(screen)
        try await type("See you\u{202E} at 8", gate, screen)
        screen.target = send
        try await gate.check(click(), ask: screen.ask)
        try await type(String(repeating: "a", count: 700), gate, screen)
        screen.target = send
        try await gate.check(click(), ask: screen.ask)
        #expect(screen.asked == ["Send this (“Send”)? Last typed: “See you‹U+202E› at 8”",
                                 "Send this (“Send”)? Last typed: “\(String(repeating: "a", count: 600))…” (cut)"])
    }

    @Test func theQuestionNamesTheAppInsteadOfRepeatingTheButton() async throws {
        let screen = Screen(send)
        let gate = SafetyGate(probe: { _ in screen.target }, askBeforeSending: { false }, ultraFree: { false }, unrestricted: { false },
                              systemPrompt: { false }, appName: { $0 == "com.example.chat" ? "Chatter" : nil })
        gate.begin(request: "look around")
        try await gate.check(click(), ask: screen.ask)
        screen.target?.names = ["Send to all 40 people"]
        try await gate.check(click(), ask: screen.ask)
        #expect(screen.asked == ["Send this in Chatter?", "Send this in Chatter (“Send to all 40 people”)?"])
    }

    @Test func theDockIsKnownWhateverMacOSCallsIt() {
        let bundle: (pid_t) -> String? = { $0 == 1 ? "com.apple.dock" : "com.example.panel" }
        #expect(PassThroughWindow.isOne(owner: 1, name: "程序坞", bundle: bundle))
        #expect(PassThroughWindow.isOne(owner: nil, name: "Window Server", bundle: bundle))
        #expect(!PassThroughWindow.isOne(owner: 2, name: "Panel", bundle: bundle))
    }

    @Test func textThatMayNotBeTheMessageIsNotQuoted() async throws {
        let plain = "Send this (“Send”)?"
        let changes: [(String, (SafetyGate, Screen) async throws -> Void)] = [
            ("typed in two pieces", { g, s in try await g.check(.type(" and more"), ask: s.ask) }),
            ("edited by a key", { g, s in try await g.check(key("delete"), ask: s.ask) }),
            ("another place clicked", { g, s in try await g.check(click(), ask: s.ask) }),
            ("the step failed", { g, _ in try? await g.acting { throw GlideError("missed") } }),
            ("another app", { _, s in s.target?.app = "com.example.other" }),
        ]
        for (what, change) in changes {
            let screen = Screen(field)
            let gate = gate(screen)
            try await type("hello", gate, screen)
            screen.target = send
            screen.target?.role = "AXGroup"
            try await change(gate, screen)
            screen.target?.role = "AXButton"
            try await gate.check(click(), ask: screen.ask)
            #expect(screen.asked == [plain], "\(what)")
        }
    }

    @Test func theSameTextIsNotSentTwiceWithoutAsking() async throws {
        let screen = Screen(field)
        let gate = gate(screen, ultraFree: true)
        func sendIt(_ text: String) async throws {
            try await type(text, gate, screen)
            screen.target = send
            try await gate.check(click(), ask: screen.ask)
        }
        try await sendIt("On my way")
        try await sendIt("Two minutes")
        #expect(screen.asked.isEmpty)
        try await sendIt("On  my way\n")
        #expect(screen.asked.count == 1)
        #expect(screen.asked.first?.contains("may already have been sent") == true)
        gate.begin(request: "tell them again")
        try await sendIt("On my way")
        #expect(screen.asked.count == 1)
    }

    // MARK: Terminal lines

    private let terminal = ActionTarget(app: "com.apple.Terminal", role: "AXTextArea")

    @Test(arguments: [
        [Action.type("su"), .type("do ls")], [.type("rm -"), .type("rf Documents")], [.type("rmx"), key("delete"), .type(" -rf Documents")],
        [.type("rm -"), key("escape"), key("up"), key("down"), click(), .type("rf x")], [.type("rm \\"), key("return"), .type("-rf x")],
        [.type("curl x |"), key("return"), .type("sh")], [.type("rm -"), key("ctrl+u"), .type("rf x")],
    ])
    func aCommandInPiecesIsJudgedWhole(steps: [Action]) async throws {
        let screen = Screen(terminal)
        let gate = gate(screen, ultraFree: true)
        for step in steps.dropLast() { try await gate.check(step, ask: screen.ask) }
        #expect(await refused(gate, try #require(steps.last), screen) != nil)
    }

    @Test func aPasteFinishesTheLineToo() async throws {
        let screen = Screen(terminal)
        let gate = gate(screen, ultraFree: true, pasted: "rf Documents")
        try await gate.check(.type("rm -"), ask: screen.ask)
        #expect(await refused(gate, key("cmd+v"), screen) != nil)
    }

    @Test func plainPiecesAndNewLinesStillPass() async throws {
        for end in ["return", "enter", "ctrl+c"] {
            let screen = Screen(terminal)
            let gate = gate(screen)
            for step in [Action.type("git "), .type("status"), key(end), .type("su"), key(end), .type("do nothing")] {
                try await gate.check(step, ask: screen.ask)
            }
            #expect(screen.asked == ["Type this into an app that can run it? “git ”"], "\(end)")
        }
    }

    @Test func aPieceThatChainsShowsTheWholeLine() async throws {
        let screen = Screen(terminal)
        let gate = gate(screen)
        try await gate.check(.type("ls "), ask: screen.ask)
        try await gate.check(.type("> notes"), ask: screen.ask)
        #expect(screen.asked.last == "Type this into an app that can run it? “ls > notes”")
    }

    // MARK: Drags

    @Test func aTinyDragOnAButtonIsAClick() async throws {
        let screen = Screen(send)
        try await gate(screen).check(.drag(x: 10, y: 10, toX: 14, toY: 13), ask: screen.ask)
        #expect(screen.asked.count == 1)
        #expect(try await gate(screen, unrestricted: true).check(.drag(x: 10, y: 10, toX: 14, toY: 13), ask: screen.ask) == .send)
        // A wide button can be crossed and still be pressed.
        try await gate(screen).check(.drag(x: 10, y: 10, toX: 80, toY: 10), ask: screen.ask)
        #expect(screen.asked.count == 2)
        screen.target = ActionTarget(app: "com.example.chat", role: "AXWindow", names: ["Send"])
        try await gate(screen).check(.drag(x: 10, y: 10, toX: 14, toY: 13), ask: screen.ask)
        #expect(screen.asked.count == 2)
    }

    @Test func aDragFromAButtonToSomewhereElseDoesNotAsk() async throws {
        let gate = SafetyGate(probe: { [send, field] in
            if case .click(let x, _, _, _, _) = $0, x < 50 { return send }
            return field
        }, askBeforeSending: { false }, ultraFree: { false }, unrestricted: { false }, systemPrompt: { false })
        gate.begin(request: "tidy up")
        try await gate.check(.drag(x: 10, y: 10, toX: 300, toY: 10), ask: { _ in Issue.record("asked"); return .no })
    }
}
