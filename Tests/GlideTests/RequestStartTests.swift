import Foundation
import Testing
@testable import Glide

/// A spoken command runs through the same gate as the model, so it must start the gate fresh the same way.
struct RequestStartTests {
    private let chat = ActionTarget(app: "net.whatsapp.WhatsApp", role: "AXTextArea")

    @Test func aKeyAfterAStopWorksOnTheNextRequest() async throws {
        let live = GatedLiveSystem(ActionTarget(app: "com.apple.Notes", role: "AXTextArea"))
        live.gate.halt()
        RequestStart.begin("(spoken) press command s", working: false, action: .key(combo: "cmd+s"), gate: live.gate, scroller: AutoScroller())
        try await live.system.pressChecked("cmd+s")
        #expect(live.keys.count == 1)
    }

    @Test(arguments: [
        ("look around", true, "(spoken) press enter"),
        ("send it to Neha", false, "(spoken) press enter"),
        ("send it to Neha", false, "(heard hands-free) send it, press enter"),
    ])
    func nothingFromTheRequestBeforeCoversASpokenKey(before: String, approved: Bool, request: String) async {
        let live = GatedLiveSystem(chat, request: before)
        if approved { live.gate.userApproved() }
        live.answer = false
        RequestStart.begin(request, working: false, action: .key(combo: "return"), gate: live.gate, scroller: AutoScroller())
        await #expect(throws: GlideError.self) { try await live.system.pressChecked("return") }
        #expect(live.asked.count == 1)
        #expect(live.keys.isEmpty)
    }

    @Test func aTypingYesFromTheRequestBeforeIsAskedAgain() async throws {
        let gate = SafetyGate(probe: { _ in ActionTarget(app: "com.apple.Terminal", role: "AXTextArea") }, askBeforeSending: { false })
        gate.begin(request: "run ls")
        var asked = 0
        try await gate.check(.type("ls"), ask: { _ in asked += 1; return true })
        RequestStart.begin("(spoken) press enter", working: false, action: .key(combo: "return"), gate: gate, scroller: AutoScroller())
        try await gate.check(.type("ls"), ask: { _ in asked += 1; return true })
        #expect(asked == 2)
    }
}
