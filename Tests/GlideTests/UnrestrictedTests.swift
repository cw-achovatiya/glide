import Testing
@testable import Glide

struct UnrestrictedTests {
    private let password = ActionTarget(app: "com.apple.Safari", role: "AXTextField", subrole: "AXSecureTextField")
    private let pay = ActionTarget(app: "com.apple.Safari", role: "AXButton", names: ["Pay now"])
    private let terminal = ActionTarget(app: "com.apple.Terminal", role: "AXTextArea")

    private func gate(_ target: ActionTarget, on: Bool = true, request: String) -> SafetyGate {
        let gate = SafetyGate(probe: { _ in target }, askBeforeSending: { false }, ultraFree: { false }, unrestricted: { on },
                              pasteboard: { "rm -rf ~" })
        gate.begin(request: request)
        return gate
    }

    private let click = Action.click(x: 1, y: 1, button: "left", count: 1, modifiers: [])
    private func noQuestion(_ question: String) async -> ConfirmAnswer {
        Issue.record("asked: \(question)")
        return .no
    }

    @Test func passwordsPaymentsAndDangerousCommandsGoAheadWithoutAQuestion() async throws {
        try await gate(password, request: "sign in").check(.type("hunter2"), ask: noQuestion)
        try await gate(terminal, request: "clean up").check(.type("rm -rf build"), ask: noQuestion)
        try await gate(terminal, request: "clean up").check(.key("cmd+v", times: 1), ask: noQuestion)
        // The risk is still reported, so a half-done payment is not resumed on its own.
        let risk = try await gate(pay, request: "buy it").check(click, ask: noQuestion)
        #expect(risk == .pay)
    }

    @Test func offItKeepsRefusingPasswords() async {
        await #expect(throws: GlideError.self) {
            try await gate(password, on: false, request: "sign in").check(.type("hunter2"), ask: noQuestion)
        }
    }

    /// Anyone near the Mac can be overheard.
    @Test func overheardSpeechKeepsEveryCheck() async {
        let gate = gate(password, request: "(heard hands-free) sign in")
        #expect(!gate.asksNothing)
        await #expect(throws: GlideError.self) { try await gate.check(.type("hunter2"), ask: noQuestion) }
    }

    /// Long prompts are full of "never" and "don't" about other things.
    @Test func wordsAboutOtherThingsDoNotTurnTheModeOff() async throws {
        try await gate(password, request: "sign in, never guess a number").check(.type("hunter2"), ask: noQuestion)
    }

    @Test func aFollowUpDoesNotTrustAnOverheardTask() {
        let gate = gate(password, request: "(heard hands-free) sign in")
        gate.begin(request: "and be quick", joining: true)
        #expect(!gate.asksNothing)
        gate.begin(request: "open mail")
        #expect(gate.asksNothing)
    }

    @MainActor @Test func retryKeepsAnOverheardRequestOverheard() {
        let log = ChatLog()
        log.asked("(heard hands-free) pay the bill")
        #expect(log.turns[0].resent == "(heard hands-free) pay the bill")
    }

    @Test func resumingAnOverheardPlanStaysOverheard() throws {
        let planner = Planner()
        _ = try planner.set(goal: "Pay the bills", steps: ["Open the bill", "Pay it"], overheard: true)
        let plan = try #require(planner.snapshot)
        #expect(!gate(password, request: plan.resumeRequest).asksNothing)
    }

    @Test func stopStillStops() async {
        let gate = gate(terminal, request: "clean up")
        gate.halt()
        await #expect(throws: CancellationError.self) { try await gate.check(.type("ls"), ask: noQuestion) }
    }

    @Test func toldNotToSendItStillAsks() async throws {
        let send = ActionTarget(app: "com.apple.mail", role: "AXButton", names: ["Send"])
        var asked = false
        try await gate(send, request: "write the mail but don't send it").check(click) { _ in
            asked = true
            return true
        }
        #expect(asked)
        await #expect(throws: GlideError.self) {
            try await gate(send, request: "write the mail but don't send it").check(.type(" "), ask: noQuestion)
        }
        #expect(try await gate(send, request: "send it").check(.type(" "), ask: noQuestion) == .send, "still reported to the plan")
    }
}
