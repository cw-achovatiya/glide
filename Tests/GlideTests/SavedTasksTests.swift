import Foundation
import Testing
@testable import Glide

struct SavedTasksTests {
    private func store() -> SavedTasks {
        SavedTasks(url: FileManager.default.temporaryDirectory.appendingPathComponent("saved-\(UUID().uuidString).json"))
    }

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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("saved-\(UUID().uuidString).json")
        #expect(SavedTasks(url: url).save(name: "Leads", request: "Find 10 leads") == nil)
        #expect(SavedTasks(url: url).all == [SavedTask(name: "Leads", request: "Find 10 leads")])
    }

    @Test func twoTasksCannotShareAName() {
        let tasks = store()
        #expect(tasks.save(name: "Leads", request: "Find 10 leads") == nil)
        #expect(tasks.save(name: "leads!", request: "Something else") != nil)
        #expect(tasks.save(name: "  ", request: "Find leads") != nil)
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
