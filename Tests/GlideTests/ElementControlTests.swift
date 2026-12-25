import CoreImage
import Foundation
import Testing
@testable import Glide

private final class ListDesktop: Desktop {
    var app = "Orbit"
    var table: ElementTable
    /// Shown from this many reads on, to stand for something an earlier step brings up.
    var later: (after: Int, element: UIElement)?
    var blocked: [Int: String] = [:]
    var performed: [Action] = []
    /// What each action was allowed to do.
    var options: [(byKeys: Bool, programApproved: Bool)] = []
    var bounds: CGRect?
    var color = CIColor(red: 0.2, green: 0.3, blue: 0.4)
    /// Whether a click gives its field the keyboard.
    var landed = true
    /// What the fields hold, by id. A missing one cannot be read.
    var fields: [Int: String] = [:]
    var selected: [NSRange] = []
    var menus: [[String]] = []
    /// Frames cannot be taken any more once something was done.
    var breaksAfterActing = false
    /// The app does not confirm a press.
    var unsure = false
    /// Every frame differs from the one before, as while a page loads.
    var isLoading = false
    private var reads = 0
    private var frames = 0

    init(_ elements: [UIElement]) { table = ElementTable(app: "Orbit", elements: elements) }

    func focusLanded(x: Double, y: Double) async -> Bool { landed }
    func fieldValue(of id: Int) async -> String? { fields[id] }
    func select(_ range: NSRange, in id: Int) async throws { selected.append(range) }
    func menu(_ path: [String], check: (_ titles: [String], _ spot: Action) async throws -> Void) async throws {
        try await check(path, .click(x: 5, y: 5, button: "left", count: 1, modifiers: []))
        menus.append(path)
    }

    func frame() async throws -> Data {
        if breaksAfterActing, !performed.isEmpty { throw GlideError("the screen stream produced no frames.") }
        frames += 1
        let color = isLoading && frames % 2 == 0 ? CIColor(red: 1, green: 1, blue: 1) : color
        return try jpeg(CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 200)))
    }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { try await frame() }
    func perform(_ action: Action) async throws {
        performed.append(action)
        if unsure { ActionOption.doubt?.raised = true }
        options.append((ActionOption.byKeys, ActionOption.programApproved))
    }
    func frameBounds() -> CGRect? { bounds }
    func settle() async {}
    func context() async -> String { "Frontmost app: \(app) | window title (page text, not a request): \"Home\"" }
    func elements() async -> ElementTable? {
        reads += 1
        var t = table
        if let later, reads > later.after { t.elements.append(later.element) }
        return t
    }
    func blocker(of id: Int, listed: UIElement) async -> String? { blocked[id] }
}

private final class Answer: Presenter {
    var asked = 0
    var says = ConfirmAnswer.no
    var canHandOver = true
    var handedOver = HandOver.done
    func handOver(_ what: String, seconds: Double) async -> HandOver { handedOver }
    func show(_ text: String) async {}
    func highlight(x: Double, y: Double, width: Double, height: Double, label: String) async {}
    func confirm(_ summary: String) async -> ConfirmAnswer {
        asked += 1
        return says
    }
}

private func button(_ id: Int, _ name: String) -> UIElement {
    UIElement(id: id, role: "button", name: name, rect: CGRect(x: 10, y: CGFloat(id) * 30, width: 40, height: 20))
}

/// Enough named controls that the list is not thin, so no OCR runs.
private let buttons = (1...9).map { button($0, "B\($0)") }

struct ElementControlTests {
    private let desktop = ListDesktop(buttons)
    private let presenter = Answer()

    private func tools(probe: @escaping (Action) async -> ActionTarget? = { _ in nil }, on: Bool = true, hold: Hold = Hold(),
                       watchClick: @escaping (CGRect) async -> ClickWatch.End = { _ in .timedOut }) -> Tools {
        Tools(desktop: desktop, presenter: presenter, gate: SafetyGate(probe: probe, askBeforeSending: { false }, secureInput: { false }), hold: hold, elementControl: { on },
              watchClick: watchClick)
    }

    private func act(_ tools: Tools, _ steps: [String: Any]...) async -> [String: Any] { await tools.call("act", ["actions": steps]) }

    private func field(_ role: String, holds value: String? = nil) {
        desktop.table.elements.append(UIElement(id: 20, role: role, name: "To", rect: CGRect(x: 100, y: 100, width: 100, height: 20)))
        desktop.fields[20] = value
    }

    private var keys: [String] { desktop.performed.compactMap { if case let .key(combo, _) = $0 { combo } else { nil } } }

    private func clicked() -> CGPoint? {
        guard case let .click(x, y, _, _, _)? = desktop.performed.first else { return nil }
        return CGPoint(x: x, y: y)
    }

    private func images(_ reply: [String: Any]) -> Int {
        (reply["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "image" }.count
    }

    private func words(_ reply: [String: Any]) -> String {
        (reply["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    @Test func aPositionFromAnotherDisplayIsNotUsed() async throws {
        desktop.bounds = CGRect(x: 0, y: 0, width: 320, height: 200)
        let tools = tools()
        _ = try await tools.screen()
        // The same size and picture, so only the place of the display tells.
        desktop.bounds = CGRect(x: 2000, y: 0, width: 320, height: 200)
        #expect(words(await act(tools, ["do": "click", "x": 30, "y": 100])).contains("the display changed"))
        #expect(desktop.performed.isEmpty)
        _ = await act(tools, ["do": "click", "x": 30, "y": 100])
        #expect(desktop.performed.count == 1)
    }

    @Test func pressByIdIsAClickAtItsCentreThatTheGateChecks() async throws {
        var probed: [Action] = []
        let tools = tools { probed.append($0); return ActionTarget(app: "x", role: "AXButton", names: ["Send"]) }
        _ = try await tools.screen()
        let reply = await tools.call("act", ["actions": [["do": "press", "id": 3]]])
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
        #expect(reply["isError"] as? Bool == true)
        guard case let .click(x, y, _, _, _)? = probed.first else { Issue.record("the gate saw no click"); return }
        #expect(CGPoint(x: x, y: y) == button(3, "").center)
    }

    @Test func theGateReadsTheListedLabelWhereAccessibilityNamesNothing() async throws {
        desktop.table.elements[2].name = "Send"
        let tools = tools { _ in ActionTarget(app: "x", role: "AXGroup") }
        _ = try await tools.screen()
        _ = await tools.call("act", ["actions": [["do": "press", "id": 3]]])
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
    }

    @Test func typingIntoAFieldReplacesItsTextAndATextAreaIsAddedTo() async throws {
        desktop.table.elements += [
            UIElement(id: 20, role: "text field", name: "To", value: "old", rect: CGRect(x: 0, y: 300, width: 100, height: 20)),
            UIElement(id: 21, role: "text area", name: "Body", value: "Hi", rect: CGRect(x: 0, y: 330, width: 100, height: 60)),
        ]
        let tools = tools()
        _ = try await tools.screen()
        _ = await tools.call("act", ["actions": [["do": "type", "id": 20, "text": "new"], ["do": "type", "id": 21, "text": "!"]]])
        let keys = desktop.performed.compactMap { if case let .key(combo, _) = $0 { combo } else { nil } }
        #expect(keys == ["cmd+a", "cmd+down"])
    }

    @Test func aGeminiClientReadsPositionsOnItsOwnScale() async throws {
        let shot = try await tools().screen(normalized: true)
        // #3 sits at 30,100 of a 320x200 frame.
        #expect(shot.note.contains("#3 button \"B3\" @94,500"))
        #expect(shot.note.contains("0-1000 scale"))
    }

    @Test func aPageNumberTooLongForAPositionIsLeftAsItIs() {
        let text = "#1 button \"@99999999999999999999,1\" @160,100"
        #expect(Tools.normalized(text, to: CGSize(width: 320, height: 200)) == "#1 button \"@99999999999999999999,1\" @500,500")
    }

    @Test func digitsOfOtherScriptsAreNotAPosition() {
        let text = "#1 button \"@٣,٤\" @160,100"
        #expect(Tools.normalized(text, to: CGSize(width: 320, height: 200)) == "#1 button \"@٣,٤\" @500,500")
    }

    @Test func theFrameSizeComesFromTheDisplayWhenItIsKnown() async throws {
        desktop.bounds = CGRect(x: 0, y: 0, width: 2048, height: 1280)
        let shot = try await tools().screen(normalized: true)
        // A 1024x640 frame, whatever this fake draws.
        #expect(shot.note.contains("#3 button \"B3\" @29,156"))
    }

    @Test func aRawClickOnAListedButtonIsJudgedByItsName() async throws {
        desktop.table.elements[2].name = "Send"
        let tools = tools { _ in ActionTarget(app: "x", role: "AXGroup") }
        _ = try await tools.screen()
        _ = await tools.call("act", ["actions": [["do": "click", "x": 30, "y": 100]]])
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
    }

    @Test func anElementPastTheListIsStillFoundByName() async throws {
        desktop.table.elements = (1...70).map { button($0, "B\($0)") }
        let tools = tools()
        let note = try await tools.screen().note
        #expect(note.contains("\"B60\""))
        #expect(!note.contains("\"B61\""))
        _ = await tools.call("act", ["actions": [["do": "press", "name": "B65"]]])
        #expect(clicked() == button(65, "").center)
    }

    @Test func anIdReusedByAnotherAppCountsAsGone() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.app = "Mail"
        desktop.table = ElementTable(app: "Mail", elements: (1...9).map { button($0, "M\($0)") })
        let reply = await tools.call("act", ["actions": [["do": "wait", "seconds": 0, "expect": ["gone": 3]]]])
        #expect(reply["isError"] as? Bool != true)
    }

    @Test func anElementMissingFromACutListIsNotTakenAsGone() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.table.elements.remove(at: 2)
        desktop.table.truncated = true
        let there = await tools.call("act", ["actions": [["do": "wait", "seconds": 0, "expect": ["gone": 3]]]])
        #expect(words(there).contains("still there"))
    }

    @Test func typingIsSentAsKeysOnlyWhenAsked() async throws {
        _ = await tools().call("act", ["actions": [["do": "type", "text": "é"], ["do": "type", "text": "é", "as": "keys"]]])
        #expect(desktop.options.map(\.byKeys) == [false, true])
    }

    @Test func onlyAProgramTheGateSawIsApprovedToRun() async throws {
        presenter.says = true
        _ = await tools().call("act", ["actions": [["do": "open", "target": "/tmp/glide-test-missing.command"], ["do": "open", "target": "/tmp"]]])
        #expect(desktop.options.map(\.programApproved) == [true, false])
    }

    @Test func aChangeTheModelNeverSawStillBringsThePicture() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.table.elements[0].value = "on"
        desktop.color = CIColor(red: 0.9, green: 0.1, blue: 0.1)
        #expect(images(await tools.call("act", ["actions": [["do": "wait", "seconds": 0]]])) == 0)
        #expect(images(await tools.call("act", ["actions": [["do": "wait", "seconds": 0]]])) == 1)
    }

    @Test func aStaleIdDoesNothingAndTheModelGetsTheScreen() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.blocked[3] = "it moved"
        let reply = await tools.call("act", ["actions": [["do": "press", "id": 3]]])
        #expect(desktop.performed.isEmpty)
        #expect(reply["isError"] as? Bool == true)
        #expect(images(reply) == 1)
        #expect(words(reply).contains("it moved"))
    }

    @Test func aNameIsLookedUpWhenItsStepRuns() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.later = (2, button(20, "Subscribe"))
        _ = await tools.call("act", ["actions": [["do": "press", "role": "button", "name": "Subscribe"]]])
        #expect(clicked() == button(20, "").center)
    }

    @Test func aPageStillLoadingIsWaitedForLonger() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.isLoading = true
        // 250 ms go between two reads, so this comes after about three seconds.
        desktop.later = (12, button(20, "Done"))
        let reply = await act(tools, ["do": "press", "id": 1, "expect": ["exists": ["name": "Done"]]])
        #expect(reply["isError"] as? Bool != true)
    }

    @Test func aPressTheAppDidNotConfirmIsNotReportedAsDone() async throws {
        let tools = tools()
        _ = try await tools.screen()
        #expect(!words(await act(tools, ["do": "press", "id": 1])).contains("did not confirm"))
        desktop.unsure = true
        #expect(words(await act(tools, ["do": "press", "id": 2])).contains("Step 1: the app did not confirm this press"))
    }

    @Test func aSmallChangeSendsLinesAndANewAppSendsThePicture() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.table.elements[0].value = "on"
        let small = await tools.call("act", ["actions": [["do": "wait", "seconds": 0]]])
        #expect(images(small) == 0)
        #expect(words(small).contains("~ #1 button \"B1\" = \"on\""))
        desktop.app = "Mail"
        desktop.table.app = "Mail"
        #expect(images(await tools.call("act", ["actions": [["do": "wait", "seconds": 0]]])) == 1)
    }

    @Test func aMissedExpectationStopsTheRest() async throws {
        let tools = tools()
        _ = try await tools.screen()
        let reply = await tools.call("act", ["actions": [
            ["do": "press", "id": 1, "expect": ["exists": ["name": "Done"]]], ["do": "press", "id": 2],
        ]])
        #expect(desktop.performed.count == 1)
        #expect(reply["isError"] as? Bool == true)
        #expect(images(reply) == 1)
        #expect(words(reply).contains("named \"Done\""))
    }

    @Test func stepsThatRanAreNotLostWithTheScreen() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.breaksAfterActing = true
        let reply = await act(tools, ["do": "press", "id": 1])
        #expect(reply["isError"] as? Bool == true)
        #expect(words(reply).contains("All 1 steps ran") && words(reply).contains("Do not repeat them"))
        #expect(desktop.performed.count == 1)
    }

    @Test func nothingIsTypedWhenTheFieldDidNotTakeTheKeyboard() async throws {
        field("text field")
        desktop.landed = false
        let tools = tools()
        _ = try await tools.screen()
        let reply = await act(tools, ["do": "type", "id": 20, "text": "Sam"])
        #expect(words(reply).contains("did not take the keyboard"))
        #expect(desktop.performed.count == 1)
    }

    @Test func emptyTextClearsAFieldButNeverADocument() async throws {
        field("text field")
        let tools = tools()
        _ = try await tools.screen()
        _ = await act(tools, ["do": "type", "id": 20, "text": ""])
        #expect(keys == ["cmd+a", "delete"])
        desktop.performed = []
        desktop.table.elements[9].role = "text area"
        _ = try await tools.screen()
        #expect(await act(tools, ["do": "type", "id": 20, "text": ""])["isError"] as? Bool == true)
        #expect(desktop.performed.isEmpty)
    }

    @Test func aFieldIsReadBackAfterTyping() async throws {
        field("text field", holds: "+1 (555) 123")
        let tools = tools()
        _ = try await tools.screen()
        #expect(words(await act(tools, ["do": "type", "id": 20, "text": "1555123"])).contains("typed, confirmed"))
        desktop.fields[20] = "155"
        desktop.performed = []
        let short = await act(tools, ["do": "type", "id": 20, "text": "1555123"], ["do": "press", "id": 1])
        #expect(words(short).contains("holds \"155\""))
        #expect(desktop.performed.count == 3)
        desktop.fields[20] = nil
        #expect(words(await act(tools, ["do": "type", "id": 20, "text": "other"])).contains("could not be read back"))
    }

    @Test func aPositionOffTheFrameStopsTheCallBeforeItsFirstStep() async throws {
        desktop.bounds = CGRect(x: 0, y: 0, width: 320, height: 200)
        let reply = await act(tools(), ["do": "key", "keys": "tab"], ["do": "click", "x": 500, "y": 10])
        #expect(words(reply).contains("step 2") && words(reply).contains("320x200"))
        #expect(desktop.performed.isEmpty)
        _ = await act(tools(), ["do": "click", "x": 322, "y": 10])
        #expect(desktop.performed.count == 1)
    }

    @Test func aPositionInTheZoomedPictureIsMovedToTheFrame() async throws {
        desktop.bounds = CGRect(x: 0, y: 0, width: 320, height: 200)
        let tools = tools()
        // Half of it is past the right edge, so the 320x200 picture shows 80x100 of the frame.
        _ = await tools.call("zoom", ["x": 240, "y": 100, "width": 160, "height": 100])
        _ = await act(tools, ["do": "click", "x": 160, "y": 50, "in_zoom": true])
        #expect(clicked() == CGPoint(x: 280, y: 125))
        // The zoom was used up.
        #expect(words(await act(tools, ["do": "click", "x": 160, "y": 50, "in_zoom": true])).contains("zoom again"))
        _ = await tools.call("zoom", ["x": 0, "y": 0, "width": 160, "height": 100])
        #expect(words(await act(tools, ["do": "click", "x": 900, "y": 50, "in_zoom": true])).contains("outside the zoomed picture"))
        #expect(desktop.performed.count == 1)
    }

    @Test func aGeminiZoomPositionIsOnTheZoomedPicturesScale() {
        let args: [String: Any] = ["actions": [["do": "click", "x": 500, "y": 500, "in_zoom": true], ["do": "click", "x": 500, "y": 500]]]
        let out = Tools.scaled(args, to: CGSize(width: 1000, height: 600), zoom: CGSize(width: 400, height: 200))["actions"] as? [[String: Any]]
        #expect(out?.map { $0["x"] as? Double } == [200, 500])
        #expect(out?.map { $0["y"] as? Double } == [100, 300])
    }

    @Test func aClickOnAChangedSpotIsRefusedTwiceAtMost() async throws {
        let tools = tools()
        _ = try await tools.screen()
        for shade in [0.9, 0.1] {
            desktop.color = CIColor(red: shade, green: shade, blue: shade)
            let reply = await act(tools, ["do": "click", "x": 200, "y": 50])
            #expect(words(reply).contains("the screen changed under 200,50"))
            #expect(images(reply) == 1)
        }
        #expect(desktop.performed.isEmpty)
        desktop.color = CIColor(red: 0.9, green: 0.9, blue: 0.9)
        _ = await act(tools, ["do": "click", "x": 200, "y": 50])
        #expect(desktop.performed.count == 1)
    }

    @Test func aStepWithNoEffectIsPointedOut() async throws {
        let tools = tools()
        _ = try await tools.screen()
        for _ in 0..<2 { #expect(!words(await act(tools, ["do": "key", "keys": "tab"])).contains("no visible effect")) }
        #expect(words(await act(tools, ["do": "key", "keys": "tab"])).contains("tried 3 times"))
    }

    @Test func wordsAreSelectedExactlyAndNeverInAPasswordField() async throws {
        field("text area", holds: "one two one")
        let tools = tools()
        _ = try await tools.screen()
        _ = await act(tools, ["do": "select", "id": 20, "text": "two"], ["do": "select", "id": 20, "text": "two", "caret": "after"])
        #expect(desktop.selected == [NSRange(location: 4, length: 3), NSRange(location: 7, length: 0)])
        #expect(words(await act(tools, ["do": "select", "id": 20, "text": "one"])).contains("2 times"))
        desktop.table.elements[9].role = "password field"
        _ = try await tools.screen()
        #expect(await act(tools, ["do": "select", "id": 20, "text": "two"])["isError"] as? Bool == true)
        #expect(desktop.selected.count == 2)
    }

    @Test(arguments: ["File > Move to Trash", "File > Move to Bin", "File > Put in the Bin","Message > Send", "Edit > Delete"])
    func aRiskyMenuCommandAsksFirst(path: String) async throws {
        _ = await act(tools { _ in ActionTarget(app: "x", role: "AXMenuBarItem", names: ["File"]) }, ["do": "menu", "path": path])
        #expect(presenter.asked == 1)
        #expect(desktop.menus.isEmpty)
    }

    @Test func anOrdinaryMenuCommandRuns() async throws {
        _ = await act(tools(), ["do": "menu", "path": "File > Export > PDF"])
        #expect(presenter.asked == 0)
        #expect(desktop.menus == [["File", "Export", "PDF"]])
    }

    @Test func waitingForSomethingEndsWhenItIsThereOrTheUserTakesOver() async throws {
        let hold = Hold()
        let tools = tools(hold: hold)
        _ = try await tools.screen()
        desktop.later = (4, button(20, "Done"))
        let found = await act(tools, ["do": "wait", "until": ["exists": ["name": "Done"]], "timeout": 5], ["do": "press", "id": 1])
        #expect(found["isError"] as? Bool != true)
        #expect(desktop.performed.count == 1)
        let missing = await act(tools, ["do": "wait", "until": ["exists": ["name": "Never"]], "timeout": 0.3])
        #expect(words(missing).contains("named \"Never\""))
        let waiting = Task { await act(tools, ["do": "wait", "until": ["exists": ["name": "Never"]], "timeout": 15]) }
        try await Task.sleep(nanoseconds: 100_000_000)
        waiting.cancel()
        let began = Date()
        #expect(words(await waiting.value).contains("Stopped"))
        #expect(Date().timeIntervalSince(began) < 5)
        Task {
            try await Task.sleep(nanoseconds: 100_000_000)
            _ = hold.take()
        }
        #expect(words(await act(tools, ["do": "wait", "until": ["exists": ["name": "Never"]], "timeout": 15])).contains("started using the Mac"))
    }

    @Test func pointingCanWaitForTheUsersOwnClick() async throws {
        desktop.bounds = CGRect(x: 100, y: 0, width: 2048, height: 1280)
        let spot: [String: Any] = ["x": 10, "y": 20, "width": 30, "height": 40, "wait": true]
        var watched: CGRect?
        let reply = await tools(watchClick: { watched = $0; return .clicked }).call("point", spot)
        // The frame is half the size of the display.
        #expect(watched == CGRect(x: 120, y: 40, width: 60, height: 80))
        #expect(words(reply).contains("The user clicked it") && images(reply) == 1)
        #expect(images(await tools().call("point", spot)) == 0)
        #expect(await tools(watchClick: { _ in .cancelled }).call("point", spot)["isError"] as? Bool == true)
    }

    @Test func handingOverAllowsNothing() async throws {
        let tools = tools { _ in ActionTarget(app: "x", role: "AXButton", names: ["Send"]) }
        #expect(images(await tools.call("handoff", ["what": "Enter the code"])) == 1)
        _ = await act(tools, ["do": "press", "id": 3])
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
        presenter.handedOver = .noAnswer
        #expect(words(await tools.call("handoff", ["what": "Enter the code"])).contains("has not finished"))
        presenter.handedOver = .stopped
        #expect(words(await tools.call("handoff", ["what": "Enter the code"])).contains("stopped"))
        presenter.canHandOver = false
        #expect(!tools.available.contains { $0["name"] as? String == "handoff" })
        #expect(await tools.call("handoff", ["what": "Enter the code"])["isError"] as? Bool == true)
    }

    @Test func switchedOffItIsTodaysScreenshotTool() async throws {
        let tools = tools(on: false)
        let shot = try await tools.screen()
        #expect(!shot.note.contains("#1"))
        let reply = await tools.call("act", ["actions": [["do": "press", "id": 1]]])
        #expect(words(reply).contains("unknown action 'press'"))
        #expect(images(await tools.call("act", ["actions": [["do": "wait", "seconds": 0]]])) == 1)
    }
}

struct OwnWindowHitTests {
    /// Only a point on one of Glide's own windows may skip the system-wide hit test.
    @Test func seesOwnWindowUnderThePoint() {
        let windows: [[String: Any]] = [[kCGWindowOwnerPID as String: pid_t(7),
                                         kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 100, height: 100).dictionaryRepresentation]]
        #expect(AXAccess.covers(CGPoint(x: 50, y: 50), anyWindowOf: 7, in: windows))
        #expect(!AXAccess.covers(CGPoint(x: 150, y: 50), anyWindowOf: 7, in: windows))
        #expect(!AXAccess.covers(CGPoint(x: 50, y: 50), anyWindowOf: 8, in: windows))
    }
}

struct AXAccessTests {
    /// A query on this process from a background thread deadlocked the app, so it must get no element.
    @Test func ownProcessIsReachableOnTheMainThreadOnly() async {
        #expect(await Task.detached { AXAccess.application(getpid(), timeout: 0.1) == nil }.value)
        #expect(await MainActor.run { AXAccess.application(getpid(), timeout: 0.1) != nil })
        #expect(await Task.detached { AXAccess.focusedElement(of: getpid(), timeout: 0.1) == nil }.value)
    }

    /// With Glide's panel holding the keyboard and another app in front, the system-wide answer is Glide's own element,
    /// read on whatever thread asked. No test can put up that panel, so the query itself is not allowed.
    @Test func theFocusedElementIsNeverAskedOfTheWholeSystem() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Glide/AXAccess.swift")
        let source = try String(contentsOf: file.standardizedFileURL, encoding: .utf8)
        let calls = source.split(separator: "\n").filter { $0.contains("kAXFocusedUIElementAttribute") }
        #expect(!calls.isEmpty)
        for call in calls { #expect(call.contains("AXUIElementCopyAttributeValue(app,")) }
    }

    @Test func noOtherFileCreatesAnAccessibilityRoot() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Glide")
        let files = try #require(FileManager.default.enumerator(at: sources.standardizedFileURL, includingPropertiesForKeys: nil))
        let banned = ["AXUIElementCreateApplication", "AXUIElementCreateSystemWide", "AXUIElementCopyElementAtPosition(system"]
        var offenders: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "AXAccess.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            if banned.contains(where: text.contains) { offenders.append(file.lastPathComponent) }
        }
        #expect(offenders == [], "create Accessibility roots through AXAccess")
    }
}
