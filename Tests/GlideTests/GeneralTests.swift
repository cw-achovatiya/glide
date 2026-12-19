import Foundation
import Testing
@testable import Glide

struct ExistingInstallTests {
    private func values(set: [String: Any] = [:], files: [String] = []) throws -> UserDefaults {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("glide-test-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        for name in files { try Data().write(to: home.appendingPathComponent(name)) }
        let d = try #require(UserDefaults(suiteName: "glide-test-\(UUID().uuidString)"))
        for (key, value) in set { d.set(value, forKey: key) }
        Prefs.pinDefaultsOfExistingInstall(d, home: home)
        return d
    }

    @Test func aNewInstallGetsTheNewDefaults() throws {
        let d = try values()
        for key in ["terminalAndFiles", "selfImprove", "selfImproveCode", "language", "guideDone"] {
            #expect(d.object(forKey: key) == nil)
        }
    }

    @Test func someoneAlreadyUsingGlideDoesNotGetTheGuide() throws {
        #expect(try values(files: ["journal.jsonl"]).bool(forKey: "guideDone"))
        #expect(try values(set: ["defaultsVersion": 2]).bool(forKey: "guideDone"))
    }

    @Test func aNewUserWhoQuitMidGuideStillGetsIt() throws {
        let d = try values()
        Prefs.pinDefaultsOfExistingInstall(d, home: FileManager.default.temporaryDirectory.appendingPathComponent("glide-none-\(UUID().uuidString)"))
        #expect(d.object(forKey: "guideDone") == nil)
    }

    @Test(arguments: ["journal.jsonl", "usage.jsonl", "system-prompt.txt"])
    func someoneWhoUsedGlideKeepsTheOldDefaults(file: String) throws {
        let d = try values(files: [file])
        #expect(d.object(forKey: "terminalAndFiles") as? Bool == true)
        #expect(d.object(forKey: "selfImprove") as? Bool == true)
        #expect(d.object(forKey: "selfImproveCode") as? Bool == true)
        #expect(d.string(forKey: "language") == "en-IN")
    }

    @Test func priorSettingsAloneCountAsUseAndChosenValuesSurvive() throws {
        let d = try values(set: ["handsFree": true, "selfImproveCode": false, "language": "fr-FR"])
        #expect(d.object(forKey: "terminalAndFiles") as? Bool == true)
        #expect(d.object(forKey: "selfImproveCode") as? Bool == false)
        #expect(d.string(forKey: "language") == "fr-FR")
    }

    @Test func aNewInstallIsNotTakenForAnOldOneOnItsSecondLaunch() throws {
        let d = try values(set: ["defaultsVersion": 2], files: ["journal.jsonl"])
        #expect(d.object(forKey: "terminalAndFiles") == nil)
    }

    @Test func someoneWhoHadComplexModeOnKeepsFileAccessAndItsModel() throws {
        let d = try values(set: ["defaultsVersion": 2, "complexMode": true, "complexModel": "sonnet", "model": "haiku"])
        #expect(d.object(forKey: "fileAccess") as? Bool == true)
        #expect(d.string(forKey: "model") == "sonnet")
        #expect(d.object(forKey: "complexMode") == nil)
        #expect(d.object(forKey: "complexModel") == nil)
    }

    @Test func fileAccessStaysOffWithoutComplexMode() throws {
        #expect(try values().object(forKey: "fileAccess") == nil)
        let d = try values(set: ["defaultsVersion": 2, "complexMode": false, "model": "haiku"])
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
