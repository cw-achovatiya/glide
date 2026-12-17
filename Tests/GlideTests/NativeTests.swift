import Foundation
import Testing
@testable import Glide

struct NativeParserTests {
    // Made-up apps: nothing here may depend on what is installed.
    private static let apps = ["Acme Writer", "Orbit", "Northwind Mail", "Northwind Calendar", "Pixel Lab 2", "Music"]

    @Test(arguments: [
        ("open orbit", NativeAction.open(target: "Orbit")),
        ("Launch Acme Writer", .open(target: "Acme Writer")),
        ("(spoken) Hey Glide, can you open the orbit app please?", .open(target: "Orbit")),
        ("open music", .open(target: "Music")),
        ("open youtube.com", .open(target: "youtube.com")),
        ("go to youtube dot com", .open(target: "youtube.com")),
        ("open https://example.com/page", .open(target: "https://example.com/page")),
        ("open www.google.co.in", .open(target: "www.google.co.in")),
        ("open ~/Projects/notes.txt", .open(target: "~/Projects/notes.txt")),
        ("Open https://youtu.be/AbC", .open(target: "https://youtu.be/AbC")),
        ("open downloads", .open(target: "~/Downloads")),
        ("show me my downloads folder", .open(target: "~/Downloads")),
        ("open the music folder", .open(target: "~/Music")),
        ("open the trash", .openTrashFolder),
        ("open wifi settings", .settingsPane("wifi")),
        ("open display settings", .settingsPane("displays")),
        ("go to bluetooth settings", .settingsPane("bluetooth")),
        ("open volume settings", .settingsPane("sound")),
        ("open settings", .open(target: "System Settings")),
        ("find the file budget report", .findFiles(query: "budget report")),
        ("where is the tax file", .findFiles(query: "tax")),
        ("search spotlight for invoice", .findFiles(query: "invoice")),
        ("find files named notes", .findFiles(query: "notes")),
        ("set volume to 30", .setVolume(percent: 30)),
        ("set the volume to 45 percent", .setVolume(percent: 45)),
        ("turn the volume up", .changeVolume(delta: 10)),
        ("volume down", .changeVolume(delta: -10)),
        ("turn up the volume by 20", .changeVolume(delta: 20)),
        ("mute", .mute(true)),
        ("unmute the sound", .mute(false)),
        ("turn on dark mode", .darkMode(true)),
        ("dark mode off", .darkMode(false)),
        ("switch to light mode", .darkMode(false)),
        ("dark mode", .darkMode(nil)),
        ("lock the screen", .lockScreen),
        ("put the display to sleep", .sleepDisplay),
        ("take a screenshot", .screenshot(selection: false)),
        ("take a screenshot of part of the screen", .screenshot(selection: true)),
    ])
    func recognisesShortRequests(text: String, action: NativeAction) {
        #expect(NativeParser.parse(text, apps: Self.apps) == action)
    }

    @Test(arguments: [
        ("youtube.com kholo", NativeAction.open(target: "youtube.com")),
        ("downloads folder khol do", .open(target: "~/Downloads")),
        ("orbit open karo", .open(target: "Orbit")),
        ("bluetooth settings kholo", .settingsPane("bluetooth")),
        ("volume badhao", .changeVolume(delta: 10)),
        ("volume kam karo", .changeVolume(delta: -10)),
        ("mute karo", .mute(true)),
        ("dark mode chalu karo", .darkMode(true)),
        ("dark mode band karo", .darkMode(false)),
        ("budget file kahan hai", .findFiles(query: "budget")),
    ])
    func recognisesHinglish(text: String, action: NativeAction) {
        #expect(NativeParser.parse(text, apps: Self.apps) == action)
    }

    @Test(arguments: [
        "open orbit and write a note", "open orbit then search for cats", "orbit kholo aur note likho",
        "search the weather", "what is the weather today", "open it", "open the file I sent yesterday",
        "open northwind", "open something else", "open", "", "show orbit", "open notes.txt",
        "open chrome settings", "change sound settings", "turn the volume up on the video", "volume",
        "where is the file", "open the downloads folder in the second window please now",
    ])
    func everythingElseGoesToTheModel(text: String) {
        #expect(NativeParser.parse(text, apps: Self.apps) == nil)
    }

    @Test(arguments: [
        "empty the trash", "delete the file report", "shut down the mac", "shutdown", "restart the computer",
        "log out", "quit all apps", "remove downloads folder", "close orbit", "sign out",
    ])
    func destructiveRequestsAreNeverNative(text: String) {
        #expect(NativeParser.parse(text, apps: Self.apps) == nil)
    }

    @Test(arguments: [
        ("youtube.com", true), ("www.google.co.in", true), ("docs.example.dev/start", true),
        ("notes.txt", false), ("file.md", false), ("youtube", false), ("1.5", false),
    ])
    func domainsAreStrict(text: String, isDomain: Bool) {
        #expect(NativeParser.isDomain(text) == isDomain)
    }
}

/// Records what the executor asked of the Mac.
private final class FakeSystem: NativeSystem {
    var opened: [String] = []
    var urls: [String] = []
    var runs: [[String]] = []
    var keys: [String] = []
    var front: String?
    /// The settings page id after which System Settings comes to the front.
    var frontAfter: String?
    var output: String? = ""
    var found: [String] = []

    func open(_ target: String) async throws { opened.append(target) }
    func openURL(_ url: URL) async -> Bool {
        urls.append(url.absoluteString)
        if let frontAfter, url.absoluteString.hasSuffix(frontAfter) { front = SettingsPanes.bundleID }
        return true
    }
    func frontmostBundleID() async -> String? { front }
    func run(_ tool: String, _ arguments: [String], timeout: Double) async -> String? {
        runs.append([tool] + arguments)
        return output
    }
    func press(_ combo: String, layoutAware: Bool) async throws { keys.append(combo) }
    func spotlight(_ words: [String], limit: Int, within seconds: Double) async -> [String] { found }
    func fileExists(_ path: String) -> Bool { false }
}

struct NativeExecutorTests {
    private func executor(_ system: FakeSystem) -> NativeExecutor { NativeExecutor(system: system, settleTimeout: 0.2) }

    @Test func settingsUsesTheNewPageWhenItComesForward() async {
        let system = FakeSystem()
        system.frontAfter = "com.apple.BluetoothSettings"
        let result = await executor(system).run(.settingsPane("bluetooth"))
        #expect(result.ok)
        #expect(system.urls == ["x-apple.systempreferences:com.apple.BluetoothSettings"])
    }

    @Test func settingsFallsBackToTheLegacyPage() async {
        let system = FakeSystem()
        system.frontAfter = "com.apple.preferences.Bluetooth"
        let result = await executor(system).run(.settingsPane("bluetooth"))
        #expect(result.ok)
        #expect(system.urls.count == 2)
    }

    @Test func settingsFailsSoTheModelTakesOver() async {
        let system = FakeSystem()
        #expect(await executor(system).run(.settingsPane("sound")).ok == false)
        #expect(system.urls.count == 2)
        #expect(await executor(system).run(.settingsPane("not a page")).ok == false)
    }

    @Test(arguments: [(150, 100), (-5, 0), (40, 40)])
    func volumeIsClamped(asked: Int, expected: Int) async {
        let system = FakeSystem()
        _ = await executor(system).run(.setVolume(percent: asked))
        #expect(system.runs.last == ["/usr/bin/osascript", "-e", "set volume output volume \(expected)"])
    }

    @Test func aFailedScriptIsAFailure() async {
        let system = FakeSystem()
        system.output = nil
        #expect(await executor(system).run(.mute(true)).ok == false)
    }

    @Test func opensDomainsAsWebsitesAndExpandsHome() async {
        let system = FakeSystem()
        _ = await executor(system).run(.open(target: "youtube.com"))
        _ = await executor(system).run(.open(target: "~/Downloads"))
        _ = await executor(system).run(.open(target: "Orbit"))
        #expect(system.opened == ["https://youtube.com", NSHomeDirectory() + "/Downloads", "Orbit"])
    }

    @Test func screenshotsUseTheSystemShortcuts() async {
        let system = FakeSystem()
        _ = await executor(system).run(.screenshot(selection: false))
        _ = await executor(system).run(.screenshot(selection: true))
        #expect(system.keys == ["cmd+shift+3", "cmd+shift+4"])
    }

    @Test func foundFilesListNameAndFolder() {
        let result = NativeExecutor.found("budget", paths: ["/Users/a/Documents/Budget.xlsx", "/Users/a/budget.txt", "/Volumes/X/budget 2.pdf"], home: "/Users/a")
        #expect(result.ok)
        #expect(result.message == "Found 3 files for “budget”:")
        #expect(result.detail == ["Budget.xlsx in ~/Documents", "budget.txt in ~", "budget 2.pdf in /Volumes/X"])
        #expect(NativeExecutor.found("x", paths: [], home: "/Users/a").detail.isEmpty)
    }

    @Test func toolInputBecomesActions() throws {
        #expect(try NativeAction.fromTool(["do": "open", "target": "Orbit"]) == .open(target: "Orbit"))
        #expect(try NativeAction.fromTool(["do": "settings", "target": "Wi-Fi"]) == .settingsPane("wifi"))
        #expect(try NativeAction.fromTool(["do": "settings"]) == .open(target: "System Settings"))
        #expect(try NativeAction.fromTool(["do": "volume", "change": -10]) == .changeVolume(delta: -10))
        #expect(try NativeAction.fromTool(["do": "dark_mode"]) == .darkMode(nil))
        #expect(throws: GlideError.self) { try NativeAction.fromTool(["do": "empty_trash"]) }
        #expect(throws: GlideError.self) { try NativeAction.fromTool(["do": "open"]) }
    }
}
