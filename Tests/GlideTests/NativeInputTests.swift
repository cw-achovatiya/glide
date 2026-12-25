import CoreGraphics
import Foundation
import Testing
@testable import Glide

private final class FakeClock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_000_000)
    func advance(_ seconds: TimeInterval) { date.addTimeInterval(seconds) }
}

private func memory(after dy: Double?, clock: FakeClock) -> ScrollMemory {
    var m = ScrollMemory()
    m.now = { clock.date }
    if let dy { m.note(dy) }
    return m
}

struct NativeScrollTests {
    @Test(arguments: [
        ("scroll down", 400.0), ("scroll up", -400.0), ("scroll", nil), ("scroll down a little", 150.0),
        ("scroll up a bit", -150.0), ("scroll down a little bit", 150.0), ("scroll down a lot", 900.0),
        ("scroll up a lot", -900.0), ("scroll a lot", 900.0), ("please scroll down", 400.0),
    ] as [(String, Double?)])
    func scrollAmounts(text: String, dy: Double?) {
        let m = memory(after: nil, clock: FakeClock())
        #expect(NativeParser.parse(text, apps: [], scroll: m) == dy.map { .scroll(dy: $0) })
    }

    @Test(arguments: [
        "scroll down and click login", "scroll down to the bottom", "scroll down 3 times", "scroll sideways",
        "scroll down a huge amount", "scroll it down",
    ])
    func scrollDoesNotCaptureLongerRequests(text: String) {
        #expect(NativeParser.parse(text, apps: [], scroll: memory(after: nil, clock: FakeClock())) == nil)
    }

    @Test func followUpsRepeatTheLastScrollWithinFifteenSeconds() {
        let clock = FakeClock()
        let m = memory(after: -400, clock: clock)
        clock.advance(15)
        #expect(NativeParser.parse("again", apps: [], scroll: m) == .scroll(dy: -400))
        #expect(NativeParser.parse("more", apps: [], scroll: m) == .scroll(dy: -400))
        #expect(NativeParser.parse("scroll again", apps: [], scroll: m) == .scroll(dy: -400))
        #expect(NativeParser.parse("a little more", apps: [], scroll: m) == .scroll(dy: -150))
        #expect(NativeParser.parse("a lot more", apps: [], scroll: m) == .scroll(dy: -900))
        clock.advance(0.5)
        #expect(NativeParser.parse("again", apps: [], scroll: m) == nil)
        #expect(NativeParser.parse("a little more", apps: [], scroll: m) == nil)
    }

    @Test func followUpsNeedAScrollFirst() {
        #expect(NativeParser.parse("again", apps: [], scroll: memory(after: nil, clock: FakeClock())) == nil)
    }

    @Test func aClockThatMovedBackIsTooOld() {
        let clock = FakeClock()
        let m = memory(after: 400, clock: clock)
        clock.advance(-5)
        #expect(m.recent == nil)
    }

    @Test func followUpsAreWholePhrasesOnly() {
        let m = memory(after: 400, clock: FakeClock())
        #expect(NativeParser.parse("more apps", apps: [], scroll: m) == nil)
        #expect(NativeParser.parse("again and again", apps: [], scroll: m) == nil)
    }
}

struct NativeKeyParseTests {
    @Test(arguments: [
        ("press command s", "cmd+s"), ("press command+s", "cmd+s"), ("press command plus shift plus z", "cmd+shift+z"),
        ("press enter", "return"), ("press escape", "escape"), ("press page down", "pagedown"), ("press page up", "pageup"),
        ("press option left", "alt+left"), ("press f5", "f5"), ("press control tab", "ctrl+tab"), ("press tab", "tab"),
        ("next tab", "ctrl+tab"), ("previous tab", "ctrl+shift+tab"), ("new tab", "cmd+t"), ("zoom in", "cmd+="),
        ("zoom out", "cmd+-"), ("copy", "cmd+c"), ("paste", "cmd+v"), ("undo", "cmd+z"), ("redo", "cmd+shift+z"),
        ("select all", "cmd+a"), ("Hey Glide, press command s please", "cmd+s"),
    ])
    func recognisesKeys(text: String, combo: String) {
        #expect(NativeParser.parse(text, apps: [], front: "com.apple.Safari") == .key(combo: combo))
    }

    @Test func aKeySaidByNameWorksInAnyAppButATabNeedsOneWithTabs() {
        #expect(NativeParser.parse("press command t", apps: [], front: "com.apple.mail") == .key(combo: "cmd+t"))
        #expect(NativeParser.parse("new tab", apps: [], front: "com.apple.mail") == nil)
    }

    @Test(arguments: [
        ("scroll down two pages", 2.0), ("scroll up 3 pages", -3), ("scroll down a page", 1), ("scroll down half a page", 0.5),
        ("scroll down 0 pages", nil), ("scroll down 6 pages", nil), ("scroll down two pages and stop", nil),
    ] as [(String, Double?)])
    func scrollsByPages(text: String, pages: Double?) {
        #expect(NativeParser.parse(text, apps: []) == pages.map(NativeAction.scrollPages))
    }

    @Test(arguments: [
        ("pause", MediaKey.playPause), ("Pause the music.", .playPause), ("next song", .next), ("agla gaana", .next),
        ("previous track", .previous), ("play the next song by Orbit", nil), ("resume", nil), ("next", nil),
    ] as [(String, MediaKey?)])
    func mediaKeys(text: String, key: MediaKey?) {
        #expect(NativeParser.parse(text, apps: [], autoScrolling: false) == key.map(NativeAction.media))
    }

    @Test func pauseStopsARunningScrollBeforeTheMusic() {
        #expect(NativeParser.parse("pause", apps: [], autoScrolling: true) == .autoScroll(.stop))
    }

    @Test(arguments: [
        "press send", "press", "press command", "press command s and enter", "press s", "press a", "press control c",
        "press command q", "press command w", "press command option escape", "press command command s",
        "press command s t", "press delete", "press the button", "press play", "copy that", "paste it",
        "press fn n", "press page", "press command f13",
    ])
    func rejectsWhatIsOutsideTheVocabulary(text: String) {
        #expect(NativeParser.parse(text, apps: []) == nil)
    }

    @Test(arguments: [("return", true), ("space", true), ("cmd+return", true), ("cmd+v", true), ("cmd+shift+v", true),
                      ("cmd+c", false), ("cmd+s", false), ("escape", false), ("pagedown", false), ("ctrl+tab", false)])
    func gateIsRequiredForSendingAndPasting(combo: String, needed: Bool) {
        #expect(NativeKeys.needsGate(combo) == needed)
    }
}

struct NativeNotificationTests {
    @Test(arguments: ["open notifications", "show the notification center", "open notification centre", "open the notifications"])
    func opensNotificationCenter(text: String) {
        #expect(NativeParser.parse(text, apps: []) == .notificationCenter)
    }

    @Test func settingsPageIsNotTheCenter() {
        #expect(NativeParser.parse("open notifications settings", apps: []) == .settingsPane("notifications"))
        #expect(NativeParser.parse("open notifications and mail", apps: []) == nil)
    }
}

struct NativeClickLabelTests {
    private func table(_ names: [(String, String)], truncated: Bool = false) -> ElementTable {
        let elements = names.enumerated().map { i, e in
            UIElement(id: i + 1, role: e.0, name: e.1, rect: CGRect(x: 10, y: CGFloat(i) * 30, width: 40, height: 20))
        }
        return ElementTable(app: "Orbit", elements: elements, truncated: truncated)
    }

    @Test(arguments: [
        ("click login", "login"), ("click on the login button", "login"), ("click sign in", "sign in"),
        ("Click the Next link", "next"),
    ])
    func parsesALabel(text: String, label: String) {
        #expect(NativeParser.parse(text, apps: []) == .clickLabel(label))
    }

    @Test(arguments: [
        "click", "click here", "click everything", "click login and sign up", "click right", "click close", "click delete",
        "click one two three four five", "click it", "double click login",
    ])
    func doesNotCaptureOtherRequests(text: String) {
        #expect(NativeParser.parse(text, apps: []) == nil)
    }

    @Test func exactlyOneMatchResolves() {
        let t = table([("button", "Login"), ("button", "Register"), ("text", "Login help")])
        #expect(NativeParser.uniqueElement(named: "login", in: t)?.id == 1)
    }

    @Test func partOfANameResolvesWhenAlone() {
        let t = table([("button", "Sign in with Apple"), ("button", "Register")])
        #expect(NativeParser.uniqueElement(named: "apple", in: t)?.id == 1)
    }

    @Test func twoMatchesNoMatchDisabledAndCutLists() {
        #expect(NativeParser.uniqueElement(named: "ok", in: table([("button", "OK"), ("button", "OK")])) == nil)
        #expect(NativeParser.uniqueElement(named: "ok", in: table([("button", "Cookies"), ("link", "Look")])) == nil)
        #expect(NativeParser.uniqueElement(named: "ok", in: table([("button", "Bookmarks")])) == nil, "part of a word is not the name")
        #expect(NativeParser.uniqueElement(named: "ghost", in: table([("button", "Login")])) == nil)
        var t = table([("button", "Login")])
        t.elements[0].enabled = false
        #expect(NativeParser.uniqueElement(named: "login", in: t) == nil)
        #expect(NativeParser.uniqueElement(named: "login", in: table([("button", "Login")], truncated: true)) == nil)
    }
}

private final class InputSystem: NativeSystem {
    var scrolls: [Double] = []
    var moves = true
    var pressed: [String] = []
    var clicked: [UIElement] = []
    var table: ElementTable?
    var pressError: Error?
    var ran: [(tool: String, arguments: [String], timeout: Double)] = []
    var hasClock = false

    func openNotificationCenter() async -> Bool { hasClock }
    func open(_ target: String) async throws {}
    func openURL(_ url: URL) async -> Bool { true }
    func frontmostBundleID() async -> String? { nil }
    func run(_ tool: String, _ arguments: [String], timeout: Double) async -> String? {
        ran.append((tool, arguments, timeout))
        return ""
    }
    func press(_ combo: String, layoutAware: Bool) async throws {}
    func spotlight(_ words: [String], limit: Int, within seconds: Double) async -> [String] { [] }
    func fileExists(_ path: String) -> Bool { false }
    func scroll(dy: Double) async throws -> Bool {
        scrolls.append(dy)
        return moves
    }
    func pageHeight() async throws -> Double { 1000 }
    func pressChecked(_ combo: String) async throws {
        if let pressError { throw pressError }
        pressed.append(combo)
    }
    func elements() async -> ElementTable? { table }
    func clickChecked(_ element: UIElement) async throws { clicked.append(element) }
}

struct NativeInputExecutorTests {
    @Test func scrollRunsAndRemembersSoAgainWorks() async {
        let system = InputSystem()
        let store = ScrollMemoryStore()
        let executor = NativeExecutor(system: system, scrolls: store)
        #expect(await executor.run(.scroll(dy: -150)).ok)
        #expect(system.scrolls == [-150])
        #expect(NativeParser.parse("again", apps: [], scroll: store.value) == .scroll(dy: -150))
    }

    @Test func aScrollThatMovedNothingSaysSoAndIsNotRepeated() async {
        let system = InputSystem()
        system.moves = false
        let store = ScrollMemoryStore()
        let result = await NativeExecutor(system: system, scrolls: store).run(.scroll(dy: 400))
        // A success: the model would only scroll the same thing again.
        #expect(result.ok)
        #expect(result.message == Instant.nothingMoved)
        #expect(store.value.recent == nil)
    }

    @Test func aPageIsMeasuredOnTheScreenAndCanBeRepeated() async {
        let system = InputSystem()
        let store = ScrollMemoryStore()
        #expect(await NativeExecutor(system: system, scrolls: store).run(.scrollPages(-2)).ok)
        #expect(system.scrolls == [-1700])
        #expect(NativeParser.parse("again", apps: [], scroll: store.value) == .scroll(dy: -1700))
    }

    @Test func anotherActionEndsTheFollowUp() async {
        let store = ScrollMemoryStore()
        let executor = NativeExecutor(system: InputSystem(), scrolls: store)
        _ = await executor.run(.scroll(dy: 400))
        _ = await executor.run(.open(target: "Orbit"))
        #expect(NativeParser.parse("again", apps: [], scroll: store.value) == nil)
    }

    @Test func aFailedScrollIsNotRemembered() async {
        let store = ScrollMemoryStore()
        let result = await NativeExecutor(system: NoInputSystem(), scrolls: store).run(.scroll(dy: 400))
        #expect(!result.ok)
        #expect(store.value.recent == nil)
    }

    @Test func keysGoThroughTheCheckedPath() async {
        let live = Gated(ActionTarget(app: "net.whatsapp.WhatsApp", role: "AXTextArea"))
        live.answer = false
        #expect(await NativeExecutor(system: live.system).run(.key(combo: "return")).message == "Okay, not done")
        #expect(live.asked.count == 1)
        #expect(live.keys.isEmpty)
        live.answer = true
        #expect(await NativeExecutor(system: live.system).run(.key(combo: "return")).ok)
        #expect(live.asked.count == 2)
        #expect(live.keys == [36])
    }

    @Test func aKeyIsNotPressedIntoGlidesOwnWindow() async {
        let live = Gated(ActionTarget(app: "com.apple.Notes", role: "AXTextArea"), frontmost: getpid())
        let result = await NativeExecutor(system: live.system).run(.key(combo: "cmd+s"))
        #expect(!result.ok)
        #expect(live.keys.isEmpty)
    }

    @Test func aKeyTheUserSaidIsPressedInACodeAppButNotOneOverheard() async throws {
        let terminal = ActionTarget(app: "com.apple.Terminal", role: "AXTextArea")
        let said = Gated(terminal, request: "(spoken) press r")
        for combo in ["r", "return", "cmd+k", "space"] { #expect(await NativeExecutor(system: said.system).run(.key(combo: combo)).ok, "\(combo)") }
        #expect(said.keys.count == 4)
        #expect(said.asked.isEmpty)
        let overheard = Gated(terminal, request: "(heard hands-free) press r")
        #expect(await NativeExecutor(system: overheard.system).run(.key(combo: "r")).ok == false)
        #expect(overheard.keys.isEmpty)
        let model = SafetyGate(probe: { _ in terminal }, askBeforeSending: { false }, ultraFree: { true })
        model.begin(request: "(spoken) press r")
        await #expect(throws: GlideError.self) { try await model.check(.key("r", times: 1), ask: { _ in true }) }
        #expect(throws: GlideError.self) { try NativeAction.fromTool(["do": "key", "combo": "r"]) }
    }

    @Test(arguments: [ConfirmAnswer.no, .noAnswer, .replaced])
    func aDeclinedKeyIsAnAnswerNotAFailure(answer: ConfirmAnswer) async {
        let system = InputSystem()
        system.pressError = GlideError(answer.refusal)
        let result = await NativeExecutor(system: system).run(.key(combo: "return"))
        #expect(result.ok)
        #expect(system.pressed.isEmpty)
    }

    @Test func aSystemWithoutTheCheckRefusesAndTheModelTakesOver() async {
        #expect(await NativeExecutor(system: NoInputSystem()).run(.key(combo: "cmd+v")).ok == false)
        #expect(await NativeExecutor(system: NoInputSystem()).run(.clickLabel("login")).ok == false)
    }

    @Test func clickRunsOnlyForExactlyOneMatch() async {
        let live = Gated(ActionTarget(app: "com.apple.mail", role: "AXButton", names: ["Send"]))
        func element(_ id: Int, _ name: String) -> UIElement {
            UIElement(id: id, role: "button", name: name, rect: CGRect(x: CGFloat(id) * 100, y: 0, width: 20, height: 20))
        }
        live.desktop.table = ElementTable(app: "Mail", elements: [element(1, "Send"), element(2, "Register")])
        #expect(await NativeExecutor(system: live.system).run(.clickLabel("send")).ok)
        #expect(live.asked.count == 1)
        #expect(live.desktop.clicks == [110])
        live.desktop.table = ElementTable(app: "Mail", elements: [element(1, "Send"), element(2, "Send")])
        #expect(await NativeExecutor(system: live.system).run(.clickLabel("send")).ok == false)
        live.desktop.table = nil
        #expect(await NativeExecutor(system: live.system).run(.clickLabel("send")).ok == false)
        #expect(live.asked.count == 1)
        #expect(live.desktop.clicks.count == 1)
    }

    @Test func notificationCenterUsesATimedScript() async {
        let system = InputSystem()
        #expect(await NativeExecutor(system: system).run(.notificationCenter).ok)
        #expect(system.ran.count == 1)
        #expect(system.ran.first?.tool == "/usr/bin/osascript")
        #expect(system.ran.first?.arguments.first == "-e")
        #expect(system.ran.first?.arguments.last?.contains(#"click menu bar item "Clock" of menu bar 1 of application process "ControlCenter""#) == true)
        #expect(system.ran.first?.timeout == 60, "macOS may first ask to allow control of System Events")
        let found = InputSystem()
        found.hasClock = true
        #expect(await NativeExecutor(system: found).run(.notificationCenter).ok)
        #expect(found.ran.isEmpty, "a second press would close it again")
    }
}

/// Uses the protocol's refusing defaults.
private final class NoInputSystem: NativeSystem {
    func open(_ target: String) async throws {}
    func openURL(_ url: URL) async -> Bool { true }
    func frontmostBundleID() async -> String? { nil }
    func run(_ tool: String, _ arguments: [String], timeout: Double) async -> String? { "" }
    func press(_ combo: String, layoutAware: Bool) async throws {}
    func spotlight(_ words: [String], limit: Int, within seconds: Double) async -> [String] { [] }
    func fileExists(_ path: String) -> Bool { false }
}

/// A desktop that only lists elements and records clicks, under the real `LiveSystem`.
final class TableDesktop: Desktop {
    var table: ElementTable?
    var clicks: [Double] = []
    func frame() async throws -> Data { Data() }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { Data() }
    func perform(_ action: Action) async throws {
        if case let .click(x, _, _, _, _) = action { clicks.append(x) }
    }
    func settle() async {}
    func context() async -> String { "" }
    func elements() async -> ElementTable? { table }
    func blocker(of id: Int, listed: UIElement) async -> String? { nil }
}

/// The real `LiveSystem` with a real `SafetyGate` that sees `target`, recording questions and posted keys.
final class GatedLiveSystem {
    let desktop = TableDesktop()
    let gate: SafetyGate
    var asked: [String] = []
    var answer = ConfirmAnswer.yes
    var keys: [CGKeyCode] = []
    private let frontmost: pid_t
    lazy var system = LiveSystem(desktop: desktop, gate: gate, ask: { [unowned self] in
        asked.append($0)
        return answer
    }, frontmost: { [frontmost] in frontmost }, post: { [unowned self] code, _ in keys.append(code) })

    init(_ target: ActionTarget, request: String = "(spoken) do it", frontmost: pid_t = 1) {
        gate = SafetyGate(probe: { _ in target }, askBeforeSending: { false }, ultraFree: { false })
        gate.begin(request: request)
        self.frontmost = frontmost
    }
}

private typealias Gated = GatedLiveSystem
