import Testing
@testable import Glide

struct InstantTests {
    @Test(arguments: [
        ("scroll down", InstantCommand.scroll(dy: 400)),
        ("(spoken) Scroll down.", .scroll(dy: 400)),
        ("(heard hands-free) Glide, scroll up please", .scroll(dy: -400)),
        ("scroll down a bit", .scroll(dy: 150)),
        ("page down", .key("pagedown")),
        ("page up", .key("pageup")),
        ("next tab", .key("ctrl+tab")),
        ("Go to the previous tab", .key("ctrl+shift+tab")),
        ("Open a new tab.", .key("cmd+t")),
        ("reload the page", .key("cmd+r")),
    ])
    func matches(text: String, command: InstantCommand) {
        #expect(Instant.match(text, front: Self.browser) == command)
    }

    private static let browser = "com.apple.Safari"

    /// ⌘R is Run in Xcode and Reply in Mail, so the same words go to the model there.
    @Test(arguments: [
        ("reload the page", "com.apple.dt.Xcode", false), ("reload the page", "com.apple.mail", false), ("reload the page", browser, true),
        ("reload the page", "com.apple.finder", false), ("go back", "com.apple.mail", false), ("go back", "com.apple.finder", true),
        ("new tab", "com.apple.Terminal", true), ("new tab", "com.apple.mail", false), ("next tab", "com.apple.mail", false),
        ("next tab", "com.apple.finder", true), ("zoom in", "com.apple.mail", true), ("scroll down", "com.apple.mail", true),
    ])
    func tabAndPageKeysNeedAnAppThatHasThem(text: String, front: String, runs: Bool) {
        #expect((Instant.match(text, front: front) != nil) == runs)
        #expect(Instant.match("reload the page", front: nil) == nil)
    }

    @Test(arguments: [
        ("reopen closed tab", "cmd+shift+t"), ("Switch to tab 3.", "cmd+3"), ("go to tab eight", "cmd+8"), ("last tab", "cmd+9"),
        ("select the address bar", "cmd+l"), ("find on page", "cmd+f"), ("scroll to the top", "cmd+up"), ("scroll to the bottom", "cmd+down"),
    ])
    func browserCommandsNeedABrowser(text: String, combo: String) {
        #expect(Instant.match(text, front: Self.browser) == .key(combo))
        #expect(Instant.match(text, front: "com.apple.mail") == nil)
        #expect(Instant.match(text, front: Self.browser)?.needsNoCheck == false)
    }

    @Test func aScrollThatMovesNothingIsNoticed() async throws {
        var looks = 0
        #expect(try await Instant.moved { looks += 1; return looks == 2 })
        #expect(looks == 2)
        #expect(try await !Instant.moved { false })
    }

    // Made-up apps: nothing here may depend on what is installed.
    private static let apps = ["Acme Writer", "Orbit", "Northwind Mail", "Northwind Calendar", "Pixel Lab 2"]

    @Test(arguments: [
        ("open orbit", "Orbit"), ("Can you open Acme Writer?", "Acme Writer"), ("open writer", "Acme Writer"),
        ("open the orbit app", "Orbit"), ("Glide, please open Pixel Lab 2", "Pixel Lab 2"),
    ])
    func opensWhateverIsInstalledByName(text: String, app: String) {
        #expect(Instant.match(text, apps: Self.apps) == .open(app))
    }

    @Test(arguments: [
        "open northwind", "open something else", "open orbit and write a note", "open the file I sent yesterday", "open",
    ])
    func unclearOrLongerOpenRequestsGoToTheModel(text: String) {
        #expect(Instant.match(text, apps: Self.apps) == nil)
    }

    @Test(arguments: [
        ("scroll a little", InstantCommand.scroll(dy: 150)), ("Scroll down a little bit.", .scroll(dy: 150)),
        ("go back", .key("cmd+[")), ("can you go forward", .key("cmd+]")), ("zoom in", .key("cmd+=")),
    ])
    func moreEverydayCommands(text: String, command: InstantCommand) {
        #expect(Instant.match(text, front: Self.browser) == command)
    }

    @Test(arguments: [
        ("minimise this", InstantCommand.window(.minimized)), ("Minimize this window.", .window(.minimized)),
        ("search YouTube for lo-fi beats", .web("https://www.youtube.com/results?search_query=lo%2Dfi%20beats")),
        ("google c++ tutorial", .web("https://www.google.com/search?q=c%2B%2B%20tutorial")),
        ("(spoken) Hey Glide, google 3.5mm jack please.", .web("https://www.google.com/search?q=3%2E5mm%20jack")),
        ("Search Google for swift testing", .web("https://www.google.com/search?q=swift%20testing")),
        ("google weather in pune", .web("https://www.google.com/search?q=weather%20in%20pune")),
    ])
    func windowsAndSearches(text: String, command: InstantCommand) {
        #expect(Instant.match(text) == command)
    }

    @Test(arguments: [
        "minimise this tab", "minimise", "search youtube for lo-fi and play the first one", "search youtube", "google",
        "search bing for lo-fi", "google this", "search google for this error", "google it",
    ])
    func unclearWindowAndSearchRequestsGoToTheModel(text: String) {
        #expect(Instant.match(text) == nil)
    }

    @Test func aBrowsersOtherChannelsHaveTabsAndItsWebAppsDoNot() {
        for bundle in ["com.google.Chrome.dev", "com.brave.Browser.nightly", "ai.perplexity.comet"] { #expect(TabbedApps.hasTabs(bundle), "\(bundle)") }
        for bundle in ["com.google.Chrome.app.abcdef", "com.apple.Safari.WebApp.1234", "com.google.ChromeRemoteDesktop"] { #expect(!TabbedApps.hasTabs(bundle), "\(bundle)") }
    }

    @Test func anAppIsFoundByTheNameTheMacShows() {
        let shown = ["/System/Applications/Calculator.app": "Rechner", "/Applications/Orbit.app": "Orbit"]
        #expect(InstalledApps.path(shownAs: "rechner", in: shown) == "/System/Applications/Calculator.app")
        #expect(InstalledApps.path(shownAs: "Rechner.app", in: shown) == "/System/Applications/Calculator.app")
        #expect(InstalledApps.path(shownAs: "Rechnung", in: shown) == nil)
    }

    @Test func finderIsAnAppLikeAnyOther() {
        #expect(InstalledApps.names.contains("Finder"))
    }

    @Test func anAppNamedGoogleSomethingIsNotASearch() {
        #expect(Instant.match("(spoken) Google Chrome", apps: ["Google Chrome"]) == nil)
        #expect(Instant.match("google chrome tips", apps: ["Google Chrome"]) == .web("https://www.google.com/search?q=chrome%20tips"))
    }

    @Test(arguments: ["open orbit", "go back", "go forward", "zoom in", "minimise this", "google lo-fi", "reload the page", "new tab"])
    func overheardWordsAreCheckedFirstForTheseCommands(text: String) {
        #expect(Instant.match(text, apps: Self.apps, front: Self.browser)?.needsNoCheck == false)
    }

    @Test(arguments: ["scroll down", "scroll a little", "page down", "next tab"])
    func theseRunAtOnce(text: String) {
        #expect(Instant.match(text, apps: Self.apps, front: Self.browser)?.needsNoCheck == true)
    }

    @Test(arguments: [
        "scroll down to the pricing section", "scroll down and click save", "open the next tab's settings",
        "close the next tab", "what does scroll down do", "next", "down", "don't scroll down", "",
    ])
    func everythingElseGoesToTheModel(text: String) {
        #expect(Instant.match(text, front: Self.browser) == nil)
    }
}
