import AppKit
import Testing
@testable import Glide

@MainActor
struct ChatLogTests {
    @Test func aTurnSurvivesBeingSavedAndLoaded() throws {
        let log = ChatLog()
        log.asked("(spoken) open the calendar")
        log.step("Opening Calendar")
        log.step("Done for today.", said: true)
        log.ended(.failed("No luck"))
        let data = try JSONEncoder().encode(log.turns)
        let back = try JSONDecoder().decode([ChatLog.Turn].self, from: data)
        #expect(back.count == 1)
        #expect(back[0].request == log.turns[0].request)
        #expect(back[0].spoken)
        #expect(back[0].steps == log.turns[0].steps)
        #expect(back[0].outcome == .failed("No luck"))
    }

    /// Retry sends what the history holds, so a long prompt must be held whole.
    @Test func aLongPromptIsKeptWhole() {
        let log = ChatLog()
        let prompt = String(repeating: "a line of a long prompt\n", count: 1000) + "the end"
        log.asked("(spoken) " + prompt)
        #expect(log.turns[0].request == prompt)
    }

    @Test func aChatSavedBeforeNoticesStillLoads() throws {
        let old = #"[{"request":"open mail","spoken":false,"steps":[],"outcome":{"replied":{"_0":"Done"}}}]"#
        let back = try JSONDecoder().decode([ChatLog.Turn].self, from: Data(old.utf8))
        #expect(back.count == 1)
        #expect(back[0].notice == nil)
    }

    @Test func aNoticeIsNotATaskSoTheNextStepGoesToTheRequest() {
        let log = ChatLog()
        log.notice("Now using Opus.")
        #expect(!log.isWorking)
        log.asked("open mail")
        log.step("Opening Mail")
        log.ended(.replied("Done"))
        #expect(log.turns[0].steps.isEmpty)
        #expect(log.turns[1].steps.count == 1)
    }

    @Test func quittingRightAfterAChangeKeepsItAndAClearedChatStaysCleared() throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("chat.json")
        let log = ChatLog(file: file)
        log.asked("open mail")
        log.ended(.replied("Done"))
        log.flush()
        #expect(ChatLog(file: file).turns.last?.outcome == .replied("Done"))
        log.clear()
        log.flush()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// A file this version cannot read is not lost by opening and quitting.
    @Test func aDamagedChatIsSetAsideAndItsPicturesStay() throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("chat.json")
        let folder = dir.appendingPathComponent("attachments")
        let picture = UUID().uuidString + ".jpg", stray = UUID().uuidString + ".jpg"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in [picture, stray] { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
        let damaged = Data(#"[{"request":"what is this","attachments":[{"file":"\#(picture)"}"#.utf8)
        try damaged.write(to: file)
        // The second start finds no chat at all, and must still know the pictures belong to one.
        for _ in 0..<2 {
            let log = ChatLog(file: file)
            #expect(log.turns.isEmpty)
            log.flush()
        }
        let copy = try #require(DamagedFile.copies(of: file).first)
        #expect(try Data(contentsOf: copy) == damaged)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(picture).path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(stray).path))
        try damaged.write(to: file)
        ChatLog(file: file).flush()
        #expect(DamagedFile.copies(of: file).count == 1)
    }

    @Test func oneBadMessageDoesNotTakeTheOthersWithIt() throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("chat.json")
        func turn(_ request: String) -> String { #"{"request":"\#(request)","spoken":false,"steps":[],"outcome":{"replied":{"_0":"Done"}}}"# }
        try Data("[\(turn("one")),{\"request\":7},\(turn("three"))]".utf8).write(to: file)
        #expect(ChatLog(file: file).turns.map(\.request) == ["one", "three"])
        // Kept on disk at once, not only after the next message.
        #expect(ChatLog(file: file).turns.map(\.request) == ["one", "three"])
        #expect(DamagedFile.copies(of: file).count == 1)
    }

    @Test func aChatThatCannotBeReadIsNeverWrittenOver() throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // A folder in its place: there, and not readable as a file.
        let file = dir.appendingPathComponent("chat.json")
        try FileManager.default.createDirectory(at: file.appendingPathComponent("inside"), withIntermediateDirectories: true)
        let log = ChatLog(file: file)
        log.asked("open mail")
        log.flush()
        log.clear()
        log.flush()
        #expect(FileManager.default.fileExists(atPath: file.appendingPathComponent("inside").path))
    }

    @Test func aReplyCutOffByStopOrAFailureIsKeptOnce() {
        for ending in [ChatLog.Turn.Outcome.replied("Stopped."), .failed("No internet connection")] {
            let log = ChatLog()
            log.asked("explain this page")
            log.streamed(thinking: "", text: "It compares three")
            log.ended(ending)
            #expect(log.turns[0].steps == [ChatLog.Step(text: "It compares three", said: true)])
        }
        let whole = ChatLog()
        whole.asked("explain this page")
        whole.step("It compares three plans.", said: true)
        whole.streamed(thinking: "", text: "It compares three plans.")
        whole.ended(.replied("Stopped."))
        #expect(whole.turns[0].steps.count == 1)
        let finished = ChatLog()
        finished.asked("explain this page")
        finished.streamed(thinking: "", text: "It compares")
        finished.ended(.replied("It compares three plans."))
        #expect(finished.turns[0].steps.isEmpty)
    }

    @Test func tryAgainWarnsOnlyWhenAStepRan() {
        let log = ChatLog()
        log.asked("pay the invoice")
        log.step("I will open the bank page.", said: true)
        log.ended(.failed("No internet connection"))
        #expect(!log.turns[0].mayBePartlyDone)
        log.asked("pay the invoice")
        log.toolStarted(id: "t1", what: "Clicking Pay", command: nil)
        log.ended(.failed("No internet connection"))
        #expect(log.turns[1].mayBePartlyDone)
    }

    @Test func aChatKeepsAtMostFiveFilesAndOldOnesLoadWithout() throws {
        let log = ChatLog()
        log.wrote("/tmp/early.csv")
        log.asked("save the list")
        for n in [1, 1, 2, 3, 4, 5, 6] { log.wrote("/tmp/\(n).csv") }
        #expect(log.turns[0].files == (1...5).map { "/tmp/\($0).csv" })
        let back = try JSONDecoder().decode([ChatLog.Turn].self, from: JSONEncoder().encode(log.turns))
        #expect(back[0].files == log.turns[0].files)
    }

    @Test func aSteadyStreamOfChangesIsStillSaved() async {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("chat.json")
        let log = ChatLog(file: file)
        log.asked("long job")
        var n = 0
        let saved = await TestSetup.until(10) {
            n += 1
            log.step("Step \(n)")
            return FileManager.default.fileExists(atPath: file.path)
        }
        #expect(saved)
        log.flush()
    }
}

@MainActor
struct ChatInputTests {
    private func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                      characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: code))
    }

    @Test func returnAndKeypadEnterSendOnceAndShiftReturnTypes() throws {
        let field = MessageField.Field(frame: .zero)
        #expect(try field.returnKey(key(36, "\r")) == .send)
        #expect(try field.returnKey(key(76, "\u{3}", .numericPad)) == .send)
        #expect(try field.returnKey(key(36, "\r", repeats: true)) == .ignore)
        #expect(try field.returnKey(key(36, "\r", .shift)) == .type)
        #expect(try field.returnKey(key(0, "a")) == nil)
        var sent = 0
        field.submit = { sent += 1 }
        field.keyDown(with: try key(36, "\r"))
        field.keyDown(with: try key(36, "\r", repeats: true))
        #expect(sent == 1)
        #expect(field.string.isEmpty)
    }

    @Test func returnPicksTheCandidateWhileAnInputMethodComposes() throws {
        let field = MessageField.Field(frame: .zero)
        field.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(try field.returnKey(key(36, "\r")) == .type)
    }

    @Test func upAndDownStepThroughEarlierRequestsUntilTheTextIsChanged() {
        let log = ChatLog()
        for request in ["open mail", "open notes", "(heard hands-free) call mum", "open mail"] {
            log.asked(request)
            log.ended(.replied("Done"))
        }
        log.notice("Now using Opus.")
        let list = RequestRecall.requests(in: log.turns)
        #expect(list == ["open mail", "open notes"])
        var recall = RequestRecall()
        #expect(recall.older(than: "half a message") { list } == nil)
        #expect(recall.older(than: "") { list } == "open mail")
        #expect(recall.older(than: "open mail") { list } == "open notes")
        #expect(recall.older(than: "open notes") { list } == "open notes")
        #expect(recall.newer(than: "open notes and more") == nil)
        #expect(recall.newer(than: "open notes") == "open mail")
        #expect(recall.newer(than: "open mail") == "")
        #expect(recall.newer(than: "") == nil)
        #expect(recall.older(than: "") { [] } == nil)
    }

    @Test func theArrowsFillTheBoxAndTheOpenListGetsTheKeysFirst() throws {
        let field = MessageField.Field(frame: .zero)
        field.requests = { ["open mail"] }
        field.keyDown(with: try key(126, "\u{F700}", [.numericPad, .function]))
        #expect(field.string == "open mail")
        field.keyDown(with: try key(125, "\u{F701}", [.numericPad, .function]))
        #expect(field.string.isEmpty)
        var sent = 0
        var used: [MessageField.Field.ListKey] = []
        field.submit = { sent += 1 }
        field.listKey = { used.append($0); return true }
        field.keyDown(with: try key(126, "\u{F700}"))
        field.keyDown(with: try key(36, "\r"))
        #expect(used == [.up, .choose])
        #expect(sent == 0)
        #expect(field.string.isEmpty)
    }

    @Test func aSlashOffersTheSavedTasksThatFit() {
        let tasks = ["Morning check", "Weekly leads", "Check invoices"].map { SavedTask(name: $0, steps: []) }
        #expect(SlashTasks.matching("/", in: tasks).count == 3)
        #expect(SlashTasks.matching("/check", in: tasks).map(\.name) == ["Morning check", "Check invoices"])
        #expect(SlashTasks.matching("/inv che", in: tasks).map(\.name) == ["Check invoices"])
        #expect(SlashTasks.matching("/Users/me/file", in: tasks).isEmpty)
        #expect(SlashTasks.matching("check", in: tasks).isEmpty)
        #expect(SlashTasks.matching("/check\nthis", in: tasks).isEmpty)
        #expect(SlashTasks.matching("/", in: (1...9).map { SavedTask(name: "Task \($0)", steps: []) }).count == 6)
    }

    @Test func editingAnOldMessageKeepsItsFilesForBoth() async throws {
        let picture = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)?.makeImage())
        let old = try Attachments.store(.image(picture), in: Attachments.folder)
        defer { Attachments.remove([old]) }
        let draft = ChatDraft()
        draft.edit("what is this", [Attachment(file: old), Attachment(file: UUID().uuidString + ".jpg")])
        #expect(await TestSetup.until(10) { draft.preparing == 0 })
        #expect(draft.text == "what is this")
        let copy = try #require(draft.pictures.first)
        #expect(draft.pictures.count == 1 && copy.file != old)
        #expect(draft.problem != nil)
        draft.edit("something else", [])
        #expect(draft.text == "what is this")
        draft.remove(copy)
        let copied = try #require(Attachments.url(copy.file))
        #expect(await TestSetup.until(10) { !FileManager.default.fileExists(atPath: copied.path) })
        #expect(FileManager.default.fileExists(atPath: try #require(Attachments.url(old)).path))
    }

    @Test func theFieldLeavesDraggedFilesToTheChat() {
        #expect(MessageField.Field(frame: .zero).acceptableDragTypes == [.string])
    }

    @Test func capsLockOrARussianKeyboardDoesNotStopAPastedPicture() throws {
        #expect(try ChatWindow.isPaste(key(9, "м", .command)))
        #expect(try ChatWindow.isPaste(key(9, "v", .command)))
        #expect(try ChatWindow.isPaste(key(9, "V", [.command, .capsLock])))
        #expect(try !ChatWindow.isPaste(key(9, "v", [.command, .shift])))
    }
}

@MainActor
struct ChatWindowPlaceTests {
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 860)

    @Test func aSavedPlaceCountsOnlyWhileItsTitleBarIsOnAScreen() {
        #expect(ChatWindow.reachable(NSRect(x: 900, y: 100, width: 400, height: 560), on: [screen]))
        #expect(!ChatWindow.reachable(NSRect(x: 2000, y: 100, width: 400, height: 560), on: [screen]))
        #expect(!ChatWindow.reachable(NSRect(x: 100, y: 700, width: 400, height: 560), on: [screen]))
    }

    @Test func theSideWindowKeepsTheWidthItWasGivenWithinTheScreen() {
        #expect(ChatWindow.sideFrame(in: screen, width: 0) == NSRect(x: 1052, y: 8, width: 380, height: 844))
        #expect(ChatWindow.sideFrame(in: screen, width: 520) == NSRect(x: 912, y: 8, width: 520, height: 844))
        #expect(ChatWindow.sideFrame(in: screen, width: 3000).width == 1424)
    }
}

@MainActor
struct PastChatsTests {
    private func chat(_ request: String, files: [String] = []) -> [ChatLog.Turn] {
        let log = ChatLog()
        log.asked(request, attachments: files.map { Attachment(file: $0) })
        log.ended(.replied("Done: \(request)"))
        return log.turns
    }

    private func picture(in home: URL) throws -> (name: String, url: URL) {
        let folder = home.appendingPathComponent("attachments")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = UUID().uuidString + ".jpg"
        try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        return (name, folder.appendingPathComponent(name))
    }

    @Test func aNewChatKeepsTheOldOneWithItsPicturesUntilItIsDeleted() async throws {
        let home = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("chat.json")
        let log = ChatLog(file: file)
        // The start's own tidying is over before the picture is added.
        log.flush()
        let picture = try picture(in: home)
        log.asked("what is this", attachments: [Attachment(file: picture.name)])
        log.toolStarted(id: "t1", what: "Looking", command: nil)
        log.clear()
        log.clear()
        log.flush()
        #expect(log.turns.isEmpty)
        // The next start tidies up attachments that no chat names.
        let next = ChatLog(file: file)
        next.flush()
        let past = await next.pastChats()
        #expect(past.map(\.title) == ["what is this"])
        #expect(past[0].turns[0].outcome == .replied("Stopped."))
        #expect(past[0].turns[0].steps[0].state == .stopped)
        #expect(FileManager.default.fileExists(atPath: picture.url.path))

        next.resume(past[0])
        next.flush()
        #expect(next.turns.map(\.request) == ["what is this"])
        #expect(await next.pastChats().isEmpty)
        #expect(ChatLog(file: file).turns.map(\.request) == ["what is this"])
        #expect(FileManager.default.fileExists(atPath: picture.url.path))

        next.clear()
        let again = try #require(await next.pastChats().first)
        next.deletePast(again)
        #expect(await next.pastChats().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: picture.url.path))
    }

    /// Moving the open chat to a full list makes room by deleting the oldest one, with its files.
    @Test func openingTheOldestOfAFullListKeepsItsPictures() async throws {
        let home = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: home) }
        let log = ChatLog(file: home.appendingPathComponent("chat.json")), folder = home.appendingPathComponent("chats")
        log.flush()
        let picture = try picture(in: home), start = Date(timeIntervalSince1970: 1_790_000_000)
        PastChats.add(chat("oldest", files: [picture.name]), in: folder, at: start)
        for n in 1..<PastChats.keep { PastChats.add(chat("chat \(n)"), in: folder, at: start + Double(n)) }
        let oldest = try #require(await log.pastChats().last)
        log.asked("open mail")
        log.reopening = oldest.id
        log.clear()
        log.reopening = nil
        log.resume(oldest)
        log.flush()
        #expect(log.turns.map(\.request) == ["oldest"])
        #expect(FileManager.default.fileExists(atPath: picture.url.path))
        let past = await log.pastChats()
        #expect(past.count == PastChats.keep && past.first?.title == "open mail")
    }

    @Test func aPastChatIsNeverOpenedOverAnother() async {
        let home = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: home) }
        let log = ChatLog(file: home.appendingPathComponent("chat.json"))
        log.asked("open mail")
        log.resume(PastChat(id: "x", date: Date(), turns: chat("open notes")))
        #expect(log.turns.map(\.request) == ["open mail"])
        log.flush()
    }

    @Test func onlyTheNewestThirtyStayAndDeleteActivityTakesThemAll() throws {
        let home = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("chats")
        let picture = try picture(in: home)
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        #expect(!PastChats.add([], in: folder))
        PastChats.add(chat("chat 0", files: [picture.name]), in: folder, at: start)
        for n in 1...PastChats.keep { PastChats.add(chat("chat \(n)"), in: folder, at: start + Double(n)) }
        let kept = PastChats.load(in: folder)
        #expect(kept.map(\.title) == (1...PastChats.keep).reversed().map { "chat \($0)" })
        #expect(kept.first?.date == start + Double(PastChats.keep))
        #expect(!FileManager.default.fileExists(atPath: picture.url.path))
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(kept[0].id).path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(Journal.deleteActivity(in: home))
        #expect(PastChats.load(in: folder).isEmpty)
        #expect(PastChats.removeAll(in: home))
    }

    @Test func searchFindsWordsFromRequestsAndReplies() {
        let past = PastChat(id: "x", date: Date(), turns: chat("Find the March invoice"))
        #expect(past.matches(""))
        #expect(past.matches("march FIND"))
        #expect(past.matches("done"))
        #expect(!past.matches("march april"))
    }
}

struct ReplyPartTests {
    @Test func codeBlocksAreTakenOutOfTheText() {
        #expect(ReplyPart.split("Just words") == [.text("Just words")])
        #expect(ReplyPart.split("Run this:\n\n```sh\nls -la\n  cd x\n```\nThen stop.") == [.text("Run this:"), .code("ls -la\n  cd x"), .text("Then stop.")])
        // Still being written.
        #expect(ReplyPart.split("Run:\n```\nls") == [.text("Run:"), .code("ls")])
        #expect(ReplyPart.split("```ls``` lists files") == [.text("```ls``` lists files")])
    }
}

struct MadeFileTests {
    @Test func onlyPlainDocumentsOpenAndTheRestIsShownInFinder() throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func offer(_ name: String, mode: Int = 0o644) throws -> MadeFile.Offer {
            let path = dir.appendingPathComponent(name).path
            FileManager.default.createFile(atPath: path, contents: Data("x".utf8), attributes: [.posixPermissions: mode])
            return MadeFile.offer(path, neverTouch: [:])
        }
        #expect(try offer("leads.csv") == .open)
        #expect(try offer("Photo.PNG") == .open)
        for name in ["run.command", "setup.pkg", "disk.dmg", "tool.sh", "page.html", "noname"] { #expect(try offer(name) == .reveal, "\(name)") }
        #expect(try offer("notes.txt", mode: 0o755) == .reveal)
        let link = dir.appendingPathComponent("report.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir.appendingPathComponent("run.command"))
        #expect(MadeFile.offer(link.path, neverTouch: [:]) == .reveal)
        #expect(MadeFile.offer(dir.path, neverTouch: [:]) == .reveal)
        #expect(MadeFile.offer(dir.appendingPathComponent("gone.pdf").path, neverTouch: [:]) == .missing)
    }
}

struct ReplyLinkTests {
    @Test func onlyWebAndMailLinksOpenFromAReply() throws {
        for link in ["https://example.com", "HTTP://example.com", "mailto:a@example.com"] {
            #expect(ReplyLink.opens(try #require(URL(string: link))))
        }
        for link in ["file:///Applications/Mail.app", "shortcuts://run-shortcut?name=X", "x-apple.systempreferences:", "notes.txt"] {
            #expect(!ReplyLink.opens(try #require(URL(string: link))))
        }
    }
}

struct ChatModelTests {
    @Test func antigravityAndCustomShowOnlyOnceSetUp() {
        #expect(ChatModel.options(current: "sonnet", antigravityInstalled: false, customReady: false).map(\.id) == ["sonnet", "haiku", "opus", "opusplan"])
        #expect(ChatModel.options(current: "sonnet", antigravityInstalled: true, customReady: true).map(\.id)
            == ["sonnet", "haiku", "opus", "opusplan", "antigravity", "custom"])
        #expect(ChatModel.options(current: "custom", antigravityInstalled: false, customReady: false).map(\.id).last == "custom")
    }

    @Test func theCurrentChoiceFollowsTheProvider() {
        #expect(ChatModel.current(provider: "auto", model: "opus", lastChoice: .claude) == "opus")
        #expect(ChatModel.current(provider: "auto", model: "opus", lastChoice: .antigravity) == "antigravity")
        #expect(ChatModel.current(provider: "custom", model: "opus", lastChoice: nil) == "custom")
    }

    @Test func pickingAClaudeModelLeavesAnotherProvider() {
        #expect(ChatModel.choose("opus", provider: "auto", lastChoice: .claude) == ("auto", "opus"))
        #expect(ChatModel.choose("opus", provider: "antigravity", lastChoice: nil) == ("claude", "opus"))
        #expect(ChatModel.choose("haiku", provider: "auto", lastChoice: .antigravity) == ("claude", "haiku"))
        #expect(ChatModel.choose("custom", provider: "auto", lastChoice: .claude) == ("custom", nil))
    }
}

@MainActor
struct RecapTests {
    @Test func aSavedChatGivesTheNextSessionItsLastMessages() throws {
        let log = ChatLog()
        for n in 1...5 {
            log.asked("request \(n)")
            log.ended(.replied("answer \(n)"))
        }
        log.notice("Now using Opus.")
        log.asked("(spoken) pay the invoice")
        log.toolStarted(id: "t1", what: "Opening the bank page", command: nil)
        log.ended(.failed("Glide closed before this finished."))
        var recap = Recap()
        recap.seed(log.turns)
        let preface = try #require(recap.preface)
        #expect(!preface.contains("request 2"))
        #expect(preface.contains("request 3") && preface.contains("answer 5"))
        #expect(!preface.contains("Opus"))
        #expect(preface.contains("did not finish: pay the invoice") && preface.contains("- Opening the bank page"))
        // What the running session already remembers is not replaced.
        recap.seed([])
        #expect(recap.preface == preface)
        recap.clear()
        recap.seed([])
        #expect(recap.preface == nil)
    }

    @Test func anUnfinishedTaskKeepsItsStepsUntilATaskFinishes() throws {
        var recap = Recap()
        recap.add(asked: "find 25 leads", answered: "12 of 25 found. Shall I go on?", unfinishedSteps: ["Opening LinkedIn", "12 of 25 found"])
        let preface = try #require(recap.preface)
        #expect(recap.hasUnfinishedTask)
        #expect(preface.contains("did not finish: find 25 leads"))
        #expect(preface.contains("- 12 of 25 found"))
        recap.add(asked: "go ahead", answered: "Done, 25 of 25.")
        #expect(!recap.hasUnfinishedTask)
        #expect(recap.preface?.contains("did not finish") == false)
        recap.clear()
        #expect(recap.preface == nil)
    }
}
