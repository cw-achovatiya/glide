import Foundation
import Testing
@testable import Glide

struct ExistingInstallTests {
    /// A Mac in Italian in Germany: older versions fell back to US English there.
    private func pin(_ d: UserDefaults, optionTypes: Bool = false) {
        Prefs.pinDefaultsOfExistingInstall(d, preferred: ["it-DE"], supported: ["it-IT", "en-US"], optionTypes: { optionTypes })
    }

    private func values(set: [String: Any] = [:]) -> UserDefaults {
        let d = TestSetup.defaults()
        for (key, value) in set { d.set(value, forKey: key) }
        pin(d)
        return d
    }

    @Test func aNewInstallGetsTheNewDefaults() {
        let d = values()
        for key in ["terminalAndFiles", "selfImprove", "selfImproveCode", "language", "guideDone", "handsFreeNeedsName", "hindiInRoman", "dictationKey"] {
            #expect(d.object(forKey: key) == nil)
        }
        #expect(d.bool(forKey: "startedWithConnections"))
    }

    @Test func onlyANewInstallGetsAnotherVoiceTypingKeyForItsKeyboard() {
        let new = TestSetup.defaults(), old = TestSetup.defaults()
        old.set(3, forKey: "defaultsVersion")
        for d in [new, old] { pin(d, optionTypes: true) }
        #expect(new.string(forKey: "dictationKey") == "rightCommand")
        #expect(old.object(forKey: "dictationKey") == nil)
    }

    @Test func anUpdateFromVersion3ChangesNothingTheUserHas() {
        // Still in the guide, with a model picked in it, and with none of the changed settings touched.
        let d = values(set: ["defaultsVersion": 3, "startedWithConnections": true, "model": "opus"])
        #expect(d.object(forKey: "handsFreeNeedsName") as? Bool == false)
        #expect(d.object(forKey: "hindiInRoman") as? Bool == true)
        #expect(d.string(forKey: "language") == "en-US")
        for key in ["guideDone", "terminalAndFiles", "selfImprove"] { #expect(d.object(forKey: key) == nil) }

        let chosen = values(set: ["defaultsVersion": 3, "handsFreeNeedsName": true, "language": "fr-FR"])
        #expect(chosen.object(forKey: "handsFreeNeedsName") as? Bool == true)
        #expect(chosen.string(forKey: "language") == "fr-FR")
    }

    @Test func someoneAlreadyUsingGlideDoesNotGetTheGuide() {
        #expect(values(set: ["model": "opus"]).bool(forKey: "guideDone"))
        #expect(values(set: ["defaultsVersion": 2]).bool(forKey: "guideDone"))
    }

    @Test func aNewUserWhoQuitMidGuideStillGetsIt() {
        let d = values()
        pin(d)
        #expect(d.object(forKey: "guideDone") == nil)
    }

    @Test func aNewUserWhoFinishesTheGuideIsNotTakenForAnOlderOne() {
        let new = values(), old = values(set: ["model": "opus"])
        new.set(true, forKey: "guideDone")
        #expect(!ConnectionMemory(new).isExistingUser)
        #expect(ConnectionMemory(old).isExistingUser)
    }

    @Test func someoneWhoUsedGlideKeepsTheOldDefaults() {
        let d = values(set: ["improvedOn": "2026-10-01"])
        #expect(d.object(forKey: "terminalAndFiles") as? Bool == true)
        #expect(d.object(forKey: "selfImprove") as? Bool == true)
        #expect(d.object(forKey: "selfImproveCode") as? Bool == true)
        #expect(d.string(forKey: "language") == "en-IN")
    }

    @Test func priorSettingsAloneCountAsUseAndChosenValuesSurvive() {
        let d = values(set: ["handsFree": true, "selfImproveCode": false, "language": "fr-FR"])
        #expect(d.object(forKey: "terminalAndFiles") as? Bool == true)
        #expect(d.object(forKey: "selfImproveCode") as? Bool == false)
        #expect(d.string(forKey: "language") == "fr-FR")
    }

    @Test func aNewInstallIsNotTakenForAnOldOneOnItsSecondLaunch() {
        let d = values(set: ["defaultsVersion": 2])
        #expect(d.object(forKey: "terminalAndFiles") == nil)
    }

    @Test func someoneWhoHadComplexModeOnKeepsFileAccessAndItsModel() {
        let d = values(set: ["defaultsVersion": 2, "complexMode": true, "complexModel": "sonnet", "model": "haiku"])
        #expect(d.object(forKey: "fileAccess") as? Bool == true)
        #expect(d.string(forKey: "model") == "sonnet")
        #expect(d.object(forKey: "complexMode") == nil)
        #expect(d.object(forKey: "complexModel") == nil)
    }

    @Test func fileAccessStaysOffWithoutComplexMode() {
        #expect(values().object(forKey: "fileAccess") == nil)
        let d = values(set: ["defaultsVersion": 2, "complexMode": false, "model": "haiku"])
        #expect(d.object(forKey: "fileAccess") == nil)
        #expect(d.string(forKey: "model") == "haiku")
        #expect(d.object(forKey: "complexMode") == nil)
    }
}

struct DefaultLanguageTests {
    @Test(arguments: [
        (["fr-FR", "en-US"], "fr-FR"), (["zh-Hans-CN"], "zh-CN"), (["xx-YY"], "en-US"), ([], "en-US"),
    ])
    func followsTheSystemWhenTheRecogniserCan(preferred: [String], expected: String) {
        #expect(Prefs.defaultLanguage(preferred: preferred, supported: ["fr-FR", "zh-CN", "en-US"]) == expected)
    }

    @Test(arguments: [
        (["it-DE"], "it-IT"), (["es-AR"], "es-419"), (["es-ES"], "es-ES"), (["ar-EG"], "ar-SA"), (["de-LU"], "de-DE"), (["zh-Hant-MO"], "zh-TW"),
        (["en-DE", "de-DE"], "en-US"), (["xx-YY", "de-DE"], "de-DE"), (["da-DE"], "da-DK"),
    ])
    func keepsTheLanguageWhenOnlyTheRegionIsUnknown(preferred: [String], expected: String) {
        let supported: Set = ["it-CH", "it-IT", "es-419", "es-CL", "es-ES", "ar-SA", "de-AT", "de-DE", "zh-CN", "zh-TW", "en-AE", "en-US", "da-DK"]
        #expect(Prefs.defaultLanguage(preferred: preferred, supported: supported) == expected)
    }
}

struct JournalCleanupTests {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent("glide-test-\(UUID().uuidString)")

    private func set(lines: Int, seen: Int) throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent("improve"), withIntermediateDirectories: true)
        let text = (0..<lines).map { "{\"n\":\($0)}\n" }.joined()
        try text.write(to: home.appendingPathComponent("journal.jsonl"), atomically: true, encoding: .utf8)
        try "{\"journal_lines\": \(seen)}".write(to: home.appendingPathComponent("improve/state.json"), atomically: true, encoding: .utf8)
    }

    private func unreviewed() throws -> [String] {
        let data = try Data(contentsOf: home.appendingPathComponent("improve/state.json"))
        let state = try #require(JSONSerialization.jsonObject(with: data) as? [String: Int])
        let text = (try? String(contentsOf: home.appendingPathComponent("journal.jsonl"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").dropFirst(try #require(state["journal_lines"])).map(String.init)
    }

    // Cursor inside the kept part, and cursor pointing into the part that is dropped.
    @Test(arguments: [(8, ["{\"n\":8}", "{\"n\":9}"]), (2, (5..<10).map { "{\"n\":\($0)}" })])
    func trimmingKeepsTheReviewCursorOnTheSameTask(seen: Int, expected: [String]) throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try set(lines: 10, seen: seen)
        Journal.trim(in: home, keep: 5)
        #expect(try unreviewed() == expected)
    }

    @Test func nothingIsRemovedWhileAReviewIsRunning() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try set(lines: 10, seen: 8)
        let fd = open(home.appendingPathComponent("improve/lock").path, O_RDWR | O_CREAT, 0o600)
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX) == 0)
        Journal.trim(in: home, keep: 5)
        #expect(!Journal.deleteActivity(in: home))
        #expect(try unreviewed() == ["{\"n\":8}", "{\"n\":9}"])
    }

    @Test func deletingClearsBothFilesAndRestartsTheCursor() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try set(lines: 10, seen: 8)
        try Data().write(to: home.appendingPathComponent("usage.jsonl"))
        #expect(Journal.deleteActivity(in: home))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("usage.jsonl").path))
        try "{\"n\":99}\n".write(to: home.appendingPathComponent("journal.jsonl"), atomically: true, encoding: .utf8)
        #expect(try unreviewed() == ["{\"n\":99}"])
    }
}

struct GatePromptTests {
    @Test func hindiHintsOnlyForPeopleWhoSpeakIt() {
        #expect(gatePrompt(language: "en-IN").contains("mixes English and Hindi"))
        #expect(gatePrompt(language: "hi-IN").contains("ruk jao"))
        let french = gatePrompt(language: "fr-FR")
        #expect(french.contains("French"))
        for word in ["Hindi", "kholo", "ruk jao", "bhai"] { #expect(!french.contains(word)) }
    }
}

struct ClaudeStatusTests {
    @Test(arguments: [
        ("{\"loggedIn\": true, \"other\": 1}", ClaudeStatus.ready), ("{\"loggedIn\": false}", .signedOut), ("", .unknown),
    ])
    func readsLoggedIn(output: String, expected: ClaudeStatus) {
        #expect(ClaudeStatus.parse(Data(output.utf8)) == expected)
    }
}
