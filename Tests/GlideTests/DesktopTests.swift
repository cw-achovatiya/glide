import AppKit
import Testing
@testable import Glide

struct DesktopTests {
    private let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func anElementIsListedByThePartOfItThatShows() {
        // A tall text area in a scroll view: its middle is far below the window.
        let tall = ElementReader.pixels(CGRect(x: 100, y: 100, width: 400, height: 5000), clip: CGRect(x: 0, y: 0, width: 1000, height: 700),
                                        bounds: screen, scale: 0.5)
        #expect(tall == CGRect(x: 50, y: 50, width: 200, height: 300))
        // Scrolled away, all but a sliver.
        #expect(ElementReader.pixels(CGRect(x: 100, y: 697, width: 80, height: 30), clip: CGRect(x: 0, y: 0, width: 1000, height: 700),
                                     bounds: screen, scale: 1) == nil)
        #expect(ElementReader.pixels(CGRect(x: 100, y: 900, width: 80, height: 30), clip: screen, bounds: screen, scale: 1) == nil)
    }

    @Test func keysNeverGoToGlideItself() {
        #expect(MacDesktop.keysGoToGlide(front: getpid(), glideIsKey: false))
        #expect(MacDesktop.keysGoToGlide(front: 1, glideIsKey: true))
        #expect(!MacDesktop.keysGoToGlide(front: 1, glideIsKey: false))
    }

    @Test func nothingIsDoneWhileTheMacIsLocked() async {
        #expect(!MacDesktop.usable(["CGSSessionScreenIsLocked": true]))
        #expect(!MacDesktop.usable([kCGSessionOnConsoleKey as String: false]))
        #expect(MacDesktop.usable([kCGSessionOnConsoleKey as String: true]))
        #expect(MacDesktop.usable(nil))
        let desktop = MacDesktop()
        desktop.sessionUsable = { false }
        await #expect(throws: GlideError.self) { try await desktop.perform(.wait(0)) }
    }

    private func sleeper() throws -> (Process, Pipe) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["20"]
        p.standardOutput = pipe
        try p.run()
        return (p, pipe)
    }

    @Test func aCommandThatHangsIsGivenUpOn() async throws {
        let (p, pipe) = try sleeper()
        let began = Date()
        #expect(await MacDesktop.output(of: p, pipe, within: 0.3) == nil)
        #expect(Date().timeIntervalSince(began) < 5)
        #expect(await TestSetup.until(3) { !p.isRunning })
    }

    @Test func stoppingTheTaskEndsTheCommand() async throws {
        let (p, pipe) = try sleeper()
        let began = Date()
        let opening = Task { await MacDesktop.output(of: p, pipe, within: 15) }
        try await Task.sleep(nanoseconds: 100_000_000)
        opening.cancel()
        _ = await opening.value
        #expect(Date().timeIntervalSince(began) < 5)
    }

    @Test func aDocumentIsNotAProgramWhateverItsPermissions() throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func file(_ name: String) throws -> String {
            let path = dir.appendingPathComponent(name).path
            try #require(FileManager.default.createFile(atPath: path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o755]))
            return path
        }
        #expect(!MacDesktop.runsProgram(try file("report.pdf"), isDirectory: false))
        #expect(MacDesktop.runsProgram(try file("tool"), isDirectory: false))
        #expect(MacDesktop.runsProgram(try file("setup.command"), isDirectory: false))
        #expect(!MacDesktop.runsProgram(dir.path, isDirectory: true))
        #expect(MacDesktop.runsProgram("/Volumes/USB/Thing.app", isDirectory: true))
        #expect(!MacDesktop.runsProgram("/Applications/Safari.app", isDirectory: true))
    }

    @Test func eachCharacterHasItsKeyOnTheUsersLayout() {
        let azerty = KeyboardLayoutTests.layout(plain: [0: "q", 12: "a", 18: "&"], shifted: [18: "1"])
        #expect(Keys.stroke(for: "a", layout: azerty) == KeyboardLayout.Key(code: 12, shift: false))
        #expect(Keys.stroke(for: "A", layout: azerty) == KeyboardLayout.Key(code: 12, shift: true))
        #expect(Keys.stroke(for: "1", layout: azerty) == KeyboardLayout.Key(code: 18, shift: true))
        #expect(Keys.stroke(for: " ", layout: azerty) == KeyboardLayout.Key(code: 49, shift: false))
        #expect(Keys.stroke(for: "😀", layout: azerty) == nil)
    }

    /// The events of a drag from 0,0 to 100,0 that is stopped after `pauses` waits; nil runs it to its end.
    private func drag(stoppedAfter pauses: Int?) async -> (finished: Bool, events: [(type: CGEventType, at: CGPoint)]) {
        var events: [(type: CGEventType, at: CGPoint)] = []
        var waited = 0
        let finished = await MacDesktop.drag(from: .zero, to: CGPoint(x: 100, y: 0), stopped: { pauses.map { waited >= $0 } ?? false },
                                             pause: { _ in waited += 1 }) { events.append(($0, $1)) }
        return (finished, events)
    }

    @Test(arguments: [2, 8, 34])
    func aStoppedDragIsLetGoWhereItStarted(pauses: Int) async {
        let (finished, events) = await drag(stoppedAfter: pauses)
        #expect(!finished)
        #expect(events.last?.type == .leftMouseUp)
        #expect(events.last?.at == .zero)
        #expect(events.dropLast().last?.at == .zero)
    }

    @Test func aDragStoppedBeforeItsPressPressesNothing() async {
        let (finished, events) = await drag(stoppedAfter: 1)
        #expect(!finished)
        #expect(events.map(\.type) == [.mouseMoved])
    }

    @Test func aDragLeftAloneDropsAtItsEnd() async {
        let (finished, events) = await drag(stoppedAfter: nil)
        #expect(finished)
        #expect(events.last?.type == .leftMouseUp)
        #expect(events.last?.at == CGPoint(x: 100, y: 0))
    }

    @Test func aClickCountsAsLandedWhereItsFieldTookTheKeyboard() async {
        let spot = CGPoint(x: 50, y: 50)
        let here = CGRect(x: 0, y: 0, width: 100, height: 100), away = CGRect(x: 300, y: 300, width: 10, height: 10)
        #expect(await MacDesktop.focusLanded(at: spot, within: 0) { ("AXGroup", here) })
        #expect(await MacDesktop.focusLanded(at: spot, within: 0) { ("AXTextArea", away) })
        #expect(await MacDesktop.focusLanded(at: spot, within: 0) { nil })
        #expect(await !MacDesktop.focusLanded(at: spot, within: 0) { ("AXOutline", away) })
        var reads = 0
        #expect(await MacDesktop.focusLanded(at: spot, within: 60) {
            reads += 1
            return reads < 3 ? ("AXOutline", away) : ("AXGroup", here)
        })
    }

    @Test func aLauncherCanTakeTheKeyboardButASavePanelIsPartOfItsApp() {
        #expect(MacDesktop.takesKeyboard("com.raycast.macos", from: "com.apple.TextEdit"))
        #expect(!MacDesktop.takesKeyboard("com.apple.TextEdit", from: "com.apple.TextEdit"))
        #expect(!MacDesktop.takesKeyboard("com.apple.appkit.xpc.openAndSavePanelService", from: "com.apple.TextEdit"))
        #expect(!MacDesktop.takesKeyboard(nil, from: "com.apple.TextEdit"))
    }

    @Test func aScreenThatHasNotReactedYetIsNotStill() {
        let click = Date(timeIntervalSince1970: 1000)
        let acted = (at: click, cap: 1.0)
        let before = click.addingTimeInterval(-5)
        #expect(!MacDesktop.isStill(at: click.addingTimeInterval(0.3), lastChange: before, acted: acted))
        // Nothing came of it.
        #expect(MacDesktop.isStill(at: click.addingTimeInterval(1.01), lastChange: before, acted: acted))
        let reaction = click.addingTimeInterval(0.9)
        #expect(!MacDesktop.isStill(at: reaction.addingTimeInterval(0.2), lastChange: reaction, acted: acted))
        #expect(MacDesktop.isStill(at: reaction.addingTimeInterval(0.26), lastChange: reaction, acted: acted))
        #expect(MacDesktop.isStill(at: click, lastChange: before, acted: nil))
    }

    @Test func aTabOrAnInputMethodMeansPasting() {
        #expect(!Typing.pastes("hello", byKeys: false, inputMethod: false))
        #expect(Typing.pastes("a\tb", byKeys: false, inputMethod: false))
        #expect(Typing.pastes("a\tb", byKeys: true, inputMethod: false))
        #expect(Typing.pastes("hello", byKeys: false, inputMethod: true))
        #expect(!Typing.pastes("héllo, a much longer text than thirty", byKeys: true, inputMethod: false))
    }

    @Test(arguments: [false, true])
    func typingThatIsCutShortSaysHowMuchArrived(byKeys: Bool) async {
        var checks = 0, sent = ""
        await #expect {
            // 16 characters go between two checks either way.
            try await Typing.send("0123456789abcdefghij", byKeys: byKeys, layout: nil, focus: {
                checks += 1
                if checks > 1 { throw GlideError("Focus is on Mail, so nothing was typed. Click first.") }
            }, pause: { _ in }) { _, _, units, down in
                if down { sent += String(decoding: units, as: UTF16.self) }
            }
        } throws: { error in
            error.localizedDescription == "Only the first 16 of 20 characters were typed, the rest was not. Focus is on Mail. Click first. Look before typing again."
        }
        #expect(sent == "0123456789abcdef")
    }

    @Test func typingThatNeverStartedKeepsItsReason() async {
        await #expect {
            try await Typing.send("hi", byKeys: false, layout: nil, focus: { throw GlideError("so nothing was typed") }, pause: { _ in }) { _, _, _, _ in }
        } throws: { $0.localizedDescription == "so nothing was typed" }
    }

    @Test func arrowAndFunctionKeysCarryTheirHardwareFlags() throws {
        #expect(Keys.hardwareFlags(for: try Keys.parse("left").0) == [.maskSecondaryFn, .maskNumericPad])
        #expect(Keys.hardwareFlags(for: try Keys.parse("f11").0) == .maskSecondaryFn)
        #expect(Keys.hardwareFlags(for: try Keys.parse("pagedown").0) == .maskSecondaryFn)
        #expect(Keys.hardwareFlags(for: try Keys.parse("return").0) == [])
        // The safety checks read what parse returns.
        #expect(try Keys.parse("ctrl+left").1 == .maskControl)
    }

    @Test(arguments: [("super+c", "cmd+c"), ("Page_Up", "pageup"), ("Prior", "pageup"), ("KP_Enter", "return"), ("shift+KP_7", "shift+7"),
                      ("Arrow_Left", "left"), ("cmd++", "cmd++"), ("cmd+shift+T", "cmd+shift+T")])
    func keyNamesOfOtherToolsAreUnderstood(given: String, ours: String) throws {
        #expect(Keys.canonical(given) == ours)
        _ = try Keys.parse(ours, layout: nil)
    }

    @Test func aKeypadEnterIsASubmit() {
        #expect(CarefulDesktop.submits(Keys.canonical("KP_Enter")))
    }

    @Test func onlyAnAnswerThatProvesNothingRanLeadsToASecondPress() {
        for result in [AXError.success, .cannotComplete, .failure, .noValue, .attributeUnsupported] { #expect(SilentPress.delivered(result)) }
        for result in [AXError.actionUnsupported, .notImplemented, .illegalArgument, .invalidUIElement, .apiDisabled] { #expect(!SilentPress.delivered(result)) }
    }

    @Test func onlyAnUnconfirmedPressRaisesDoubt() {
        for (result, unsure) in [(AXError.success, false), (.cannotComplete, true), (.actionUnsupported, false)] {
            let doubt = ActionOption.Doubt()
            ActionOption.$doubt.withValue(doubt) { _ = SilentPress.took(result) }
            #expect(doubt.raised == unsure)
        }
    }

    @Test func aWideScreenGetsALargerPictureAndAnOrdinaryOneDoesNot() {
        func frame(_ width: Double, _ height: Double) -> CGSize {
            let k = frameScale(for: CGSize(width: width, height: height))
            return CGSize(width: width * k, height: height * k)
        }
        #expect(abs(frame(1440, 900).width - 1024) < 1)
        #expect(abs(frame(1920, 1080).width - 1024) < 1)
        #expect(frame(1000, 700).width == 1000)
        #expect(abs(frame(3440, 1440).width - 1568) < 1)
        #expect(abs(frame(5120, 1440).width - 1568) < 1)
        // A 6K display would go past what Claude takes without shrinking it.
        let big = frame(3008, 1692)
        #expect(big.width * big.height < 1_101_000)
        #expect(frameScale(for: .zero) == 1)
    }

    @Test func anAppIsFoundByItsNameInEitherLanguage() {
        let shown = ["Rechner", "Notizen", "Code"], files = ["Calculator", "Notes", "Visual Studio Code"]
        #expect(MacDesktop.index(of: "notes", shown: shown, files: files) == 1)
        #expect(MacDesktop.index(of: "Notizen", shown: shown, files: files) == 1)
        #expect(MacDesktop.index(of: "studio", shown: shown, files: files) == 2)
        #expect(MacDesktop.index(of: "Mail", shown: shown, files: files) == nil)
    }

    @MainActor
    @Test func waitingForAClickEndsOnceAndWatchesNoMore() async {
        let box = CGRect(x: 100, y: 100, width: 50, height: 20)
        // Its own centers: the user can switch apps while the tests run.
        let center = NotificationCenter()
        func started() async -> (watch: ClickWatch, waiting: Task<ClickWatch.End, Never>) {
            let watch = ClickWatch(apps: center, system: center)
            let waiting = Task { await watch.wait(for: box, seconds: 60) }
            for _ in 0..<500 where !watch.isWatching { try? await Task.sleep(nanoseconds: 10_000_000) }
            return (watch, waiting)
        }
        let (watch, waiting) = await started()
        watch.clicked(at: CGPoint(x: 90, y: 110))
        #expect(watch.isWatching)
        watch.clicked(at: CGPoint(x: 93, y: 110))
        watch.finish(.timedOut)
        #expect(await waiting.value == .clicked)
        #expect(!watch.isWatching)

        let (stopped, task) = await started()
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(!stopped.isWatching)

        let (left, leaving) = await started()
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        #expect(await leaving.value == .moved)
        #expect(!left.isWatching)

        #expect(await ClickWatch(apps: center, system: center).wait(for: box, seconds: 0.05) == .timedOut)
    }

    @MainActor
    @Test func thePointersLabelStaysOnTheScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)
        #expect(GlidePointer.chipOffset(width: 200, tip: NSPoint(x: 500, y: 400), screen: screen) == CGPoint(x: 9, y: -37))
        #expect(GlidePointer.chipOffset(width: 200, tip: NSPoint(x: 950, y: 400), screen: screen) == CGPoint(x: -209, y: -37))
        #expect(GlidePointer.chipOffset(width: 200, tip: NSPoint(x: 500, y: 10), screen: screen) == CGPoint(x: 9, y: 8))
    }
}
