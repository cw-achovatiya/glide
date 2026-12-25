import AppKit
import Foundation
import Testing
@testable import Glide

struct AskModeTests {
    private static let keys = ["askBeforeSending", "ultraFree", "unrestricted"]

    private func saved(_ switches: [Bool]) -> UserDefaults {
        let d = TestSetup.defaults()
        for (key, on) in zip(Self.keys, switches) { d.set(on, forKey: key) }
        return d
    }

    /// Only the ones that are written.
    private func switches(_ d: UserDefaults) -> [Bool] { Self.keys.compactMap { d.object(forKey: $0) as? Bool } }

    /// Every combination older versions could store. An update must leave them as they are.
    @Test(arguments: [
        ([false, false, false], AskMode.balanced), ([true, false, false], .careful), ([false, true, false], .relaxed), ([true, true, false], .relaxed),
        ([false, false, true], .unrestricted), ([true, false, true], .unrestricted), ([false, true, true], .unrestricted), ([true, true, true], .unrestricted),
    ])
    func eachStoredCombinationShowsAsOneModeAndSurvives(stored: [Bool], mode: AskMode) {
        let d = saved(stored)
        d.set(3, forKey: "defaultsVersion")
        Prefs.pinDefaultsOfExistingInstall(d, preferred: ["en-US"], supported: ["en-US"], optionTypes: { false })
        #expect(AskMode.saved(in: d) == mode)
        mode.use(in: d)
        #expect(switches(d) == stored)
    }

    @Test func nothingStoredIsBalancedAndStaysUnwritten() {
        let d = TestSetup.defaults()
        #expect(AskMode.saved(in: d) == .balanced)
        AskMode.balanced.use(in: d)
        #expect(switches(d).isEmpty)
    }

    @Test func pickingAModeStoresTheSameForEveryone() {
        for stored in [[false, false, true], [true, false, true], [true, true, true]] {
            for (mode, expected) in [(AskMode.careful, [true, false, false]), (.balanced, [false, false, false]), (.relaxed, [false, true, false])] {
                let d = saved(stored)
                mode.use(in: d)
                #expect(switches(d) == expected)
            }
        }
    }

    @Test func turningUnrestrictedOffGoesBackToTheModeBefore() {
        for mode in AskMode.choices {
            let d = TestSetup.defaults()
            mode.use(in: d)
            AskMode.unrestricted.use(in: d)
            #expect(AskMode.saved(in: d) == .unrestricted)
            AskMode.turnOffUnrestricted(in: d)
            #expect(AskMode.saved(in: d) == mode)
        }
    }
}

struct PermissionNoteTests {
    @Test func someoneWhoIsNotAnAdministratorIsToldWhoCanAllowIt() throws {
        let screen = try #require(Permission.all.first { $0.title == "Screen Recording" })
        let microphone = try #require(Permission.all.first { $0.title == "Microphone" })
        #expect(screen.note(asked: true, stuck: false, isAdmin: false).contains("administrator"))
        #expect(screen.note(asked: true, stuck: true, isAdmin: false).contains("Reopen Glide"))
        #expect(screen.note(asked: true, stuck: true, isAdmin: true) == screen.stuckNote)
        #expect(screen.note(asked: false, stuck: false, isAdmin: false) == screen.why)
        #expect(microphone.note(asked: true, stuck: false, isAdmin: false) == microphone.why)
    }
}

struct SettingsPlacesTests {
    @Test func everyCardCanBeFoundAndEveryTabShows() {
        #expect(Set(SettingsSearch.all.map(\.section)) == Set(SettingsSection.allCases))
        #expect(Set(SettingsSearch.all.map(\.title)).count == SettingsSearch.all.count)
        #expect(SettingsTab.shown(canLearn: true) == SettingsTab.allCases)
        #expect(!SettingsTab.shown(canLearn: false).contains(.learning))
    }

    /// The menu bar still opens these two the old way.
    @Test func aSectionOpensOnTheTabThatHoldsItNow() {
        let model = SettingsModel()
        model.open(.general, section: "shortcuts")
        #expect(model.tab == .shortcuts && model.scrollTarget == "shortcuts")
        model.open(.general, section: "saved")
        #expect(model.tab == .tasks)
        model.open(.permissions)
        #expect(model.tab == .permissions && model.scrollTarget == nil)
    }

    @Test func searchMatchesEveryTypedWordAndPutsTitlesFirst() {
        #expect(SettingsSearch.results("  ").isEmpty)
        #expect(SettingsSearch.results("dark horse zebra").isEmpty)
        #expect(SettingsSearch.results("API key").first?.title == "API key")
        #expect(SettingsSearch.results("chatgpt").first?.section == .connection)
        #expect(SettingsSearch.results("model").first?.title == "Model")
        #expect(SettingsSearch.results("e").count == 8)
        for name in ["ultra free", "standard", "relaxed", "unrestricted"] { #expect(SettingsSearch.results(name).first?.section == .asking) }
        #expect(SettingsSearch.results("lessons", canLearn: false).isEmpty)
        #expect(SettingsSearch.results("lessons", canLearn: true).first?.section == .learning)
    }

    @Test func aSwitchWithoutEffectShowsOffAndKeepsTheChoice() {
        var saved = true
        let model = SettingsModel()
        let blocked = model.binding({ saved }, { saved = $0 }, while: false)
        #expect(!blocked.wrappedValue)
        blocked.wrappedValue = false
        #expect(saved)
        model.binding({ saved }, { saved = $0 }, while: true).wrappedValue = false
        #expect(!saved)
    }

    @Test func updatesOffSaysWhatToDo() {
        func why(_ path: String, developer: Bool = false, writable: Bool = true) -> String {
            UpdatesOff.reason(isDeveloperBuild: developer, location: URL(fileURLWithPath: path)) { _ in writable }
        }
        #expect(why("/private/var/folders/x/AppTranslocation/1/d/Glide.app").contains("Move Glide to your Applications folder"))
        #expect(why("/Volumes/Glide/Glide.app", writable: false).contains("Move Glide to your Applications folder"))
        #expect(why("/Applications/Glide.app", writable: false).contains("Ask an administrator"))
        #expect(!why("/Applications/Glide.app", developer: true, writable: false).contains("Move Glide"))
        #expect(!why("/Applications/Glide.app").contains("Move Glide"))
    }
}

struct WordListTests {
    @Test func aReplacementLineAddsOnlyWhatIsWritten() {
        #expect(Prefs.words(in: "Priya\nmy mail, my email => sam@example.com\nAcme") == ["Priya", "sam@example.com", "Acme"])
        #expect(Prefs.words(in: "my address => " + String(repeating: "x", count: 51)).isEmpty)
    }

    @Test func openAppsNeverPushOutTheUsersWords() {
        let own = (1...99).map { "word\($0)" }
        #expect(Prefs.recogniserWords(own: own, apps: ["Notes", "Mail"]) == own + ["Notes"])
        #expect(Prefs.recogniserWords(own: ["notes"], apps: ["Notes", "Mail"]) == ["notes", "Mail"])
    }
}

struct ActivitySettingsTests {
    @Test func aTotalNobodyPricedIsNotZeroDollars() {
        let used = Tokens(input: 10)
        #expect(ActivitySettings.total([:]) == Usage.dollars(0))
        #expect(ActivitySettings.total(["task": (used, nil)]) == "Unpriced")
        #expect(ActivitySettings.total(["task": (used, nil), "dictation": (used, 1.5)]) == Usage.dollars(1.5))
        #expect(ActivitySettings.total(["task": (Tokens(), nil)]) == Usage.dollars(0))
    }

    @Test func askingAgainKeepsOverheardSpeechMarked() {
        func record(_ request: String) -> TaskRecord { TaskRecord(at: "2026-12-20T10:00:00Z", request: request, outcome: "finished") }
        #expect(record("(spoken) Open Mail").again == "Open Mail")
        #expect(record("(heard hands-free) Open Mail").again == "(heard hands-free) Open Mail")
        #expect(record("(heard hands-free) Open Mail").words == "Open Mail")
        #expect(record(String(repeating: "a", count: TaskRecord.kept)).again == nil)
    }

    @Test func requestsAreNewestFirstAndEachOnce() throws {
        let folder = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: folder) }
        let line = { (minute: Int) in #"{"at":"2026-12-20T10:0\#(minute):00Z","request":"Open Mail","outcome":"finished"}"# }
        try [line(1), line(2), "broken", line(2)].joined(separator: "\n")
            .write(to: folder.appendingPathComponent("journal.jsonl"), atomically: true, encoding: .utf8)
        #expect(TaskRecord.recent(in: folder).map(\.at) == ["2026-12-20T10:02:00Z", "2026-12-20T10:01:00Z"])
    }
}

struct CommandBoxTests {
    @Test func aCommandShowsEveryLineIncludingAnEmptyLastOne() {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        func height(_ text: String, _ width: CGFloat = 400) -> CGFloat { CommandText.height(of: text, font: font, width: width) }
        let one = height("ls")
        #expect(height("") == one)
        #expect(height("ls\n") > one)
        #expect(height("ls\npwd\nid") > height("ls\npwd"))
        #expect(height(String(repeating: "long ", count: 40), 200) > one * 3)
    }
}
