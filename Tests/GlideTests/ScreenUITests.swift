import AppKit
import Testing
@testable import Glide

/// The bar runs headless here: nothing shows on the screen or takes the keyboard.
@MainActor
struct InputBoxTests {
    private func open(_ text: String = "book a table") -> ScreenUI {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.showInput()
        ui.field.stringValue = text
        return ui
    }

    /// What the box holds the next time it opens.
    private func draft(_ ui: ScreenUI) -> String {
        ui.showInput()
        return ui.field.stringValue
    }

    @Test func theShortcutClosesTheBoxItOpenedAndKeepsTheDraft() {
        let ui = open()
        #expect(ui.typingInField)
        ui.toggleInput(working: false)
        #expect(!ui.typingInField)
        ui.closeInput()
        #expect(draft(ui) == "book a table")
    }

    @Test func theShortcutClosesTheBoxDuringATaskAndTheTaskBarComesBack() {
        let ui = open()
        ui.showWorking("Opening Mail")
        #expect(ui.typingInField, "a step never takes the field")
        ui.toggleInput(working: true)
        #expect(!ui.typingInField)
        #expect(ui.model.mode == .working)
        #expect(ui.model.text == "Opening Mail")
        #expect(draft(ui) == "book a table")
    }

    @Test func closingTheBoxDuringAPauseShowsThePausedBarAgain() {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.showWorking("Opening Mail")
        ui.showPaused("Paused")
        ui.showInput()
        ui.closeInput()
        #expect(ui.model.mode == .paused)
        #expect(ui.model.text == "Paused")
    }

    @Test func aBoxThatLostTheKeyboardCloses() {
        let ui = open()
        ui.inputLostKey()
        #expect(ui.typingInField, "the menu that opened it may still be closing")
        ui.inputLostKey(now: Date().addingTimeInterval(ScreenUI.openingGrace + 0.1))
        #expect(!ui.typingInField)
        #expect(draft(ui) == "book a table")
    }

    @Test func aSpaceChangeClosesTheBox() async {
        let ui = open()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        for _ in 0..<100 where ui.typingInField { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!ui.typingInField)
    }

    @Test func escClosesTheBoxAndReturnSendsIt() {
        let ui = open()
        _ = ui.control(ui.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        #expect(!ui.typingInField)
        #expect(draft(ui) == "book a table")
        var sent: [String] = []
        ui.onSubmit = { sent.append($0) }
        _ = ui.control(ui.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(sent == ["book a table"])
        #expect(!ui.typingInField)
        #expect(draft(ui) == "", "what was sent is not a draft")
    }

    @Test func askingForTheBoxAgainKeepsWhatIsTyped() {
        let ui = open()
        ui.showInput()
        #expect(ui.field.stringValue == "book a table")
    }

    @Test func holdingTheKeyToTalkAndSwitchingGlideOffBothCloseTheBox() {
        let talking = open()
        talking.showListening("Listening")
        #expect(talking.model.mode == .listening)
        #expect(draft(talking) == "book a table")
        let off = open()
        off.dropOffCapsule()
        #expect(!off.typingInField)
    }
}

/// The confirm card, headless: no key is watched and nothing shows.
@MainActor
struct ConfirmCardTests {
    private static let long = String(repeating: "git status && ls -la ~/Downloads | head -20; ", count: 40)

    private func asking(_ summary: String = "Send this?", canChange: Bool = true) async -> (ui: ScreenUI, answer: Task<ConfirmAnswer, Never>) {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.showWorking("Opening Mail")
        let answer = Task { await ui.confirm(summary, canChange: canChange) }
        for _ in 0..<200 where !ui.confirming { try? await Task.sleep(nanoseconds: 5_000_000) }
        return (ui, answer)
    }

    private func settle() async { try? await Task.sleep(nanoseconds: UInt64((ConfirmKey.settleTime + 0.1) * 1_000_000_000)) }

    @Test func aClickAlreadyOnItsWayDoesNotApprove() {
        #expect(!ScreenUI.mayApprove(shownAt: 100, pressedAt: 99.9, fullyShown: true))
        #expect(!ScreenUI.mayApprove(shownAt: 100, pressedAt: 100.1, fullyShown: true))
        #expect(!ScreenUI.mayApprove(shownAt: 100, pressedAt: 100.5, fullyShown: false))
        #expect(ScreenUI.mayApprove(shownAt: 100, pressedAt: 100.5, fullyShown: true))
    }

    @Test func theWholeQuestionIsSaid() async {
        let (ui, answer) = await asking(String(repeating: "word ", count: 45) + "to Priya")
        #expect(ui.reading.seenEnd, "short enough to fit the card")
        #expect(ui.announcer.last?.contains("to Priya") == true)
        ui.answer(.no)
        _ = await answer.value
    }

    @Test func aYesBegunBeforeTheCardDoesNotApproveIt() async {
        let before = ProcessInfo.processInfo.systemUptime
        let (ui, answer) = await asking()
        await settle()
        #expect(!ui.answerYes(since: before))
        #expect(ui.confirming)
        #expect(ui.answerYes(since: ProcessInfo.processInfo.systemUptime))
        #expect(await answer.value == .yes)
    }

    @Test func theButtonApprovesOnlyOnceTheCardHasSettled() async {
        let began = ProcessInfo.processInfo.systemUptime
        let (ui, answer) = await asking()
        // On a busy machine the card has already been up long enough by now, and a press would rightly count.
        if ProcessInfo.processInfo.systemUptime - began < ConfirmKey.settleTime {
            ui.allowPressed(nil)
            #expect(ui.confirming, "pressed as the card appeared")
        }
        await settle()
        ui.allowPressed(nil)
        #expect(!ui.confirming)
        #expect(await answer.value == .yes)
    }

    @Test func theRingAroundWhatIsAskedGoesWithTheAnswer() async throws {
        let screen = try #require(NSScreen.screens.first).frame
        for ending in [ConfirmAnswer.yes, .no, .noAnswer, .replaced] {
            let ui = ScreenUI(desktop: MacDesktop(), headless: true)
            let answer = Task {
                await SafetyGate.$askingAbout.withValue(CGRect(x: 100, y: 100, width: 80, height: 24)) { await ui.confirm("Send this?") }
            }
            #expect(await TestSetup.until(3) { ui.confirming })
            #expect(ui.askRing != nil)
            if ending == .replaced { ui.cancelConfirm() } else { ui.answer(ending) }
            #expect(ui.askRing == nil)
            #expect(await answer.value == ending)
        }
        #expect(ScreenUI.askedBox(CGRect(origin: .zero, size: screen.size), screens: [screen]) == nil, "a ring around everything points at nothing")
        #expect(ScreenUI.askedBox(CGRect(x: -9000, y: 0, width: 10, height: 10), screens: [screen]) == nil)
    }

    @Test func theCardMovesOffWhatItAsksAbout() {
        let area = NSRect(x: 0, y: 0, width: 1000, height: 800), card = NSRect(x: 300, y: 300, width: 400, height: 150)
        let button = NSRect(x: 450, y: 350, width: 80, height: 24)
        let moved = ScreenUI.clear(of: button, frame: card, in: area)
        #expect(!moved.intersects(button) && area.contains(moved))
        #expect(ScreenUI.clear(of: NSRect(x: 10, y: 10, width: 20, height: 20), frame: card, in: area) == card)
        #expect(ScreenUI.clear(of: nil, frame: card, in: area) == card)
    }

    @Test func onlyTheHandOverCardsOwnButtonsSayItIsDone() async {
        func waiting(_ seconds: Double = 60) async -> (ScreenUI, Task<HandOver, Never>) {
            let ui = ScreenUI(desktop: MacDesktop(), headless: true)
            let answer = Task { await ui.handOver("Type your password", seconds: seconds) }
            _ = await TestSetup.until(3) { ui.handingOver }
            return (ui, answer)
        }
        let (ui, done) = await waiting()
        ui.answer(.yes)
        #expect(ui.handingOver && !ui.confirming, "a yes is for questions")
        #expect(!ui.confirmKeys.decide(code: 36))
        ui.handOverDone()
        #expect(await done.value == .done)

        let (stopping, stopped) = await waiting()
        var stops = 0
        stopping.onStop = { stops += 1 }
        stopping.handOverStopped()
        #expect(await stopped.value == .stopped)
        #expect(stops == 1)

        let (next, dropped) = await waiting()
        next.beginTask()
        #expect(await dropped.value == .noAnswer)
        let (gone, cancelled) = await waiting()
        cancelled.cancel()
        #expect(await cancelled.value == .noAnswer)
        #expect(!gone.handingOver)
        #expect(await waiting(0.2).1.value == .noAnswer)
    }

    @Test func aLongQuestionCannotBeApprovedBeforeItsEndWasSeen() async {
        let (ui, answer) = await asking(Self.long)
        await settle()
        #expect(!ui.reading.seenEnd)
        ui.allowPressed(nil)
        ui.answer(.yes)
        #expect(ui.confirming, "not by the button, and not by saying yes")
        #expect(ui.confirmKeys.decide(code: 36), "Return reads on, and never reaches the app in front")
        #expect(ui.confirming)
        ui.reading.moved(text: CGRect(x: 0, y: -400, width: 300, height: 700), height: 300)
        ui.allowPressed(nil)
        #expect(ui.confirming, "the press that reached the end is not the answer")
        await settle()
        #expect(ui.confirmKeys.decide(code: 36))
        #expect(await answer.value == .yes)
    }

    @Test func aTextThatIsNotLaidOutYetIsNotRead() {
        let reading = ConfirmReading()
        reading.begin(overflows: true)
        reading.moved(text: .zero, height: 300)
        reading.moved(text: CGRect(x: 0, y: -100, width: 300, height: 700), height: 300)
        #expect(!reading.seenEnd)
        reading.moved(text: CGRect(x: 0, y: -400, width: 300, height: 700), height: 300)
        #expect(reading.seenEnd)
    }

    @Test func onlyAWholeCommandGetsABoxOfItsOwn() {
        let boxed = ConfirmBody.parts("Type this into an app that can run it? “echo “hi” && ls”")
        #expect(boxed.heading == "Type this into an app that can run it?")
        #expect(boxed.command == "echo “hi” && ls")
        for whole in ["Send this? (“Send”)", "Type this into an app that can run it? “ls” Then send it", "Type this into an app that can run it? “”"] {
            #expect(ConfirmBody.parts(whole).heading == whole && ConfirmBody.parts(whole).command == nil)
        }
    }

    @Test func aLongCommandInItsBoxMustBeReadToItsEnd() async throws {
        final class Target: NSObject { @objc func press() {} }
        let reading = ConfirmReading(), press = #selector(Target.press)
        let (view, size) = ScreenUI.confirmContent("Type this into an app that can run it? “\(Self.long)”", reading: reading, target: Target(), allow: press, deny: press)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!reading.seenEnd)
        for _ in 0..<20 where !reading.seenEnd {
            #expect(ScreenUI.readOn(in: view))
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(reading.seenEnd)
    }

    @Test func aOneLineAnswerTakesOneRow() {
        let row = ScreenUI.cardContent("It is 27° and clear.") {}.1.height
        #expect(row == DS.Size.smallControl + 32)
        #expect(ScreenUI.cardContent(String(repeating: "It is 27° and clear. ", count: 4)) {}.1.height > row)
    }

    /// macOS has a Settings of its own, which Glide's pages are not in.
    @Test(arguments: [("Turn on Microphone in Glide's Settings > Permissions", Optional(SettingsTab.permissions)),
                      ("Check it in Settings > Saved tasks.", .tasks), ("Allow it in System Settings > General.", nil), ("Done.", nil)])
    func aMessageThatNamesASettingsPageOpensIt(_ text: String, _ page: SettingsTab?) {
        #expect(CardAction.settingsPage(in: text) == page)
    }

    @Test func aButtonOnACardGetsItsOwnRoom() {
        let plain = ScreenUI.cardContent("Turned off.") {}.1.height
        let action = CardAction(title: "Open Settings") {}
        #expect(ScreenUI.cardContent("Turned off.", action: action) {}.1.height == plain + CardView.actionGap + DS.Size.control)
    }

    @Test func theButtonIsOffUntilALongQuestionIsRead() {
        final class Target: NSObject { @objc func press() {} }
        func button(_ summary: String, _ reading: ConfirmReading) -> GlideButton? {
            let press = #selector(Target.press)
            let (view, _) = ScreenUI.confirmContent(summary, reading: reading, target: Target(), allow: press, deny: press)
            return view.subviews.compactMap { $0 as? GlideButton }.first { $0.title == "Do it" }
        }
        let reading = ConfirmReading()
        let off = button(Self.long, reading)
        #expect(off?.isEnabled == false)
        reading.moved(text: CGRect(x: 0, y: -400, width: 300, height: 700), height: 300)
        #expect(off?.isEnabled == true)
        #expect(button("Send this?", ConfirmReading())?.isEnabled == true)
    }

    @Test func aChangeIsSentAndTheQuestionIsNeverApprovedByIt() async {
        let (ui, answer) = await asking()
        var sent: [String] = []
        ui.onSubmit = { text in
            sent.append(text)
            ui.cancelConfirm()
        }
        await settle()
        ui.changePressed()
        #expect(ui.typingInField)
        #expect(!ui.confirmKeys.decide(code: 36), "Return belongs to the box")
        #expect(!ui.confirmKeys.decide(code: 53), "and so does Esc")
        ui.field.stringValue = "yes"
        _ = ui.control(ui.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(sent.isEmpty && ui.confirming, "yes is no change, and no approval")
        ui.changePressed()
        ui.field.stringValue = "make it shorter"
        _ = ui.control(ui.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(sent == ["make it shorter"])
        #expect(await answer.value == .replaced)
    }

    @Test func closingTheChangeBoxEmptyLeavesTheQuestionAndTheDraft() async {
        let (ui, answer) = await asking()
        ui.showInput()
        ui.field.stringValue = "book a table"
        ui.changePressed()
        #expect(ui.field.stringValue == "")
        ui.closeInput()
        #expect(ui.confirming)
        #expect(ui.model.text == "Waiting for your answer")
        #expect(ui.confirmKeys.decide(code: 0) == false)
        ui.showInput()
        #expect(ui.field.stringValue == "book a table")
        ui.answer(.no)
        #expect(await answer.value == .no)
    }

    /// The real scroll view, moved the way a wheel or the Yes key moves it.
    @Test func scrollingToTheEndTurnsTheButtonOn() async throws {
        final class Target: NSObject { @objc func press() {} }
        let reading = ConfirmReading(), press = #selector(Target.press)
        let (view, size) = ScreenUI.confirmContent(Self.long, reading: reading, target: Target(), allow: press, deny: press)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        func pause() async { try? await Task.sleep(nanoseconds: 100_000_000) }
        view.layoutSubtreeIfNeeded()
        await pause()
        #expect(!reading.seenEnd)
        for _ in 0..<20 where !reading.seenEnd {
            #expect(ScreenUI.readOn(in: view))
            view.layoutSubtreeIfNeeded()
            await pause()
        }
        #expect(reading.seenEnd)
    }
}

@MainActor
struct BarDetailTests {
    @Test func theArrowsBringEarlierRequestsBack() {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.earlierRequests = { ["open Mail", "book a table"] }
        ui.showInput()
        func press(_ selector: Selector) -> Bool { ui.control(ui.field, textView: NSTextView(), doCommandBy: selector) }
        let up = #selector(NSResponder.moveUp(_:)), down = #selector(NSResponder.moveDown(_:))
        #expect(press(up) && ui.field.stringValue == "open Mail")
        #expect(press(up) && ui.field.stringValue == "book a table")
        #expect(press(down) && ui.field.stringValue == "open Mail")
        #expect(press(down) && ui.field.stringValue == "")
        ui.field.stringValue = "my own words"
        #expect(!press(up))
        #expect(ui.field.stringValue == "my own words")
    }

    @Test func aMessageWaitsForAPointerOnItButNotForever() {
        #expect(PillModel.flashHold(mode: .flash, pointerInside: true, held: 0) != nil)
        #expect(PillModel.flashHold(mode: .flash, pointerInside: false, held: 0) == nil)
        #expect(PillModel.flashHold(mode: .working, pointerInside: true, held: 0) == nil)
        #expect(PillModel.flashHold(mode: .flash, pointerInside: true, held: PillModel.longestHold) == nil)
    }

    @Test func lockedVoiceTypingShowsItsButtonsAtOneWidth() {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        var pressed: [String] = []
        ui.onFinishDictation = { pressed.append("finish") }
        ui.onDiscardDictation = { pressed.append("discard") }
        ui.showDictating("Press right ⌥ to finish", locked: true)
        #expect(ui.model.dictationLocked)
        ui.model.onDiscardDictation?()
        ui.model.onFinishDictation?()
        #expect(pressed == ["discard", "finish"])
        #expect(PillModel.size(for: .dictating, text: "", locked: true) == PillModel.size(for: .dictating, text: "Press right ⌥ to finish", locked: true))
        ui.showDictating("", busy: true)
        #expect(!ui.model.dictationLocked)
        ui.showDictating("Press right ⌥ to finish", locked: true)
        ui.restore(working: false)
        ui.showWorking("Opening Mail")
        #expect(!ui.model.dictationLocked)
    }

    /// The fill of the bar and cards over a white page, with the panel's blur left out.
    @Test func theBarReadsOverAWhitePage() {
        func luminance(_ white: CGFloat) -> CGFloat { white <= 0.04045 ? white / 12.92 : pow((white + 0.055) / 1.055, 2.4) }
        let back = Look.surface.greenComponent * Look.surfaceOpacity + (1 - Look.surfaceOpacity)
        let muted = Look.mutedOpacity + back * (1 - Look.mutedOpacity)
        #expect((luminance(muted) + 0.05) / (luminance(back) + 0.05) >= 4.5)
    }
}

@MainActor
struct TaskBarTests {
    private func working(paused: Bool = false) -> ScreenUI {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.showWorking("Opening Mail")
        if paused { ui.showPaused("Paused") }
        return ui
    }

    @Test(arguments: [false, true])
    func aShortMessageGivesTheTaskBarBack(paused: Bool) {
        let ui = working(paused: paused)
        ui.flash("Finish the current task first", seconds: 60)
        #expect(ui.model.mode == .flash)
        ui.messageEnded()
        #expect(ui.model.mode == (paused ? .paused : .working))
        #expect(ui.model.text == (paused ? "Paused" : "Opening Mail"))
    }

    @Test func voiceTypingDuringAPauseEndsOnThePausedBar() {
        let ui = working(paused: true)
        ui.showDictating()
        ui.restore(working: true)
        #expect(ui.model.mode == .paused)
    }

    @Test func aTaskThatEndsWhilePausedIsNoLongerPaused() {
        let ui = working(paused: true)
        ui.finishTask("Sent the message")
        #expect(!ui.isPaused)
        ui.showWorking("Next task")
        #expect(ui.model.mode == .working)
    }
}

struct MarkLayoutTests {
    private let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func theLabelStaysOnTheScreen() throws {
        let boxes = [NSRect(x: 960, y: 400, width: 30, height: 30), NSRect(x: 400, y: 5, width: 60, height: 40),
                     NSRect(x: 100, y: -6, width: 300, height: 812), NSRect(x: -6, y: 400, width: 40, height: 30)]
        for box in boxes {
            let layout = ScreenUI.markLayout(box: box, labelWidth: 180, on: screen)
            let label = try #require(layout.label)
            #expect(screen.contains(label), "\(box)")
            #expect(layout.window.contains(label) && layout.window.contains(box), "\(box)")
        }
    }

    @Test func theLabelSitsUnderTheBoxWhenThereIsRoom() {
        let box = NSRect(x: 100, y: 400, width: 200, height: 50)
        #expect(ScreenUI.markLayout(box: box, labelWidth: 80, on: screen).label == NSRect(x: 104, y: 372, width: 80, height: 22))
        #expect(ScreenUI.markLayout(box: box, labelWidth: nil, on: screen).label == nil)
    }
}

struct MarkdownTests {
    @Test func aFenceKeepsItsLinesAndAHeadingLosesItsMarks() {
        let shown = markdown("## Plan\nRun **this**:\n```swift\nlet a = 1\n# not a heading\n```\nDone")
        #expect(String(shown.characters) == "Plan\nRun this:\nlet a = 1\n# not a heading\nDone")
        let code = shown.runs.filter { $0.inlinePresentationIntent == .code }.map { String(shown[$0.range].characters) }
        #expect(code == ["let a = 1\n# not a heading"])
    }

    @Test func aFenceStillBeingWrittenIsShownAsCode() {
        #expect(String(markdown("Try:\n```\nls\npwd").characters) == "Try:\nls\npwd")
    }

    @Test func hashtagsAndInlineCodeAreLeftAlone() {
        #expect(String(markdown("#glide is ```fine```").characters) == "#glide is fine")
    }
}
