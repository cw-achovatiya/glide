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
    ])
    func riskyButtons(name: String, risk: Risk) {
        #expect(RiskRules.risk(of: click, on: element(name)) == risk)
    }

    @Test(arguments: ["Reply", "Search", "Compose", "Payment history", "Posts", "Sender", "Deleted items", "Cancel", "",
                      "Order history", "Purchase history", "Buy now later", "Place orders here"])
    func ordinaryButtons(name: String) {
        #expect(RiskRules.risk(of: click, on: element(name)) == nil)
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

    static let requests: [(String, Set<Risk>)] = [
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
    ]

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
    var answer = false
    var whileAsking: () -> Void = {}
    func show(_ text: String) async {}
    func highlight(x: Double, y: Double, width: Double, height: Double, label: String) async {}
    func confirm(_ summary: String) async -> Bool {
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

    @Test func declinedSendNeverRuns() async {
        gate.begin(request: "reply to Rahul")
        let result = await act([press])
        #expect(presenter.asked.count == 1)
        #expect(desktop.performed.isEmpty)
        #expect(result["isError"] as? Bool == true)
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

    @Test func aSendThatRanIsNeverRepeatedByThePlanOnItsOwn() async throws {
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
