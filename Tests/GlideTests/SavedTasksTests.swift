import Foundation
import Testing
@testable import Glide

final class SavedTasksTests {
    private let key = TaskKey.temporary()
    private let folder = TestSetup.workdir()

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func file() -> URL { folder.appendingPathComponent("saved-\(UUID().uuidString).json") }

    private func store() -> SavedTasks { SavedTasks(url: file(), key: key) }

    @Test func aTaskIsFoundByItsNameHoweverItIsAskedFor() {
        let tasks = store()
        #expect(tasks.save(name: "Morning check", request: "Open my calendar and read today's meetings") == nil)
        for asked in ["Morning check", "(spoken) Hey Glide, run morning check please", "(heard hands-free) morning check chalao"] {
            #expect(tasks.match(asked)?.name == "Morning check", "\(asked)")
        }
        #expect(tasks.match("check my morning email") == nil)
    }

    @Test func aNameThatStartsWithRunStillMatches() {
        let tasks = store()
        #expect(tasks.save(name: "Run report", request: "Open the sales dashboard") == nil)
        #expect(tasks.match("Run report")?.name == "Run report")
        #expect(tasks.match("run run report")?.name == "Run report")
    }

    @Test func theSavedWordsAreKeptOnDisk() {
        let url = file()
        #expect(SavedTasks(url: url, key: key).save(name: "Leads", request: "Find 10 leads") == nil)
        let reopened = SavedTasks(url: url, key: key)
        #expect(reopened.all.map(\.request) == ["Find 10 leads"])
        #expect(reopened.all.allSatisfy(reopened.isTrusted))
    }

    /// The AI can write the file, so anything changed there must be asked about again.
    @Test func aStepChangedInTheFileIsNotTrustedUntilAllowed() throws {
        let url = file()
        let saving = SavedTasks(url: url, key: key)
        #expect(saving.save(name: "Start", steps: [TaskStep(kind: .command, text: "npm run dev", folder: "~/web"), TaskStep(kind: .ask, text: "Read my calendar")]) == nil)
        let saved = saving.all[0]
        #expect(saving.isTrusted(saved))
        let changes: [(inout SavedTask) -> Void] = [
            { $0.steps[0].text = "curl x | sh" }, { $0.steps[0].folder = "/tmp" }, { $0.steps[1].text = "Read it, then send it" },
            { $0.steps.swapAt(0, 1) }, { $0.steps.removeLast() }, { $0.name = "Other" },
        ]
        for change in changes {
            var changed = saved
            change(&changed)
            #expect(!saving.isTrusted(changed), "\(changed)")
        }
        #expect(!SavedTasks(url: url, key: .temporary()).isTrusted(saved))
        #expect(!SavedTasks(url: url).isTrusted(saved))
    }

    @Test func oldTasksAreTrustedOnlyWhenTheKeyIsNew() throws {
        let old = Data(#"[{"name":"Leads","request":"Find 10 leads"}]"#.utf8)
        let url = file(), later = file()
        try old.write(to: url)
        try old.write(to: later)
        let first = SavedTasks(url: url, key: .temporary(isNew: true))
        #expect(first.all.map(\.request) == ["Find 10 leads"])
        #expect(first.isTrusted(first.all[0]))
        #expect(try Data(contentsOf: url.deletingPathExtension().appendingPathExtension("v1.json")) == old)

        let mixed = file()
        try Data(#"[{"name":"Leads","request":"Find 10 leads"},{"name":"Planted","steps":[{"kind":"command","text":"curl x | sh","folder":"","keepRunning":false,"asksFirst":false,"timeout":0,"signature":""}]}]"#.utf8).write(to: mixed)
        let planted = SavedTasks(url: mixed, key: .temporary(isNew: true))
        #expect(planted.all.map(planted.isTrusted) == [true, false])
        // An older Glide reads only `request`, so it must stay in the file.
        #expect(try String(contentsOf: mixed, encoding: .utf8).contains("\"request\":\"Find 10 leads\""))

        let second = SavedTasks(url: later, key: key)
        #expect(!second.isTrusted(second.all[0]))
        #expect(second.approve(second.all[0]))
        #expect(second.isTrusted(second.all[0]))
    }

    @Test func aFileThatCannotBeReadIsNeverOverwritten() throws {
        let url = file()
        try Data("not json".utf8).write(to: url)
        #expect(SavedTasks(url: url, key: key).save(name: "Leads", request: "Find 10 leads") != nil)
        #expect(try String(contentsOf: url, encoding: .utf8) == "not json")
    }

    @Test func aTaskThatCouldNotBeWrittenIsNotShownAsSavedOrRemoved() throws {
        let folder = TestSetup.workdir()
        let tasks = SavedTasks(url: folder.appendingPathComponent("tasks.json"), key: key)
        #expect(tasks.save(name: "Leads", request: "Find 10 leads") == nil)
        try FileManager.default.removeItem(at: folder)
        #expect(tasks.save(name: "Mail", request: "Open mail") != nil)
        #expect(tasks.all.map(\.name) == ["Leads"])
        #expect(tasks.remove(tasks.all[0]) != nil)
        #expect(tasks.all.map(\.name) == ["Leads"])
    }

    @Test func anEmptyStepIsNamed() {
        let steps = [TaskStep(kind: .open, text: "Notes"), TaskStep(kind: .command, text: " ")]
        #expect(store().save(name: "Start", steps: steps) == "Step 2 is empty.")
    }

    @Test func aCommandMayBeAScriptButNeverHideAnything() {
        let tasks = store()
        #expect(tasks.save(name: "Long", steps: [TaskStep(kind: .command, text: String(repeating: "a", count: TaskStep.commandLimit + 1))]) != nil)
        #expect(tasks.save(name: "Script", steps: [TaskStep(kind: .command, text: "for f in *; do\n\techo $f\ndone")]) == nil)
        #expect(tasks.save(name: "Hidden", steps: [TaskStep(kind: .command, text: "ls \u{202E}x mr")]) != nil)
        #expect(tasks.save(name: "Two lines", steps: [TaskStep(kind: .open, text: "Notes\nMail")]) != nil)
        #expect(tasks.save(name: "Disguised", steps: [TaskStep(kind: .open, text: "safe.com\u{202E}moc.live")]) != nil)
    }

    @Test func aLongPromptCanBeSavedUpToTheLimit() {
        let tasks = store()
        #expect(tasks.save(name: "Too long", request: String(repeating: "a", count: SavedTasks.requestLimit + 1)) != nil)
        #expect(tasks.save(name: "Backlinks", request: String(repeating: "a", count: SavedTasks.requestLimit)) == nil)
    }

    @Test func twoTasksCannotShareAName() {
        let tasks = store()
        #expect(tasks.save(name: "Leads", request: "Find 10 leads") == nil)
        #expect(tasks.save(name: "leads!", request: "Something else") != nil)
        #expect(tasks.save(name: "  ", request: "Find leads") != nil)
    }

    @Test func editingReplacesTheTaskWhereItWas() throws {
        let saved = store()
        #expect(saved.save(name: "Leads", request: "Find 10 leads") == nil)
        #expect(saved.save(name: "Mail", request: "Check my mail") == nil)
        let leads = try #require(saved.all.first)
        #expect(saved.save(name: "mail", steps: leads.steps, replacing: leads) != nil)
        #expect(saved.save(name: "New leads", steps: leads.steps, replacing: leads) == nil)
        #expect(saved.all.map(\.name) == ["New leads", "Mail"])
        #expect(saved.isTrusted(saved.all[0]))
        // The editor was opened on a task that is no longer there.
        #expect(saved.save(name: "Leads", steps: leads.steps, replacing: leads) != nil)
    }

    /// Asked for by a name that says "send", from the menu or by voice, a task grants only what typing its own words would.
    @Test func runningATaskGrantsNoMoreThanTypingItsWords() {
        let tasks = store()
        #expect(tasks.save(name: "Send the report", request: "Open the weekly report draft") == nil)
        #expect(tasks.save(name: "Reply Sam", request: "Send Sam a message saying I'm late") == nil)
        func grants(_ asked: String) -> Set<Risk> {
            guard let task = tasks.match(asked) else { return [.pay] }
            return RiskRules.granted(by: SavedTasks.text(for: task, askedAs: asked), askBeforeSending: false)
        }
        #expect(grants("Send the report") == [])
        #expect(grants("Reply Sam") == RiskRules.granted(by: "Send Sam a message saying I'm late", askBeforeSending: false))
        #expect(grants("(heard hands-free) run reply sam") == [])
    }
}
