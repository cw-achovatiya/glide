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
    var color = CIColor(red: 0.2, green: 0.3, blue: 0.4)
    private var reads = 0

    init(_ elements: [UIElement]) { table = ElementTable(app: "Orbit", elements: elements) }

    func frame() async throws -> Data {
        try jpeg(CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 200)))
    }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { try await frame() }
    func perform(_ action: Action) async throws { performed.append(action) }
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
    func show(_ text: String) async {}
    func highlight(x: Double, y: Double, width: Double, height: Double, label: String) async {}
    func confirm(_ summary: String) async -> Bool {
        asked += 1
        return false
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

    private func tools(probe: @escaping (Action) async -> ActionTarget? = { _ in nil }, on: Bool = true) -> Tools {
        Tools(desktop: desktop, presenter: presenter, gate: SafetyGate(probe: probe, askBeforeSending: { false }), elementControl: { on })
    }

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
