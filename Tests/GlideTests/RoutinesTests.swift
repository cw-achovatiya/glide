import Foundation
import Testing
@testable import Glide

private final class SilentSystem: NativeSystem {
    func open(_ target: String) async throws {}
    func openURL(_ url: URL) async -> Bool { true }
    func frontmostBundleID() async -> String? { nil }
    func run(_ tool: String, _ arguments: [String], timeout: Double) async -> String? { "" }
    func press(_ combo: String, layoutAware: Bool) async throws {}
    func spotlight(_ words: [String], limit: Int, within seconds: Double) async -> [String] { [] }
    func fileExists(_ path: String) -> Bool { false }
}

final class RoutinesTests {
    private let url: URL
    private let routines: Routines

    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("routines-\(UUID().uuidString).json")
        routines = Routines(url: url)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    private func did(_ request: String, _ actions: [Action], succeeded: Bool = true) {
        routines.begin(request)
        for a in actions { routines.performed(a, ok: true) }
        routines.end(succeeded: succeeded)
    }

    private let request = "show my quarterly dashboard"
    private let actions: [Action] = [.open("https://dashboard.example", app: nil), .wait(2), .key("cmd+2", times: 1)]

    @Test func aDamagedFileIsPutAsideNotWrittenOver() throws {
        let damaged = Data("{\"half".utf8)
        try damaged.write(to: url)
        did(request, actions)
        did(request, actions)
        #expect(routines.steps(for: request) != nil)
        let copies = DamagedFile.copies(of: url)
        defer { copies.forEach { try? FileManager.default.removeItem(at: $0) } }
        #expect(copies.count == 1)
        #expect(try copies.first.map { try Data(contentsOf: $0) } == damaged)
    }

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
        "summarize techcrunch", "list the techcrunch headlines", "open techcrunch and summarise it", "play music on spotify",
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

    @Test func aRequestThatAlsoNeededASystemStepIsNeverLearned() async {
        let asked = "open spotify and set volume to 50"
        for _ in 0..<3 {
            routines.begin(asked)
            routines.performed(.open("Spotify", app: nil), ok: true)
            _ = await NativeExecutor(system: SilentSystem(), scrolls: ScrollMemoryStore(), routines: routines).run(.setVolume(percent: 50))
            routines.end(succeeded: true)
        }
        #expect(routines.steps(for: asked) == nil)
    }

    /// Another program can write the file, and its steps would run without the safety gate.
    @Test func aStepThatDoesMoreThanNavigateIsNotReplayedFromTheFile() throws {
        func write(_ key: String) throws {
            let steps = try JSONEncoder().encode([Routines.Step.open("https://dashboard.example", app: nil), .key(key)])
            try Data("{\"\(request)\":{\"seen\":2,\"steps\":\(String(decoding: steps, as: UTF8.self))}}".utf8).write(to: url)
        }
        try write("cmd+2")
        #expect(routines.steps(for: request)?.count == 2)
        try write("return")
        #expect(routines.steps(for: request) == nil)
    }

    @Test func aRoutineThatStopsWorkingIsForgotten() {
        did(request, actions)
        did(request, actions)
        routines.forget(request)
        #expect(routines.steps(for: request) == nil)
    }
}
