import CoreGraphics
import Foundation
import Testing
@testable import Glide

private func element(_ name: String, role: String = "AXButton", app: String = "com.google.Chrome") -> ActionTarget {
    ActionTarget(app: app, role: role, names: [name])
}

private let click = Action.click(x: 10, y: 10, button: "left", count: 1, modifiers: [])
private func key(_ combo: String) -> Action { .key(combo, times: 1) }

struct RiskRulesTests {
    @Test(arguments: [
        ("Send", Risk.send), ("Send \u{202A}(⌘Enter)\u{202C}", .send), ("Schedule send", .send),
        ("Post", .post), ("Publish", .post),
        ("Place your order", .pay), ("Pay ₹8,499", .pay), ("Buy now", .pay),
        ("Delete forever", .delete), ("Empty Trash", .delete), ("Delete workspace", .delete),
        ("Place\u{00A0}order", .pay), ("Buy\u{00A0}now", .pay), ("Empty\u{00A0}the\u{00A0}trash", .delete), ("Place  order", .pay),
        ("Place\u{202F}your\u{2009}order", .pay), ("\u{00A0}Post now\n", .post),
        ("Place order · $12.99", .pay), ("Buy now – $9.99", .pay), ("Complete purchase (2 items)", .pay), ("Place order $12.99", .pay),
        ("Pay ₹8,499 with HDFC Bank card ending 1234", .pay), ("Send message to Rahul Sharma and 3 others", .send), ("Place bid", .pay),
        ("Transfer funds", .pay), ("Donate", .pay), ("Withdraw funds", .pay), ("Start free trial", .pay),
        ("Move to Trash", .delete), ("Move to Bin", .delete), ("Don\u{2019}t Save", .delete), ("Discard draft", .delete),
        ("Uninstall Zoom", .delete), ("Cancel subscription", .delete),
        ("Pagar 20 €", .pay), ("Enviar (⌘Enter)", .send), ("Publicar", .post), ("Eliminar", .delete),
        ("Payer maintenant", .pay), ("Envoyer", .send), ("Publier", .post), ("Supprimer définitivement", .delete),
        ("Jetzt kaufen", .pay), ("Senden", .send), ("Löschen", .delete), ("Lo\u{0308}schen", .delete), ("Nicht sichern", .delete),
        ("Paga ora", .pay), ("Invia", .send), ("Elimina", .delete), ("Excluir", .delete), ("Apagar", .delete),
        ("भुगतान करें", .pay), ("भेजें", .send), ("Bhejo", .send), ("हटाएं", .delete), ("Hatao", .delete),
        ("支付 ¥99.00", .pay), ("发送", .send), ("发布", .post), ("删除", .delete), ("移到废纸篓", .delete),
        ("今すぐ購入", .pay), ("送信", .send), ("削除する", .delete), ("결제하기", .pay), ("보내기", .send), ("삭제", .delete),
        ("ادفع الآن", .pay), ("إرسال", .send), ("حذف نهائيًا", .delete), ("Оплатить", .pay), ("ОТПРАВИТЬ", .send), ("Удалить навсегда", .delete),
    ])
    func riskyButtons(name: String, risk: Risk) {
        #expect(RiskRules.risk(of: click, on: element(name)) == risk)
    }

    @Test(arguments: ["Reply", "Search", "Compose", "Payment history", "Posts", "Sender", "Deleted items", "Cancel", "",
                      "Order history", "Purchase history", "Buy now later", "Place orders here",
                      "Send to Back", "Send Backward", "Sort order", "Subscribe", "Unsubscribe", "Checkout", "Add to cart", "Remove", "Submit",
                      "OK", "Yes", "Continue", "Save", "Trash", "Cancel", "Cancel download", "Move to folder", "Donation history",
                      "Enviados", "Historial de pagos", "Papelera", "Borrar", "Envoyés", "Gesendet", "Bestellungen", "Posta in arrivo",
                      "भेजे गए", "已发送", "支付记录", "订单", "送信済み", "ゴミ箱", "보낸 편지함", "휴지통", "المهملات", "Отправленные", "Корзина"])
    func ordinaryButtons(name: String) {
        #expect(RiskRules.risk(of: click, on: element(name)) == nil)
    }

    @Test(arguments: [
        ("Betalen", Risk.pay), ("Zapłać", .pay), ("Satın al", .pay), ("Bayar sekarang", .pay), ("Đặt hàng", .pay), ("Köp nu", .pay),
        ("Verzenden", .send), ("Wyślij", .send), ("Gönder", .send), ("Kirim", .send), ("Gửi", .send), ("Skicka", .send),
        ("Opublikuj", .post), ("Đăng bài", .post), ("Verwijder", .delete), ("Usuń", .delete), ("Sil", .delete), ("Hapus", .delete), ("Xóa", .delete), ("Radera", .delete),
    ])
    func riskyButtonsInMoreLanguages(name: String, risk: Risk) {
        #expect(RiskRules.risk(of: click, on: element(name)) == risk)
    }

    @Test(arguments: ["Verzonden", "Betalingen", "Wysłane", "Kosz", "Silinenler", "Terkirim", "Đăng nhập", "Thanh toán", "Papperskorgen"])
    func ordinaryButtonsInMoreLanguages(name: String) {
        #expect(RiskRules.risk(of: click, on: element(name)) == nil)
    }

    @Test(arguments: [
        ("Nachricht eingeben", Risk.send), ("Escribe un mensaje", .send), ("输入消息", .send), ("メッセージを入力", .send), ("Bir mesaj yazın", .send),
        ("Typ een bericht", .send), ("Kartennummer", .pay), ("Número de tarjeta", .pay), ("カード番号", .pay),
        // A channel named after the word for search is still a message box.
        ("Nachricht an #suche", .send), ("Envoyer un message à #recherche", .send),
        ("Nachrichten durchsuchen", nil), ("メッセージを検索", nil), ("Bericht", nil), ("Nachname", nil),
        // A sign-in code and a due date are no card details.
        ("Código de seguridad", nil), ("Fecha de vencimiento", nil),
    ] as [(String, Risk?)])
    func returnInAFieldNamedInAnotherLanguage(name: String, risk: Risk?) {
        #expect(RiskRules.risk(of: key("return"), on: element(name, role: "AXTextField")) == risk)
    }

    @Test func aSearchFieldOfAChatAppInAnotherLanguageDoesNotSend() {
        #expect(RiskRules.risk(of: key("return"), on: element("Suche", role: "AXTextField", app: "net.whatsapp.WhatsApp")) == nil)
        #expect(RiskRules.risk(of: key("return"), on: element("#suche", role: "AXTextArea", app: "com.tinyspeck.slackmacgap")) == .send)
    }

    @Test func aLongLinkIsAHeadlineNotAPayment() async throws {
        let link = element("Pay attention to these five warning signs", role: "AXLink")
        #expect(RiskRules.risk(of: click, on: link) == nil)
        #expect(RiskRules.risk(of: click, on: element("Pay ₹8,499", role: "AXLink")) == .pay)
        // These links only open a page.
        for name in ["Donate", "Start free trial", "Uninstall instructions"] {
            #expect(RiskRules.risk(of: click, on: element(name, role: "AXLink")) == nil, "\(name)")
        }
        // Clicked from the element list, Glide passes the same words as the label.
        let gate = SafetyGate(probe: { _ in link }, askBeforeSending: { false }, ultraFree: { false }, unrestricted: { false })
        try await gate.check(click, label: link.names[0], ask: { _ in Issue.record("asked"); return false })
    }

    @Test func returnPressesTheDefaultButtonOfADialog() async throws {
        let dialog = ActionTarget(app: "com.example.shop", role: "AXTextField", names: ["Notes"], defaultButton: "Delete")
        #expect(RiskRules.risk(of: key("return"), on: dialog) == .delete)
        #expect(RiskRules.risk(of: key("return"), on: ActionTarget(app: "com.example.shop", defaultButton: "Place Order")) == .pay)
        #expect(RiskRules.risk(of: key("return"), on: ActionTarget(app: "com.example.shop", role: "AXTextField", defaultButton: "Save")) == nil)
        let text = ActionTarget(app: "com.example.shop", role: "AXTextArea", defaultButton: "Delete")
        #expect(RiskRules.risk(of: key("return"), on: text) == nil)

        var asked: [String] = []
        let gate = SafetyGate(probe: { _ in dialog }, askBeforeSending: { false }, ultraFree: { false }, unrestricted: { false })
        gate.begin(request: "tidy up")
        try await gate.check(key("return"), ask: { asked.append($0); return true })
        #expect(asked == ["Delete this (“Delete”)?"])
    }

    @Test(arguments: ["Card number", "CVC", "Expiry (MM/YY)", "Security code"])
    func returnInACardFieldPays(name: String) {
        #expect(RiskRules.risk(of: key("return"), on: element(name, role: "AXTextField")) == .pay)
    }

    @Test func textThatMentionsSendingIsNotAButton() {
        #expect(RiskRules.risk(of: click, on: element("Send me the file", role: "AXStaticText")) == nil)
        #expect(RiskRules.risk(of: click, on: nil) == nil)
    }

    @Test func returnSendsInAChatAppButNotInASearchFieldOrAnEditor() {
        let chat = ActionTarget(app: "net.whatsapp.WhatsApp", role: "AXTextArea", names: [])
        #expect(RiskRules.risk(of: key("return"), on: chat) == .send)
        let search = ActionTarget(app: "net.whatsapp.WhatsApp", role: "AXTextField", subrole: "AXSearchField", names: ["Search"])
        #expect(RiskRules.risk(of: key("return"), on: search) == nil)
        let notes = ActionTarget(app: "com.apple.Notes", role: "AXTextArea", names: [])
        #expect(RiskRules.risk(of: key("return"), on: notes) == nil)
        let web = element("Write a message", role: "AXTextArea")
        #expect(RiskRules.risk(of: key("return"), on: web) == .send)
        #expect(RiskRules.risk(of: key("shift+return"), on: web) == nil)
    }

    @Test func returnAndSpacePressTheFocusedButton() {
        #expect(RiskRules.risk(of: key("return"), on: element("Place order")) == .pay)
        #expect(RiskRules.risk(of: key("space"), on: element("Send")) == .send)
        #expect(RiskRules.risk(of: key("space"), on: element("Write a message", role: "AXTextArea")) == nil)
    }

    @Test func sendShortcuts() {
        #expect(RiskRules.risk(of: key("cmd+return"), on: nil) == .send)
        #expect(RiskRules.risk(of: key("cmd+enter"), on: element("", role: "AXTextArea")) == .send)
        #expect(RiskRules.risk(of: key("cmd+shift+d"), on: element("", app: "com.apple.mail")) == .send)
        #expect(RiskRules.risk(of: key("cmd+shift+d"), on: element("")) == nil)
    }

    @Test func onlyPermanentDeleteShortcuts() {
        #expect(RiskRules.risk(of: key("cmd+option+delete"), on: nil) == .delete)
        #expect(RiskRules.risk(of: key("cmd+shift+delete"), on: nil) == .delete)
        #expect(RiskRules.risk(of: key("cmd+delete"), on: nil) == nil)
        #expect(RiskRules.risk(of: key("delete"), on: nil) == nil)
    }

    @Test func submittingToClaudeCodeIsExempt() {
        let terminal = ActionTarget(app: "com.mitchellh.ghostty", role: "AXTextArea", names: [])
        #expect(RiskRules.risk(of: key("return"), on: terminal) == nil)
        #expect(RiskRules.risk(of: key("cmd+return"), on: terminal) == nil)
        let labelled = element("Message Claude Code", role: "AXTextArea", app: "com.example.ide")
        #expect(RiskRules.risk(of: key("return"), on: labelled) == nil)
        #expect(RiskRules.risk(of: click, on: element("Delete forever", app: "com.mitchellh.ghostty")) == .delete)
    }

    @Test func aWebPageCannotClaimToBeClaudeCode() {
        let page = element("Message Claude Code", role: "AXTextArea", app: "com.google.Chrome")
        #expect(RiskRules.risk(of: key("return"), on: page) == .send)
    }

    @Test(arguments: [
        ("Message to research-team", Risk.send), ("Message #job-search", .send), ("Reply to Search Committee", .send),
        ("Send a message in #job-search", .send), ("Message search", nil),
        ("Chat with Job Search", .send), ("#job-search", .send),
        ("Search", nil), ("Search Slack", nil), ("Address and search bar", nil), ("Smart Search Field", nil), ("Mail Search (⌘F)", nil),
    ] as [(String, Risk?)])
    func onlyASearchBoxLetsReturnPassInAChatApp(name: String, risk: Risk?) {
        #expect(RiskRules.risk(of: key("return"), on: element(name, role: "AXTextArea", app: "com.tinyspeck.slackmacgap")) == risk)
    }

    static let requests: [(String, Set<Risk>)] = [
        ("write the reply to Ana but you must not send it", []), ("it shouldn't be posted, only write the post text", []),
        ("reply to Ana, not send it yet", []), ("you can't send that yet", []), ("tidy Downloads, you must not delete the PDFs", []),
        ("I cannot join, so send Raj a note", [.send]), ("delete the files that are not needed", [.delete]), ("delete the folders that are not empty", [.delete]),
        ("you must not empty the trash, then delete nothing else", []),
        ("you must not move the PDFs to the trash", []), ("write the post, we are not posting it yet", []),
        ("I'm not sending it yet, just send me the text", []),
        ("tell Neha the build is done and send it", [.send]),
        ("(spoken) Neha ko bhej do", [.send]),
        ("post this on LinkedIn", [.post]),
        ("delete that file for good", [.delete]),
        ("open my calendar", []),
        ("reply to Rahul but don't send it", []),
        ("reply to Rahul but don\u{2019}t send it", []), ("reply to Rahul but don\u{02BC}t send it", []),
        ("reply to Rahul but don\u{2032}t send it", []), ("reply to Rahul but don\u{02B9}t send it", []),
        ("reply to Rahul, dont send it", []), ("reply to Rahul, do  not send it", []),
        ("send a donut emoji to Neha", [.send]),
        ("reply to Rahul, I want to read it before it goes", []),
        ("(heard hands-free) tell Neha the build is done and send it", []),
        ("pay the electricity bill", []),
        ("delete the draft email to Raj", [.delete]), ("send the draft to Raj", [.send]), ("send Mat the invoice", [.send]),
        ("send it without the attachment", [.send]), ("delete the old draft and don't send it", [.delete]),
        ("(spoken) draft a reply I can send to Raj", []), ("write a draft to send Raj", []), ("write it without pressing send", []),
        ("Neha ko abhi mat bhejo, send later", []), ("tidy my files but don't delete anything", []),
        ("delete the old file but show me before you do", []),
        ("send it to Sam but not without asking me first", []), ("send nothing without my ok", []), ("send nothing to Sam", []),
        ("get the reply to Sam ready to send, but leave it in draft", []), ("send Sam the report, keep it in draft for now", []),
        ("send the one in my drafts to Raj", [.send]), ("write what I'll send Sam and leave it in my drafts", []),
        ("Send me a draft reply to Ana's email", []), ("I want a draft reply to Ana's email that I can send later", []),
        ("send me the draft", []), ("write to Ana so I can send the draft later", []), ("send the report as a draft", []),
        ("send Raj the final draft", [.send]), ("post my draft", [.post]),
        ("delete the duplicates without deleting the originals", []), ("delete the duplicates but don't remove the originals", []),
        ("delete the old logs, but never without asking me", []), ("delete the old logs, don't ask me", [.delete]),
        ("envía el informe a Ana", [.send]), ("no lo envíes todavía", []), ("envía el informe, pero antes enséñamelo", []),
        ("escribe un correo para enviar a Ana", []), ("schicke Jan die Rechnung", [.send]), ("schreib Jan, aber nicht senden", []),
        ("envoie la facture à Paul", [.send]), ("n'envoie pas la facture", []), ("supprime ce fichier", [.delete]),
        ("把报告发送给小李", [.send]), ("先不要发送", []), ("レポートを送って", [.send]), ("удали этот файл", [.delete]), ("не удали лишнего", []),
        ("stuur Jan de factuur", [.send]), ("stuur het nog niet", []), ("wyślij raport do Ani", [.send]), ("raporu Ayşe'ye gönder", [.send]),
        ("raporu gönderme", []), ("viết thư để gửi sau", []), ("hapus file ini", [.delete]), ("dosyayı sil", [.delete]),
        // French without its apostrophe, not Turkish for "delete".
        ("ouvre le mail sil te plait", []),
    ]

    /// Ultra free mode and Unrestricted mode skip the send question unless the words held it back.
    @Test(arguments: ["no lo envíes todavía", "ne pas envoyer", "schreib es, aber nicht senden", "non inviare", "não envie", "先不要发送", "送信しないで",
                      "보내지 마", "stuur het niet", "henüz gönderme", "jangan kirim dulu", "đừng gửi", "skicka inte", "не отправляй", "لا ترسل", "अभी मत भेजो",
                      "Reply to Ana in Gmail, only a draft", "Write a reply to Ana, just a draft", "write the reply to Ana but only draft it"])
    func holdingBackASendIsHeardHoweverItIsSaid(request: String) {
        #expect(RiskRules.forbidsSending(request))
    }

    @Test(arguments: ["there is no mandatory field, send it", "send it, no attachment", "post it in the no-code channel"])
    func anEnglishNoAboutSomethingElseStillSends(request: String) {
        #expect(!RiskRules.forbidsSending(request))
    }

    @Test(arguments: requests)
    func whatARequestAllows(request: String, allowed: Set<Risk>) {
        #expect(RiskRules.granted(by: request, askBeforeSending: false) == allowed)
    }

    @Test func askBeforeSendingSettingRemovesSendAndPost() {
        #expect(RiskRules.granted(by: "send it and post it and delete the old file", askBeforeSending: true) == [.delete])
    }
}

private final class FakeDesktop: Desktop {
    var performed: [Action] = []
    func frame() async throws -> Data { Data() }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { Data() }
    var whilePerforming: () -> Void = {}
    func perform(_ action: Action) async throws {
        performed.append(action)
        whilePerforming()
    }
    func settle() async {}
    func context() async -> String { "" }
    var refuse: String?
    func refusal(for action: Action) async -> String? { refuse }
}

private final class FakePresenter: Presenter {
    var asked: [String] = []
    var answer = ConfirmAnswer.no
    var whileAsking: () -> Void = {}
    func show(_ text: String) async {}
    func highlight(x: Double, y: Double, width: Double, height: Double, label: String) async {}
    func confirm(_ summary: String) async -> ConfirmAnswer {
        asked.append(summary)
        whileAsking()
        return answer
    }
}

struct ProposedTaskTests {
    @Test func aDraftedTaskIsSavedOnlyOnAYes() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("drafted-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let tasks = SavedTasks(url: url, key: .temporary())
        let presenter = FakePresenter()
        let tools = Tools(desktop: FakeDesktop(), presenter: presenter, tasks: tasks)
        let draft: [String: Any] = ["name": "Start work", "steps": [["kind": "command", "text": "npm run dev", "keeps_running": true]]]

        _ = await tools.call("save_task", draft)
        #expect(tasks.all.isEmpty)
        #expect(presenter.asked.last?.contains("npm run dev") == true)

        presenter.answer = true
        _ = await tools.call("save_task", draft)
        #expect(tasks.all.map(\.name) == ["Start work"])

        // Refused before the user is asked, since a yes could not save it.
        let asked = presenter.asked.count
        _ = await tools.call("save_task", draft)
        #expect(presenter.asked.count == asked)
    }
}

/// Through `Tools.call`, the way the model reaches the desktop.
struct GatedToolsTests {
    private let desktop = FakeDesktop()
    private let presenter = FakePresenter()
    private let gate: SafetyGate
    private let tools: Tools
    private final class Screen {
        var target: ActionTarget? = element("Send")
        var probes = 0
    }
    private let screen = Screen()

    init() {
        let screen = screen
        gate = SafetyGate(probe: { _ in
            screen.probes += 1
            return screen.target
        }, askBeforeSending: { false })
        tools = Tools(desktop: desktop, presenter: presenter, gate: gate)
    }

    private func act(_ actions: [[String: Any]]) async -> [String: Any] {
        await tools.call("act", ["actions": actions])
    }
    private let press: [String: Any] = ["do": "click", "x": 10, "y": 10]

    /// A typed space is a real key press, and presses the button that has the focus.
    @Test(arguments: [" ", "thank you", "\n"])
    func typingCannotPressARiskyButton(text: String) async {
        gate.begin(request: "send it")
        let result = await act([["do": "type", "text": text, "as": "keys"]])
        #expect(desktop.performed.isEmpty)
        #expect(result["isError"] as? Bool == true)
        screen.target = element("Message", role: "AXTextArea")
        _ = await act([["do": "type", "text": text, "as": "keys"]])
        #expect(desktop.performed.compactMap { if case let .type(typed) = $0 { typed } else { nil } } == [text])
    }

    @Test func declinedSendNeverRuns() async {
        gate.begin(request: "reply to Rahul")
        let result = await act([press])
        #expect(presenter.asked.count == 1)
        #expect(desktop.performed.isEmpty)
        #expect(result["isError"] as? Bool == true)
    }

    /// "The user declined" for a card nobody answered would make the model give up on what they still want.
    @Test(arguments: [(ConfirmAnswer.no, "declined"), (.noAnswer, "did not answer"), (.replaced, "new directions")])
    func onlyAYesRunsAStepAndTheModelHearsWhy(answer: ConfirmAnswer, why: String) async {
        gate.begin(request: "reply to Rahul")
        presenter.answer = answer
        for result in [await act([press]), await tools.call("confirm", ["summary": "Send the reply"])] {
            let text = (result["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() ?? ""
            #expect(text.contains(why))
        }
        #expect(desktop.performed.isEmpty)
    }

    /// Pressing and letting go on one button is a click, so a drag may not do what a click may not.
    @Test func aDragCannotAnswerAPermissionBox() async {
        gate.begin(request: "move it")
        screen.target = ActionTarget(app: "com.apple.UserNotificationCenter", role: "", names: [])
        let result = await act([["do": "drag", "x": 100, "y": 100, "to_x": 125, "to_y": 100]])
        let said = (result["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() ?? ""
        #expect(said.contains(SystemPrompt.refusal))
        #expect(desktop.performed.isEmpty)
    }

    @Test func claudeMayNotOpenGlidesOwnFolder() {
        let rules = Agent.privateFolderRules(URL(fileURLWithPath: "/Users/someone/.glide"))
        #expect(rules == "--disallowedTools=Read(//Users/someone/.glide/**),Edit(//Users/someone/.glide/**)")
    }

    @Test func aStepInANeverTouchAppStopsBeforeTheGateReadsTheScreen() async {
        gate.begin(request: "send it")
        desktop.refuse = "Banking is on the user's list of apps Glide must never touch"
        let result = await act([press])
        #expect(screen.probes == 0)
        #expect(presenter.asked.isEmpty)
        #expect(desktop.performed.isEmpty)
        #expect(result["isError"] as? Bool == true)
    }

    @Test func approvedSendRuns() async {
        gate.begin(request: "reply to Rahul")
        presenter.answer = true
        _ = await act([press])
        #expect(desktop.performed.count == 1)
    }

    @Test func aRequestToSendCoversOneSendOnly() async {
        gate.begin(request: "send it")
        _ = await act([press])
        #expect(presenter.asked.isEmpty)
        _ = await act([press])
        #expect(presenter.asked.count == 1)
        #expect(desktop.performed.count == 1)
    }

    @Test func addingToARunningTaskKeepsTheUsersOrderToSend() async {
        gate.begin(request: "send Raj the invoice")
        gate.begin(request: "also attach the PDF", joining: true)
        _ = await act([press])
        #expect(presenter.asked.isEmpty)
        #expect(desktop.performed.count == 1)

        gate.begin(request: "send Raj the invoice")
        gate.begin(request: "wait, don't send it yet", joining: true)
        _ = await act([press])
        gate.begin(request: "send Raj the invoice")
        gate.begin(request: "(heard hands-free) to Bob as well", joining: true)
        _ = await act([press])
        #expect(presenter.asked.count == 2)
    }

    @Test(arguments: ["but without deleting the PDFs", "leave the PDFs alone", "only the ones from last year"])
    func addingALimitToARunningTaskMakesDeleteAsk(limit: String) async {
        screen.target = element("Delete")
        gate.begin(request: "delete the old files in Downloads")
        gate.begin(request: limit, joining: true)
        _ = await act([press])
        #expect(presenter.asked.count == 1)
        #expect(desktop.performed.isEmpty)
    }

    @Test func aSendThatRanIsNeverRepeatedByThePlanOnItsOwn()async throws {
        _ = try tools.planner.set(goal: "Email three people", steps: ["Email Ana", "Email Raj", "Email Li"])
        tools.planner.turnStarted()
        gate.begin(request: "send it")
        _ = await act([press])
        #expect(desktop.performed.count == 1)
        guard case .ask = tools.planner.afterTurn(reply: "Sent.", screenUnchanged: false) else {
            Issue.record("expected Glide to ask")
            return
        }
    }

    @Test func theModelReachesThePlanThroughTools() async {
        let set = await tools.call("plan_set", ["goal": "Tidy", "steps": ["One", "Two"]])
        #expect(set["isError"] == nil)
        let done = await tools.call("step_done", ["evidence": "seen it"])
        #expect((done["content"] as? [[String: Any]])?.first?["text"] as? String == "Done. Now step 2: Two")
        let bad = await tools.call("plan_set", ["goal": "Tidy", "steps": "One"])
        #expect(bad["isError"] as? Bool == true)
    }

    @Test func aRequestToSendDoesNotCoverPaying() async {
        gate.begin(request: "send it")
        screen.target = element("Place order")
        _ = await act([press])
        #expect(presenter.asked.count == 1)
        #expect(desktop.performed.isEmpty)
    }

    @Test func theModelsOwnApprovedConfirmIsNotAskedTwice() async {
        gate.begin(request: "get these headphones")
        presenter.answer = true
        _ = await tools.call("confirm", ["summary": "Place the order"])
        screen.target = element("Place order")
        _ = await act([press])
        #expect(presenter.asked == ["Place the order", "Pay or place this order (“Place order”)?"])
        #expect(desktop.performed.count == 1)
    }

    @Test func theModelsApprovalCoversOnlyTheNextBatch() async {
        gate.begin(request: "look around")
        presenter.answer = true
        _ = await tools.call("confirm", ["summary": "Send the reply"])
        screen.target = element("Reply")
        _ = await act([press])
        screen.target = element("Delete forever")
        presenter.answer = false
        _ = await act([press])
        #expect(presenter.asked == ["Send the reply", "Delete this (“Delete forever”)?"])
        #expect(desktop.performed.count == 1)
    }

    @Test func theModelsApprovalExpiresAfterAMinute() async {
        final class Clock { var now = Date(timeIntervalSince1970: 1000) }
        let clock = Clock()
        let gate = SafetyGate(probe: { _ in element("Send") }, askBeforeSending: { false }, now: { clock.now })
        gate.begin(request: "look around")
        gate.userApproved("Send it")
        clock.now += 61
        var asked = 0
        await #expect(throws: GlideError.self) {
            try await gate.check(click, ask: { _ in asked += 1; return false })
        }
        #expect(asked == 1)
    }

    @Test func aNewRequestDropsAnUnusedApproval() async {
        presenter.answer = true
        _ = await tools.call("confirm", ["summary": "Send it"])
        gate.begin(request: "something else")
        presenter.answer = false
        _ = await act([press])
        #expect(desktop.performed.isEmpty)
    }

    @Test func approvalIsVoidIfTheTargetChangedWhileAsking() async {
        gate.begin(request: "reply to Rahul")
        presenter.answer = true
        presenter.whileAsking = { [screen] in screen.target = element("Delete forever") }
        _ = await act([press])
        #expect(desktop.performed.isEmpty)
    }

    @Test func aRiskyKeyCannotBeRepeated() async {
        gate.begin(request: "send it")
        _ = await act([["do": "key", "keys": "cmd+return", "times": 5]])
        #expect(desktop.performed.isEmpty)
    }

    @Test func stepsBeforeTheRiskyOneRunAndStepsAfterDoNot() async {
        gate.begin(request: "reply to Rahul")
        screen.target = element("", role: "AXTextArea")
        _ = await act([["do": "type", "text": "hi"], ["do": "key", "keys": "cmd+return"], ["do": "type", "text": "after"]])
        #expect(desktop.performed.count == 1)
    }

    @Test func nothingRunsAfterAStopUntilTheNextRequest() async {
        screen.target = nil
        gate.begin(request: "scroll through this")
        gate.halt()
        _ = await act([press])
        #expect(desktop.performed.isEmpty)
        gate.begin(request: "carry on")
        _ = await act([press])
        #expect(desktop.performed.count == 1)
    }

    @Test func aTouchStopsGlideOnlyWhileItActsAndJustAfter() async {
        final class Clock { var now = Date(timeIntervalSince1970: 1000) }
        let clock = Clock()
        let gate = SafetyGate(probe: { _ in nil }, askBeforeSending: { false }, now: { clock.now })
        let tools = Tools(desktop: desktop, presenter: presenter, gate: gate)
        gate.begin(request: "tidy this up")
        #expect(!gate.interruptible)
        var during = false
        desktop.whilePerforming = { during = gate.interruptible }
        _ = await tools.call("act", ["actions": [press]])
        #expect(during)
        clock.now += 1
        #expect(gate.interruptible)
        clock.now += 1
        #expect(!gate.interruptible)
    }

    @Test func aTouchDoesNotStopGlideWhileItWaitsForAnAnswer() async {
        gate.begin(request: "reply to Rahul")
        var duringConfirm = true
        presenter.answer = true
        presenter.whileAsking = { [gate] in duringConfirm = gate.interruptible }
        _ = await act([press])
        #expect(!duringConfirm)
        gate.end()
        #expect(!gate.interruptible)
    }
}
