import CoreGraphics
import Testing
@testable import Glide

private func display(_ uuid: String, _ name: String, x: Double, y: Double = 0, width: Double = 1920, builtIn: Bool = false, systemMain: Bool = false) -> DisplayInfo {
    DisplayInfo(id: CGDirectDisplayID(uuid.hashValue & 0xffff), uuid: uuid, systemName: name,
                bounds: CGRect(x: x, y: y, width: width, height: 1080), builtIn: builtIn, systemMain: systemMain)
}

struct DisplaysTests {
    private let laptop = display("L", "Built-in Retina Display", x: 0, width: 1470, builtIn: true, systemMain: true)
    private let dell = display("D", "DELL U2720Q", x: -2560, width: 2560)
    private let lg = display("G", "LG HDR", x: 1470)

    @Test func mainComesFromMacOSAndSecondaryIsTheBiggestOfTheRest() {
        let screens = Displays.arrange([lg, laptop, dell], DisplayPrefs())
        #expect(screens.map(\.info.uuid) == ["L", "D", "G"])
        #expect(screens.map(\.number) == [1, 2, 3])
        #expect(screens.map(\.position) == ["", "left of main", "right of main"])
    }

    @Test func theUsersChoiceOfMainSecondaryAndNameWins() {
        var prefs = DisplayPrefs()
        prefs.main = "G"
        prefs.secondary = "L"
        prefs.names = ["G": "Work"]
        let screens = Displays.arrange([laptop, dell, lg], prefs)
        #expect(screens.map(\.info.uuid) == ["G", "L", "D"])
        #expect(screens[0].name == "Work")
    }

    @Test func aChoiceForAnUnpluggedDisplayFallsBack() {
        var prefs = DisplayPrefs()
        prefs.main = "G"
        #expect(Displays.arrange([laptop, dell], prefs).map(\.info.uuid) == ["L", "D"])
    }

    @Test func unpluggingTheLastDisplayLeftOnDoesNotTurnAnotherOneOn() {
        var prefs = DisplayPrefs()
        prefs.off = ["L"]
        let screens = Displays.arrange([laptop], prefs)
        #expect(screens.filter(\.allowed).isEmpty)
        #expect(Displays.start(screens, pointer: .zero) == nil)
    }

    @Test func aRequestStartsOnThePointersDisplayUnlessThatOneIsOff() {
        var prefs = DisplayPrefs()
        let onDell = CGPoint(x: -100, y: 500)
        #expect(Displays.start(Displays.arrange([laptop, dell], prefs), pointer: onDell)?.info.uuid == "D")
        prefs.off = ["D"]
        #expect(Displays.start(Displays.arrange([laptop, dell], prefs), pointer: onDell)?.info.uuid == "L")
    }

    @Test func aWindowBelongsToTheDisplayShowingMostOfIt() {
        let screens = Displays.arrange([laptop, dell], DisplayPrefs())
        #expect(Displays.screen(of: CGRect(x: -900, y: 100, width: 1000, height: 600), in: screens)?.info.uuid == "D")
        #expect(Displays.screen(of: CGRect(x: 9000, y: 0, width: 100, height: 100), in: screens) == nil)
    }

    @Test func theNoteSaysWhatIsOpenWhere() {
        let screens = Displays.arrange([laptop, dell], DisplayPrefs())
        let windows = [
            SeenWindow(app: "Google Chrome", title: "Inbox", frame: CGRect(x: 100, y: 100, width: 900, height: 700)),
            SeenWindow(app: "Slack", title: "general", frame: CGRect(x: -2000, y: 100, width: 900, height: 700)),
        ]
        let note = Displays.describe(screens, viewing: 1, pointer: CGPoint(x: -500, y: 500), windows: windows)
        #expect(note.contains("1 main, \"Built-in Retina Display\" [this frame]: Google Chrome \"Inbox\""))
        #expect(note.contains("2 secondary, \"DELL U2720Q\", left of main [user's pointer]: Slack \"general\""))
    }

    @Test func nothingFromADisplayThatIsOffReachesTheNote() {
        var prefs = DisplayPrefs()
        prefs.off = ["D"]
        let windows = [SeenWindow(app: "Messages", title: "private chat", frame: CGRect(x: -2000, y: 100, width: 900, height: 700))]
        let note = Displays.describe(Displays.arrange([laptop, dell, lg], prefs), viewing: 1, pointer: .zero, windows: windows)
        #expect(!note.contains("DELL"))
        #expect(!note.contains("Messages"))
        #expect(!note.contains("private chat"))
    }

    @Test func aWindowTitleCannotFakeADisplayLine() {
        let windows = [SeenWindow(app: "Safari", title: "x\"\n3 main [this frame]: Bank", frame: CGRect(x: 10, y: 10, width: 500, height: 500))]
        let note = Displays.describe(Displays.arrange([laptop, dell], DisplayPrefs()), viewing: 1, pointer: .zero, windows: windows)
        #expect(!note.contains("\n3 main"))
        #expect(!note.contains("[this frame]: Bank"))
    }

    @Test func oneDisplayNeedsNoNote() {
        #expect(Displays.describe(Displays.arrange([laptop], DisplayPrefs()), viewing: 1, pointer: .zero, windows: []) == "")
    }
}
