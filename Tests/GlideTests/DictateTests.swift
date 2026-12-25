import AppKit
import Testing
@testable import Glide

struct DictationPressTests {
    @Test func holdingThenLettingGoFinishes() {
        var p = DictationPress()
        #expect(p.down(at: 0) == .begin)
        #expect(p.up(at: 2) == .finish)
        #expect(!p.active)
    }

    @Test func oneShortTapIsThrownAway() {
        var p = DictationPress()
        _ = p.down(at: 0)
        #expect(p.up(at: 0.1) == .waitForSecondTap)
        #expect(p.tapExpired() == .cancel)
    }

    @Test func doubleTapStaysOnUntilPressedAgain() {
        var p = DictationPress()
        _ = p.down(at: 0)
        _ = p.up(at: 0.1)
        #expect(p.down(at: 0.25) == .lock)
        #expect(p.up(at: 0.35) == .none)
        #expect(p.tapExpired() == .none)
        #expect(p.otherKey(escape: false) == .none)
        #expect(p.down(at: 20) == .finish)
        #expect(p.up(at: 20.1) == .none)
    }

    @Test func usingItAsAModifierCancels() {
        var p = DictationPress()
        _ = p.down(at: 0)
        #expect(p.otherKey(escape: false) == .cancel)
        #expect(p.up(at: 1) == .none)
    }

    @Test func escapeKeepsWhatALockedDictationHeard() {
        var p = DictationPress()
        _ = p.down(at: 0)
        _ = p.up(at: 0.1)
        _ = p.down(at: 0.2)
        #expect(p.otherKey(escape: true) == .keep)
    }
}

struct TextInsertPlanTests {
    @Test(arguments: [
        (TextInsert.Focus(role: "AXTextArea"), false, TextInsert.Plan.paste),
        (TextInsert.Focus(role: "AXGroup", editable: true), false, .paste),
        (TextInsert.Focus(role: "AXWebArea"), false, .pasteAndKeep),
        (TextInsert.Focus(role: "AXButton"), false, .copy),
        (TextInsert.Focus(role: "AXTextField", secure: true), false, .copy),
        (TextInsert.Focus(role: "AXTextArea"), true, .copy),
    ])
    func planned(focus: TextInsert.Focus, working: Bool, expected: TextInsert.Plan) {
        #expect(TextInsert.plan(for: focus, glideIsWorking: working) == expected)
    }

    @Test func unknownFocusPastesAndKeepsTheText() {
        #expect(TextInsert.plan(for: nil, glideIsWorking: false) == .pasteAndKeep)
    }
}

@MainActor
struct TextInsertTests {
    private func board() -> NSPasteboard {
        let b = NSPasteboard.withUniqueName()
        b.clearContents()
        b.setString("what I had copied", forType: .string)
        return b
    }

    @Test func pastingGivesTheClipboardBack() async throws {
        let b = board()
        var seen: String?, hidden = false
        await TextInsert.insert("dictated", plan: .paste, pasteboard: b) {
            seen = b.string(forType: .string)
            hidden = b.types?.contains(Clipboard.transient) == true
            return true
        }
        #expect(seen == "dictated")
        #expect(hidden, "clipboard managers must not keep it")
        try await Task.sleep(nanoseconds: 2_600_000_000)
        #expect(b.string(forType: .string) == "what I had copied")
    }

    @Test func twoPastesInARowStillGiveTheUsersClipboardBack() async throws {
        let b = board()
        await TextInsert.insert("first", plan: .paste, pasteboard: b) { true }
        await TextInsert.insert("second", plan: .paste, pasteboard: b) { true }
        #expect(b.string(forType: .string) == "second")
        await Clipboard.settled(b)
        #expect(b.string(forType: .string) == "what I had copied")
    }

    @Test func somethingCopiedSinceIsNotOverwritten() async throws {
        let b = board()
        await TextInsert.insert("dictated", plan: .paste, pasteboard: b) { true }
        b.clearContents()
        b.setString("newer", forType: .string)
        try await Task.sleep(nanoseconds: 2_600_000_000)
        #expect(b.string(forType: .string) == "newer")
    }

    @Test func aPasteThatCannotBePressedLeavesTheTextCopied() async {
        let b = board()
        let done = await TextInsert.insert("dictated", plan: .paste, pasteboard: b) { false }
        #expect(done == .copy)
        #expect(b.string(forType: .string) == "dictated")
    }
}

struct TextPolishTests {
    @Test func findsHindiScript() {
        #expect(TextPolish.hasDevanagari("Chrome खोलो"))
        #expect(!TextPolish.hasDevanagari("Chrome kholo"))
    }

    @Test func localFallbackIsRoman() {
        #expect(!TextPolish.hasDevanagari(TextPolish.romanizeLocally("मेरी मीटिंग दिखाओ")))
    }

    @Test func anAnswerInsteadOfTheTextIsRefused() {
        let said = "what time is it"
        #expect(TextPolish.accept(String(repeating: "I can't check the time, but ", count: 6), for: said) == nil)
        #expect(TextPolish.accept("<dictated>What time is it?</dictated>", for: said) == "What time is it?")
    }

    @Test func lookingForTheAIHoldsUpNeitherTheStartNorTheText() async {
        let release = DispatchSemaphore(value: 0)
        let began = Date()
        let polish = TextPolish(cleanup: false) {
            _ = release.wait(timeout: .now() + 30)
            throw GlideError("none")
        }
        #expect(Date().timeIntervalSince(began) < 1)
        #expect(await polish.run("hello", timeout: 0.2) == nil)
        #expect(Date().timeIntervalSince(began) < 15)
        release.signal()
    }

    /// Any program on the Mac can read the arguments of a running one.
    @Test func thePromptIsReadFromAPrivateFileThatGoesAway() async throws {
        TestSetup.ignoreBrokenPipes()
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let claude = dir.appendingPathComponent("claude").path, seen = dir.appendingPathComponent("seen")
        try TestSetup.command(at: claude, """
            for a in "$@"; do case "$a" in --system-prompt-file=*) f="${a#*=}";; esac; done
            { echo "$@"; stat -f %Lp "$f"; cat "$f"; } > "\(seen.path).part"
            mv "\(seen.path).part" "\(seen.path)"
            read line
            """)
        let polish = TextPolish(prompt: "names: Zanzibarova") { (.claude, claude) }
        #expect(await TestSetup.until(20) { FileManager.default.fileExists(atPath: seen.path) })
        let lines = try String(contentsOf: seen, encoding: .utf8).components(separatedBy: "\n")
        #expect(!lines[0].contains("Zanzibarova"))
        #expect(lines.dropFirst().prefix(2) == ["600", "names: Zanzibarova"])
        let argument = try #require(lines[0].split(separator: " ").first { $0.hasPrefix("--system-prompt-file=") })
        let file = String(argument.dropFirst("--system-prompt-file=".count))
        polish.cancel()
        #expect(await TestSetup.until(10) { !FileManager.default.fileExists(atPath: file) })
    }
}

@MainActor
struct DictateTests {
    /// Dictation with no microphone, keyboard, clipboard or bar of its own on the screen.
    @MainActor
    private final class Session {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        let typing: Dictate
        var inserted: [TextInsert.Plan] = []
        var ended = 0
        var front: pid_t = 100
        /// Set to hold the words back until it is cleared.
        var slow = false

        init() {
            typing = Dictate(ui: ui)
            typing.openMicrophone = {}
            typing.opensBluetooth = { false }
            typing.modelNotice = { nil }
            typing.keyIsDown = { true }
            typing.focus = { nil }
            typing.onEnd = { [unowned self] in self.ended += 1 }
            typing.frontApp = { [unowned self] in self.front }
            typing.transcribe = { [unowned self] in
                await self.wait { !self.slow }
                return "hello there"
            }
            typing.insert = { [unowned self] _, plan in
                self.inserted.append(plan)
                return plan
            }
        }

        func wait(_ done: () -> Bool) async {
            for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        }

        func hold() {
            typing.keyChanged(down: true, at: ProcessInfo.processInfo.systemUptime - 1)
        }

        func letGo() {
            typing.keyChanged(down: false, at: ProcessInfo.processInfo.systemUptime)
        }

        func lock() {
            typing.keyChanged(down: true, at: 1)
            typing.keyChanged(down: false, at: 1.1)
            typing.keyChanged(down: true, at: 1.2)
        }
    }

    @Test func aReleaseThatNeverArrivedStillEndsTheDictation() async {
        let s = Session()
        s.hold()
        s.typing.checkRelease()
        #expect(s.typing.busy)
        s.typing.keyIsDown = { false }
        for _ in 0..<3 { s.typing.checkRelease() }
        await s.wait { !s.typing.busy && !s.inserted.isEmpty }
        #expect(s.inserted.count == 1)
    }

    @Test func aLockedDictationGoesOnWithTheKeyUp() {
        let s = Session()
        s.lock()
        s.typing.keyIsDown = { false }
        for _ in 0..<5 { s.typing.checkRelease() }
        #expect(s.typing.busy)
        #expect(s.ended == 0)
    }

    @Test func turningDictationOffKeepsWhatALockedOneHeard() async {
        let s = Session()
        s.lock()
        s.typing.setEnabled(false)
        await s.wait { !s.inserted.isEmpty }
        #expect(s.inserted.count == 1)
    }

    @Test func lockingTheMacStopsItAndOnlyCopies() async {
        let s = Session()
        s.lock()
        s.typing.keepAndStop()
        await s.wait { !s.inserted.isEmpty }
        #expect(s.inserted == [.copy])
        #expect(!s.typing.busy)
    }

    @Test func aClickRightAfterTheKeyIsAShortcutNotSpeech() {
        let s = Session()
        s.hold()
        s.typing.mouseDown()
        #expect(!s.typing.busy)
        #expect(s.inserted.isEmpty)
    }

    @Test func escWhileTheWordsAreWorkedOutDropsThem() async {
        let s = Session()
        s.slow = true
        s.hold()
        s.letGo()
        #expect(s.typing.busy)
        s.typing.dropTranscription()
        #expect(!s.typing.busy)
        #expect(s.ended == 1)
        s.slow = false
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(s.inserted.isEmpty)
        #expect(s.ended == 1)
    }

    @Test func movingToAnotherAppOnlyCopies() async {
        let s = Session()
        s.slow = true
        s.hold()
        s.letGo()
        s.front = 200
        s.slow = false
        await s.wait { !s.inserted.isEmpty }
        #expect(s.inserted == [.copy])
    }

    /// The field is read off the main thread, so all of this can change while the app takes its time to answer.
    @Test func whatChangesWhileTheFieldIsReadStillCounts() async {
        let s = Session()
        s.typing.focus = {
            s.front = 200
            return TextInsert.Focus(role: "AXTextArea")
        }
        s.hold()
        s.letGo()
        await s.wait { !s.inserted.isEmpty }
        #expect(s.inserted == [.copy])

        let dropped = Session()
        dropped.typing.focus = {
            #expect(dropped.typing.busy)
            dropped.typing.dropTranscription()
            return TextInsert.Focus(role: "AXTextArea")
        }
        dropped.hold()
        dropped.letGo()
        await dropped.wait { !dropped.typing.busy }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(dropped.inserted.isEmpty)
        #expect(dropped.ended == 1)
    }

    @Test func pushToTalkThatHasOpenedKeepsItsBar() async {
        let s = Session()
        s.slow = true
        s.hold()
        s.letGo()
        s.typing.canBegin = { false }
        s.ui.showWorking("Listening")
        s.slow = false
        await s.wait { !s.inserted.isEmpty }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(s.inserted == [.copy])
        #expect(s.ui.model.text == "Listening")
    }

    @Test func aBluetoothMicrophoneOpensForAHoldButNotForACharacter() async {
        let s = Session()
        var opened = 0
        s.typing.opensBluetooth = { true }
        s.typing.openMicrophone = { opened += 1 }
        s.hold()
        s.typing.mouseDown()
        s.typing.keyChanged(down: false, at: ProcessInfo.processInfo.systemUptime)
        try? await Task.sleep(nanoseconds: 500_000_000)
        #expect(opened == 0)
        #expect(s.ended == 0, "hands-free was never stopped")
        s.hold()
        await s.wait { opened == 1 }
        #expect(s.typing.busy)
        s.letGo()
        await s.wait { !s.inserted.isEmpty }
        #expect(s.inserted.count == 1)
        s.lock()
        #expect(opened == 2, "a double tap opens it at once")
        s.typing.discard()
    }

    @Test func discardingALockedDictationTypesAndCopiesNothing() async {
        let s = Session()
        s.lock()
        #expect(s.ui.model.dictationLocked)
        s.typing.discard()
        #expect(!s.typing.busy)
        #expect(s.ended == 1)
        #expect(s.inserted.isEmpty)
        s.lock()
        s.typing.finishNow()
        await s.wait { !s.inserted.isEmpty }
        #expect(s.inserted.count == 1, "the key works again, and Finish types the words")
    }

    @Test func aSilentMicrophoneIsSaidAndTakenBack() {
        let s = Session()
        s.lock()
        let label = s.ui.model.text
        s.typing.microphoneSilent(true)
        #expect(s.ui.model.text == "No sound from the mic")
        #expect(s.ui.model.arming, "bars that move would say it hears something")
        #expect(s.ui.model.dictationLocked)
        s.typing.microphoneSilent(false)
        #expect(s.ui.model.text == label)
        s.typing.discard()
    }

    @Test func theLastTenDictationsAreKeptButNeverAPassword() async {
        let s = Session()
        var copied: [String] = []
        s.typing.copy = { copied.append($0) }
        for n in 1...12 {
            s.typing.transcribe = { "words \(n)" }
            s.lock()
            s.typing.finishNow()
            await s.wait { s.inserted.count == n }
        }
        #expect(s.typing.remembered == Dictate.historyLimit)
        s.typing.focus = { TextInsert.Focus(role: "AXTextField", secure: true) }
        s.typing.transcribe = { "my password" }
        s.lock()
        s.typing.finishNow()
        await s.wait { s.inserted.count == 13 }
        s.typing.copyLast()
        #expect(copied == ["words 12"])
        s.typing.forget()
        #expect(s.typing.lastText == nil)
    }

    @Test func tryingAgainOnlyCopies() async {
        let s = Session()
        s.typing.transcribeAgain = { "found it" }
        s.typing.focus = { TextInsert.Focus(role: "AXTextArea") }
        s.typing.retry()
        #expect(s.typing.busy)
        await s.wait { !s.inserted.isEmpty }
        #expect(s.inserted == [.copy])
        #expect(s.typing.lastText == "found it")
    }

    @Test func textWithALineBreakIsNotPastedIntoATerminal() async {
        let s = Session()
        s.typing.focus = { TextInsert.Focus(role: "AXTextArea") }
        s.typing.frontBundle = { "com.apple.Terminal" }
        s.typing.transcribe = { "ls. New line. rm" }
        s.lock()
        s.typing.finishNow()
        await s.wait { !s.inserted.isEmpty }
        #expect(s.inserted == [.copy])
    }

    /// A selection to change, with an AI that answers at once.
    private func editing(_ s: Session, answer: String? = "Hello there.") async -> () -> Int {
        s.typing.focus = { TextInsert.Focus(role: "AXTextArea", editable: true) }
        s.typing.readSelection = { "hello their" }
        s.typing.startEditor = { TextPolish(prompt: "") { throw GlideError("none") } }
        var asked = 0
        s.typing.editText = { _, selection, instruction in
            #expect(selection == "hello their")
            #expect(instruction == "hello there")
            asked += 1
            return answer
        }
        s.typing.editSelection()
        await s.wait { s.ui.model.text == "Say what to change" }
        return { asked }
    }

    @Test func theChangedTextReplacesTheSelection() async {
        let s = Session()
        _ = await editing(s)
        #expect(s.ui.model.dictationLocked)
        s.typing.editSelection()
        await s.wait { !s.inserted.isEmpty }
        #expect(s.inserted == [.paste])
        #expect(s.typing.remembered == 0)
    }

    @Test func aSelectionThatChangedMeanwhileIsNotPastedOver() async {
        let s = Session()
        _ = await editing(s)
        s.typing.readSelection = { "something else" }
        s.typing.editSelection()
        await s.wait { !s.inserted.isEmpty }
        #expect(s.inserted == [.copy])
    }

    @Test func aFailedEditLeavesTheTextAlone() async {
        let s = Session()
        let asked = await editing(s, answer: nil)
        s.typing.editSelection()
        await s.wait { asked() == 1 && !s.typing.busy }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(s.inserted.isEmpty)
    }

    @Test func anotherUseOfGlideDropsAnEditInsteadOfTypingIt() async {
        let s = Session()
        let asked = await editing(s)
        s.typing.makeWay()
        #expect(!s.typing.busy)
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(asked() == 0 && s.inserted.isEmpty)
    }

    @Test func nothingSelectedOpensNoMicrophone() async {
        let s = Session()
        s.typing.readSelection = { nil }
        s.typing.editSelection()
        await s.wait { s.ui.model.text == "Select some text first" }
        #expect(s.ui.model.text == "Select some text first")
        #expect(!s.typing.busy)
    }

    @Test func theGlobeKeysOwnEventIsNotAnotherKey() {
        #expect(Dictate.isGlobeEcho(179, .fn))
        #expect(!Dictate.isGlobeEcho(179, .rightOption))
        #expect(!Dictate.isGlobeEcho(0, .fn))
    }
}

@MainActor
struct DictationCleanUpTests {
    private let none = { TextPolish(cleanup: true) { throw GlideError("none") } }

    @Test func shortTextIsNotSentToTheAI() async {
        let done = await Dictate.finalText("open the door", warm: none(), cleanup: true, resting: false, words: "")
        #expect(done.text == "open the door" && done.cleanUp == .notNeeded)
    }

    @Test func textThatCouldNotBeCleanedSaysWhy() async {
        let said = "um please send it to the team"
        let without = await Dictate.finalText(said, warm: none(), cleanup: true, resting: false, words: "")
        #expect(without.text == said && without.cleanUp == .unsupported)
        let resting = await Dictate.finalText(said, warm: none(), cleanup: true, resting: true, words: "")
        #expect(resting.text == said && resting.cleanUp == .failed)
        let off = await Dictate.finalText(said, warm: nil, cleanup: false, resting: false, words: "")
        #expect(off.cleanUp == .notNeeded)
    }

    @Test func hindiIsStillReadableWithoutTheAI() async {
        let done = await Dictate.finalText("मेल खोलो", warm: nil, cleanup: false, resting: true, words: "")
        #expect(!done.text.isEmpty && !TextPolish.hasDevanagari(done.text))
    }

    @Test func hindiScriptStaysWhenTheUserWantsIt() async {
        let done = await Dictate.finalText("मेल खोलो", warm: none(), cleanup: false, resting: false, words: "", hindiInRoman: false)
        #expect(done.text == "मेल खोलो" && done.cleanUp == .notNeeded)
        let said = "अच्छा मेल खोलो और टीम को जवाब भेजो"
        #expect(TextPolish.accept("मेल खोलो और टीम को जवाब भेजो।", for: said, hindiInRoman: false) != nil)
        #expect(TextPolish.accept("mail kholo aur team ko jawab bhejo", for: said, hindiInRoman: false) == nil)
        #expect(TextPolish.accept("मेल खोलो और टीम को जवाब भेजो।", for: said, hindiInRoman: true) == nil)
    }

    @Test func aUsedUpPlanIsLeftAloneForTenMinutes() {
        let now = Date()
        var rest = TextPolish.Rest()
        #expect(!rest.isOn(at: now, account: "a"))
        rest.begin(at: now, account: "a")
        #expect(rest.isOn(at: now.addingTimeInterval(599), account: "a"))
        #expect(!rest.isOn(at: now.addingTimeInterval(601), account: "a"))
        #expect(!rest.isOn(at: now, account: "b"), "another account has a limit of its own")
    }

    @Test(arguments: [
        ("um so we meet on Thursday no Wednesday at three", "We meet on Wednesday at 3.", true),
        ("write a short poem about the sea", "Waves whisper softly against ancient golden shores tonight", false),
        ("can you send me the report please", "Sure, can you send me the report please?", false),
        ("sure I can send you the report", "Sure, I can send you the report.", true),
        ("please tell the team that the meeting has moved to the big room", "Okay.", false),
        ("it costs one thousand two hundred and fifty", "It costs 1250.", true),
        ("Priya", "Priya.", true),
        ("क्रोम खोलो और मेल दिखाओ अभी", "Chrome kholo aur mail dikhao abhi", true),
    ] as [(String, String, Bool)])
    func onlyTheSameTextTidiedUpIsAccepted(said: String, reply: String, accepted: Bool) {
        #expect((TextPolish.accept(reply, for: said) != nil) == accepted)
    }

    @Test func theWordListIsNeverTyped() {
        let list = ["Priya", "Springfield", "theek hai"]
        #expect(TextPolish.accept("Priya, Springfield, theek hai", for: "um okay", words: list) == nil)
    }

    @Test func anEditMustBeTextOfASensibleLength() {
        #expect(TextPolish.acceptEdit("<selection>Hi.</selection>", of: "hello\n") == "Hi.\n")
        #expect(TextPolish.acceptEdit("  ", of: "hello") == nil)
        #expect(TextPolish.acceptEdit(String(repeating: "a", count: 2_100), of: "hello") == nil)
    }

    @Test(arguments: [
        ("com.apple.mail", TextPolish.Place.email), ("com.tinyspeck.slackmacgap", .chat), ("com.apple.Terminal", .code),
        ("com.apple.TextEdit", .document), ("com.apple.finder", nil),
    ] as [(String, TextPolish.Place?)])
    func theAppDecidesTheStyle(bundle: String, place: TextPolish.Place?) {
        #expect(TextPolish.Place(bundle: bundle) == place)
    }
}

struct DictatedTextTests {
    @Test(arguments: [
        ("Hello Priya. New line. how are you?", "Hello Priya.\nHow are you?"),
        ("Hello Priya, new line, how are you", "Hello Priya\nHow are you"),
        ("First part. New paragraph. Second part.", "First part.\n\nSecond part."),
        ("New line. hello", "\nHello"),
        ("Thanks. New line. New line. bye", "Thanks.\n\nBye"),
        ("Thank you new line", "Thank you\n"),
        ("We launched a new line of products", "We launched a new line of products"),
        ("I bought a new line", "I bought a new line"),
        ("New line managers start today", "New line managers start today"),
    ])
    func spokenLineBreaks(said: String, typed: String) {
        #expect(DictatedText.withBreaks(said) == typed)
    }

    @Test func replacementsAreWholeWordsLongestFirstAndLiteral() {
        let rules = DictatedText.rules(in: """
        Priya
        cat => dog
        my email, my e mail => me@example.com
        my email address => $1 \\0
        dog => wolf
        空白 => 余白
        """)
        func typed(_ said: String) -> String { DictatedText.replacing(rules, in: said) }
        #expect(typed("A category, a Cat.") == "A category, a dog.")
        #expect(typed("Use my  e mail") == "Use me@example.com")
        #expect(typed("Use my email address") == "Use $1 \\0")
        #expect(typed("この空白を") == "この余白を")
        #expect(typed("Priya") == "Priya")
        #expect(DictatedText.rules(in: "=> x\na =>\nplain").isEmpty)
    }

    @Test(arguments: [
        ("Then we left", "ed", " then we left"),
        ("Then we left", ", ", "then we left"),
        ("Then we left", "d.", " Then we left"),
        ("Priya called", "nd", " Priya called"),
        ("I agree", "nd", " I agree"),
        ("Then we left", "", "Then we left"),
        ("Then we left", nil, "Then we left"),
        ("The end", "a\n", "The end"),
        (", and more", "ed", ", and more"),
        ("Hello", "(", "Hello"),
        ("你好", "ed", "你好"),
    ] as [(String, String?, String)])
    func textFitsWhatStandsBeforeTheCursor(text: String, before: String?, typed: String) {
        #expect(DictatedText.joined(text, before: before) == typed)
    }
}

@MainActor
struct DictateMicrophoneTests {
    private struct NoMicrophone: Error {}

    @Test(arguments: [false, true])
    func handsFreeLetsGoBeforeTheMicrophoneOpens(fails: Bool) {
        let typing = Dictate(ui: ScreenUI(desktop: MacDesktop(), headless: true))
        var calls: [String] = []
        typing.onOpen = { calls.append("hands-free stopped") }
        typing.onEnd = { calls.append("hands-free resumed") }
        typing.openMicrophone = {
            calls.append("microphone opened")
            if fails { throw NoMicrophone() }
        }
        typing.begin()
        #expect(calls == ["hands-free stopped", "microphone opened"] + (fails ? ["hands-free resumed"] : []))
        typing.makeWay()
    }
}
