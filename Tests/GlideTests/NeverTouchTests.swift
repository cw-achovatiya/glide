import CoreGraphics
import Foundation
import Testing
@testable import Glide

struct NeverTouchTests {
    private let list = ["com.example.Bank": "Bank", "com.agilebits.onepassword7": "1Password 7"]
    private let bundles: [pid_t: String] = [10: "com.example.Bank", 20: "com.apple.Safari"]

    private func window(_ pid: pid_t, _ rect: CGRect, alpha: Double = 1) -> [String: Any] {
        [kCGWindowOwnerPID as String: pid, kCGWindowBounds as String: rect.dictionaryRepresentation, kCGWindowAlpha as String: alpha]
    }

    private func refusal(front: String?, at points: [CGPoint], windows: NeverTouch.Windows?, list: [String: String]? = nil) -> String? {
        NeverTouch.refusal(front: front, points: points, windows: { windows }, list: list ?? self.list, bundle: { bundles[$0] })
    }

    @Test func anAppIsKnownByItsBundleOrByTheNameOpenTakes() {
        #expect(NeverTouch.blocks(bundle: "COM.EXAMPLE.BANK", in: list))
        #expect(!NeverTouch.blocks(bundle: "com.apple.Safari", in: list))
        // A password manager's menu bar helper is covered; an app the user listed is only itself.
        let passwords = ["com.apple.Passwords": "Passwords"]
        #expect(NeverTouch.blocks(bundle: "com.apple.Passwords.MenuBarExtra", in: passwords))
        #expect(!NeverTouch.blocks(bundle: "com.apple.PasswordsOther", in: passwords))
        #expect(!NeverTouch.blocks(bundle: "com.example.bank.canary", in: list))
        for name in ["Bank", "bank.app", "/Applications/Bank.app", "com.example.bank", "1password 7"] {
            #expect(NeverTouch.blocks(name: name, in: list), "\(name)")
        }
        #expect(!NeverTouch.blocks(name: "Banking News", in: list))
        #expect(NeverTouch.blocksOpening("Notes", app: "Bank", in: list))
        // `open -a Bank` drops the app it is given.
        #expect(NeverTouch.blocksOpening("Bank", app: "TextEdit", in: list))
        // Added on a Mac in German, where Calculator.app is shown as Rechner.
        #expect(NeverTouch.blocks(name: "Calculator", in: ["com.apple.calculator": "Rechner"]))
    }

    @Test func macOSScreenshotKeysAreKnown() {
        for combo in ["cmd+shift+3", "cmd+shift+4", "ctrl+cmd+shift+4", "cmd+shift+5"] {
            #expect(NeverTouch.isScreenshot(combo), "\(combo)")
        }
        #expect(!NeverTouch.isScreenshot("cmd+3") && !NeverTouch.isScreenshot("cmd+shift+t"))
    }

    @Test func anOverlayOnTopDoesNotHideAListedAppUnderneath() {
        var overlay = window(20, CGRect(x: 0, y: 0, width: 1000, height: 800))
        overlay[kCGWindowLayer as String] = 25
        let windows = [overlay, window(10, CGRect(x: 0, y: 0, width: 400, height: 300))]
        #expect(refusal(front: "com.apple.Safari", at: [CGPoint(x: 100, y: 100)], windows: windows) != nil)
    }

    @Test func nothingIsRefusedWhileTheListIsEmpty() {
        #expect(refusal(front: "com.example.Bank", at: [.zero], windows: nil, list: [:]) == nil)
        #expect(NeverTouch.shown(in: nil, list: [:]) == [])
    }

    @Test func everyStepIsRefusedWhileAListedAppIsInFront() {
        #expect(refusal(front: "com.example.Bank", at: [], windows: []) != nil)
    }

    @Test func aPointOverAListedAppsWindowIsRefusedEvenWithAnotherAppInFront() {
        let windows = [window(10, CGRect(x: 0, y: 0, width: 400, height: 300)), window(20, CGRect(x: 0, y: 0, width: 1000, height: 800))]
        #expect(refusal(front: "com.apple.Safari", at: [CGPoint(x: 100, y: 100)], windows: windows) != nil)
        #expect(refusal(front: "com.apple.Safari", at: [CGPoint(x: 600, y: 100)], windows: windows) == nil)
    }

    @Test func anInvisibleWindowDoesNotCountAsOnTop() {
        let windows = [window(10, CGRect(x: 0, y: 0, width: 400, height: 300), alpha: 0), window(20, CGRect(x: 0, y: 0, width: 1000, height: 800))]
        #expect(refusal(front: "com.apple.Safari", at: [CGPoint(x: 100, y: 100)], windows: windows) == nil)
    }

    @Test func whenTheWindowsCannotBeReadAStepAtAPointIsRefused() {
        #expect(refusal(front: "com.apple.Safari", at: [CGPoint(x: 1, y: 1)], windows: nil) != nil)
    }

    @Test func onlyListedAppsWithAWindowOnScreenAreShown() {
        let windows = [window(10, .init(x: 0, y: 0, width: 10, height: 10)), window(20, .init(x: 0, y: 0, width: 10, height: 10))]
        #expect(NeverTouch.shown(in: windows, list: list, bundle: { bundles[$0] }) == [10])
    }

    @Test func theModelIsToldWhatToLeaveAloneOnlyWhenThereIsSomething() {
        #expect(NeverTouch.promptNote([:]).isEmpty)
        let note = NeverTouch.promptNote(list, installed: { _ in true })
        #expect(note.contains("1Password 7") && note.contains("Bank"))
        // The user's own entry is always named; a password manager Glide listed only when it is on this Mac.
        let absent = NeverTouch.promptNote(list, installed: { _ in false })
        #expect(!absent.contains("1Password 7") && absent.contains("Bank"))
    }

    @Test func passwordManagersAreListedOnceAndStayOffWhenRemoved() {
        let defaults = TestSetup.defaults()
        let list = { defaults.dictionary(forKey: "neverTouch") as? [String: String] ?? [:] }
        defaults.set(["com.example.Bank": "Bank", "COM.bitwarden.desktop": "My vault"], forKey: "neverTouch")
        NeverTouch.addPasswordManagers(to: defaults)
        #expect(list()["com.example.Bank"] == "Bank")
        #expect(list()["COM.bitwarden.desktop"] == "My vault" && list()["com.bitwarden.desktop"] == nil)
        #expect(NeverTouch.blocks(bundle: "com.apple.Passwords", in: list()))
        defaults.set(["com.example.Bank": "Bank"], forKey: "neverTouch")
        NeverTouch.addPasswordManagers(to: defaults)
        #expect(list() == ["com.example.Bank": "Bank"])
    }
}
