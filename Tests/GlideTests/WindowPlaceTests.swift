import CoreGraphics
import Foundation
import Testing
@testable import Glide

private func win(_ app: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 800, _ h: CGFloat = 600, number: Int = 0) -> PlacedWindow {
    PlacedWindow(pid: 100 + pid_t(abs(app.hashValue % 1000)), number: number == 0 ? Int(x * 1000 + y) : number, app: app,
                 frame: CGRect(x: x, y: y, width: w, height: h))
}

struct WindowPlaceParserTests {
    private func parse(_ text: String) -> NativeAction? {
        NativeParser.parse(text, apps: [], scroll: ScrollMemory(), autoScrolling: false)
    }

    @Test(arguments: [
        ("go to the window on the left", WindowPlace.sideOfFront(.left)),
        ("go to the window on the right", .sideOfFront(.right)),
        ("switch to the app on the left side", .sideOfFront(.left)),
        ("go to the window on the top", .sideOfFront(.top)),
        ("go to the top window", .extreme(.top)),
        ("switch to the bottom window", .extreme(.bottom)),
        ("the left window", .extreme(.left)),
        ("focus the right app", .extreme(.right)),
        ("go to the app above Claude", .beside(.top, app: ["claude"])),
        ("go to the app below the Claude window", .beside(.bottom, app: ["claude"])),
        ("switch to the window next to Chrome", .beside(nil, app: ["chrome"])),
        ("the window to the left of Safari", .beside(.left, app: ["safari"])),
        ("the window right of google chrome", .beside(.right, app: ["google", "chrome"])),
    ] as [(String, WindowPlace)])
    func places(text: String, place: WindowPlace) {
        #expect(parse(text) == .focusWindow(place))
    }

    @Test(arguments: [
        "close the window on the left", "quit the app above Claude", "go to the window on the left and close it",
        "delete the top window", "go to the window above", "go to the window next to", "go to the window on the middle",
        "go to the window on the left then type hello", "the window", "left window", "go to the window above the left window",
        "go to the window on the left of the thing next to it",
    ])
    func notAPlace(text: String) {
        #expect(parse(text) == nil)
    }

    @Test func openingAnAppByNameIsStillOpen() {
        #expect(NativeParser.parse("go to notes", apps: ["Notes"], scroll: ScrollMemory(), autoScrolling: false) == .open(target: "Notes"))
    }
}

struct WindowPlacementTests {
    private let claude = win("Claude", 0, 0, 960, 1080)
    private let chrome = win("Google Chrome", 960, 0, 960, 1080)

    @Test func theNeighbourOfTheFrontWindow() {
        let windows = [chrome, claude]
        #expect(WindowPlacement.resolve(.sideOfFront(.left), in: windows) == claude)
        #expect(WindowPlacement.resolve(.sideOfFront(.right), in: windows) == nil)
        #expect(WindowPlacement.resolve(.sideOfFront(.top), in: windows) == nil)
    }

    @Test func theEdgeWindow() {
        #expect(WindowPlacement.resolve(.extreme(.left), in: [chrome, claude]) == claude)
        #expect(WindowPlacement.resolve(.extreme(.right), in: [chrome, claude]) == chrome)
        #expect(WindowPlacement.resolve(.extreme(.top), in: [chrome, claude]) == nil)
    }

    @Test func oneWindowIsNeverAnAnswer() {
        #expect(WindowPlacement.resolve(.extreme(.left), in: [claude]) == nil)
        #expect(WindowPlacement.resolve(.sideOfFront(.left), in: []) == nil)
    }

    @Test func nearestWinsAmongSeveral() {
        let far = win("Notes", 0, 0, 400, 400)
        let near = win("Mail", 500, 0, 400, 400)
        let front = win("Safari", 1000, 0, 400, 400)
        #expect(WindowPlacement.resolve(.sideOfFront(.left), in: [front, far, near]) == near)
        #expect(WindowPlacement.resolve(.extreme(.left), in: [front, near, far]) == far)
    }

    @Test func aTieIsNotGuessed() {
        let front = win("Safari", 1000, 400, 400, 400)
        let up = win("Notes", 400, 0, 400, 400)
        let down = win("Mail", 400, 800, 400, 400)
        #expect(WindowPlacement.resolve(.sideOfFront(.left), in: [front, up, down]) == nil)
        let sameEdge = [win("A", 0, 0, 400, 400), win("B", 0, 500, 400, 400), front]
        #expect(WindowPlacement.resolve(.extreme(.left), in: sameEdge) == nil)
    }

    @Test func aNarrowLeadIsATieAndAClearLeadIsNot() {
        let front = win("Safari", 1000, 0, 400, 400)
        let a = win("Notes", 400, 0, 400, 400)
        let nearly = win("Mail", 410, 0, 400, 400)
        #expect(WindowPlacement.resolve(.extreme(.left), in: [front, a, nearly]) == nil)
        let clear = win("Mail", 450, 0, 400, 400)
        #expect(WindowPlacement.resolve(.extreme(.left), in: [front, a, clear]) == a)
    }

    @Test func windowsPiledOnTopOfEachOtherAreNotOnASide() {
        let front = win("Safari", 100, 100, 800, 600)
        let behind = win("Notes", 105, 100, 800, 600)
        #expect(WindowPlacement.resolve(.sideOfFront(.left), in: [front, behind]) == nil)
        #expect(WindowPlacement.resolve(.sideOfFront(.right), in: [front, behind]) == nil)
    }

    @Test func aboveAndBelowAnApp() {
        let terminal = win("Terminal", 0, 0, 1920, 400)
        let claude = win("Claude", 0, 400, 1920, 400)
        let notes = win("Notes", 0, 800, 1920, 280)
        let windows = [claude, terminal, notes]
        #expect(WindowPlacement.resolve(.beside(.top, app: ["claude"]), in: windows) == terminal)
        #expect(WindowPlacement.resolve(.beside(.bottom, app: ["claude"]), in: windows) == notes)
        #expect(WindowPlacement.resolve(.beside(.top, app: ["terminal"]), in: windows) == nil)
    }

    @Test func nextToHasNoSideButNeedsOneClearAnswer() {
        let a = win("Claude", 0, 0, 400, 400)
        let chrome = win("Google Chrome", 500, 0, 400, 400)
        let far = win("Notes", 2000, 0, 400, 400)
        #expect(WindowPlacement.resolve(.beside(nil, app: ["chrome"]), in: [far, chrome, a]) == a)
        let both = win("Mail", 1000, 0, 400, 400)
        #expect(WindowPlacement.resolve(.beside(nil, app: ["chrome"]), in: [a, chrome, both]) == nil)
    }

    @Test func anUnknownOrDoubledAppIsUnresolved() {
        let c1 = win("Google Chrome", 0, 0, 400, 400), c2 = win("Google Chrome", 500, 0, 400, 400), notes = win("Notes", 1000, 0, 400, 400)
        #expect(WindowPlacement.resolve(.beside(nil, app: ["chrome"]), in: [c1, c2, notes]) == nil)
        #expect(WindowPlacement.resolve(.beside(nil, app: ["slack"]), in: [c1, notes]) == nil)
    }

    @Test func twoDisplaysSideBySide() {
        let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let second = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
        let onMain = win("Claude", 200, 200, 800, 600)
        let onSecond = win("Google Chrome", 2300, 200, 800, 600)
        #expect(WindowPlacement.resolve(.sideOfFront(.right), in: [onMain, onSecond]) == onSecond)
        #expect(WindowPlacement.resolve(.extreme(.left), in: [onSecond, onMain]) == onMain)
        let both = WindowPlacement.onAllowedDisplays([onMain, onSecond], displays: [main, second])
        #expect(both == [onMain, onSecond])
        // The second display is switched off for Glide: its window cannot be chosen, even as an answer to "right".
        let allowed = WindowPlacement.onAllowedDisplays([onMain, onSecond], displays: [main])
        #expect(allowed == [onMain])
        #expect(WindowPlacement.resolve(.sideOfFront(.right), in: allowed) == nil)
    }

    @Test func aDisplayAboveAnother() {
        let upper = win("Claude", 100, -900, 800, 600)
        let lower = win("Google Chrome", 100, 200, 800, 600)
        #expect(WindowPlacement.resolve(.extreme(.top), in: [lower, upper]) == upper)
        #expect(WindowPlacement.resolve(.sideOfFront(.top), in: [lower, upper]) == upper)
    }

    @Test func noKnownDisplayKeepsNothing() {
        #expect(WindowPlacement.onAllowedDisplays([claude], displays: []).isEmpty)
    }
}

private final class PlaceSystem: NativeSystem {
    var windows: [PlacedWindow] = []
    var raised: [PlacedWindow] = []
    var commands: [AutoScrollCommand] = []
    var raiseFails = false

    func open(_ target: String) async throws {}
    func openURL(_ url: URL) async -> Bool { true }
    func frontmostBundleID() async -> String? { nil }
    func run(_ tool: String, _ arguments: [String], timeout: Double) async -> String? { nil }
    func press(_ combo: String, layoutAware: Bool) async throws {}
    func spotlight(_ words: [String], limit: Int, within seconds: Double) async -> [String] { [] }
    func fileExists(_ path: String) -> Bool { false }
    func scroll(dy: Double) async throws -> Bool { true }

    func placedWindows() async -> [PlacedWindow] { windows }
    func raise(_ window: PlacedWindow) async throws {
        if raiseFails { throw GlideError("did not come to the front") }
        raised.append(window)
    }
    func autoScroll(_ command: AutoScrollCommand) async throws -> String {
        commands.append(command)
        return "ok"
    }
}

struct PlaceExecutorTests {
    @Test func focusesTheResolvedWindowAndNothingElse() async {
        let system = PlaceSystem()
        let left = win("Claude", 0, 0, 960, 1080), right = win("Google Chrome", 960, 0, 960, 1080)
        system.windows = [right, left]
        let result = await NativeExecutor(system: system).run(.focusWindow(.sideOfFront(.left)))
        #expect(result.ok)
        #expect(result.message == "Switched to Claude")
        #expect(system.raised == [left])
    }

    @Test func anUnresolvedPlaceFailsSoTheModelTakesOver() async {
        let system = PlaceSystem()
        system.windows = [win("Claude", 0, 0, 960, 1080), win("Google Chrome", 960, 0, 960, 1080)]
        let result = await NativeExecutor(system: system).run(.focusWindow(.extreme(.top)))
        #expect(!result.ok)
        #expect(system.raised.isEmpty)
    }

    @Test func aRaiseThatFailsFails() async {
        let system = PlaceSystem()
        system.raiseFails = true
        system.windows = [win("Claude", 0, 0, 960, 1080), win("Google Chrome", 960, 0, 960, 1080)]
        #expect(await !NativeExecutor(system: system).run(.focusWindow(.extreme(.right))).ok)
    }

    @Test func slowScrollCommandsReachTheSystem() async {
        let system = PlaceSystem()
        let result = await NativeExecutor(system: system).run(.autoScroll(.faster))
        #expect(result.ok)
        #expect(system.commands == [.faster])
    }

    @Test func aManualScrollKeyOrClickEndsASlowScrollFirst() async {
        let system = PlaceSystem()
        let executor = NativeExecutor(system: system, scrolls: ScrollMemoryStore())
        _ = await executor.run(.scroll(dy: 100))
        _ = await executor.run(.key(combo: "cmd+t"))
        _ = await executor.run(.setVolume(percent: 5))
        #expect(system.commands == [.stop, .stop])
    }
}
