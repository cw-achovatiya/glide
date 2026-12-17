import Foundation
import Testing
@testable import Glide

struct RoutinesTests {
    private let routines = Routines(url: FileManager.default.temporaryDirectory.appendingPathComponent("routines-\(UUID().uuidString).json"))

    private func did(_ request: String, _ actions: [Action], succeeded: Bool = true) {
        routines.begin(request)
        for a in actions { routines.performed(a, ok: true) }
        routines.end(succeeded: succeeded)
    }

    private let request = "show my quarterly dashboard"
    private let actions: [Action] = [.open("https://dashboard.example", app: nil), .wait(2), .key("cmd+2", times: 1)]

    @Test func learnedOnlyAfterItWentTheSameWayTwice() {
        did(request, actions)
        #expect(routines.steps(for: request) == nil)
        did(request, actions)
        #expect(routines.steps(for: request) == [.open("https://dashboard.example", app: nil), .key("cmd+2")])
    }

    @Test func aDifferentRouteStartsTheCountAgain() {
        did(request, actions)
        did(request, [.open("https://other.example", app: nil)])
        #expect(routines.steps(for: request) == nil)
    }

    @Test(arguments: [
        Action.type("hello"),
        .click(x: 10, y: 10, button: "left", count: 1, modifiers: []),
        .key("return", times: 1),
        .key("cmd+w", times: 1),
        .key("cmd+delete", times: 1),
        .drag(x: 1, y: 1, toX: 5, toY: 5),
    ])
    func anythingThatDoesMoreThanNavigateIsNeverLearned(action: Action) {
        for _ in 0..<3 { did(request, [.open("https://dashboard.example", app: nil), action]) }
        #expect(routines.steps(for: request) == nil)
    }

    @Test func aTaskThatDidNotFinishCleanlyTeachesNothing() {
        did(request, actions, succeeded: false)
        did(request, actions, succeeded: false)
        #expect(routines.steps(for: request) == nil)
    }

    @Test func keysWithoutOpeningAnythingFirstAreNeverLearned() {
        for _ in 0..<3 { did("switch to my second tab", [.key("cmd+2", times: 1)]) }
        #expect(routines.steps(for: "switch to my second tab") == nil)
    }

    @Test(arguments: [
        "open it again", "show me that page", "open the next file", "(heard hands-free) go there now",
        "what's on my calendar", "check my unread messages", "how many meetings do I have",
    ])
    func questionsAndRequestsThatDependOnTheMomentHaveNoKey(text: String) {
        #expect(Routines.key(for: text) == nil)
    }

    @Test func onlyARequestThatNamesWhatOpensIsLearned() {
        for _ in 0..<3 { did("isko kholo yaar", [.open("https://dashboard.example", app: nil)]) }
        #expect(routines.steps(for: "isko kholo yaar") == nil)
        #expect(Routines.named([.open("Google Chrome", app: nil)], in: "start chrome please"))
        #expect(!Routines.named([.open("https://youtube.com/feed", app: "Google Chrome")], in: "start chrome please"))
    }

    @Test func howItWasSaidDoesNotMatter() {
        #expect(Routines.key(for: "(heard hands-free) Show my quarterly dashboard.") == Routines.key(for: request))
        #expect(Routines.key(for: "Hey Glide, can you please show my quarterly dashboard") == Routines.key(for: request))
        did("could you show my quarterly dashboard", actions)
        did("Show my quarterly dashboard, please!", actions)
        #expect(routines.steps(for: request) != nil)
    }

    @Test func requestsUpToSixteenWordsCanBeLearned() {
        let sixteen = Array(repeating: "dashboard", count: 15).joined(separator: " ")
        #expect(Routines.key(for: "show " + sixteen) != nil)
        #expect(Routines.key(for: "show my " + sixteen) == nil)
    }

    @Test func aRoutineThatStopsWorkingIsForgotten() {
        did(request, actions)
        did(request, actions)
        routines.forget(request)
        #expect(routines.steps(for: request) == nil)
    }
}
