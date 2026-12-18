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
        #expect(Instant.match(text) == command)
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
        #expect(Instant.match(text) == command)
    }

    @Test(arguments: [
        ("minimise this", InstantCommand.window(.minimized)), ("Minimize this window.", .window(.minimized)),
        ("search YouTube for lo-fi beats", .web("https://www.youtube.com/results?search_query=lo%20fi%20beats")),
        ("Search Google for swift testing", .web("https://www.google.com/search?q=swift%20testing")),
        ("google weather in pune", .web("https://www.google.com/search?q=weather%20in%20pune")),
    ])
    func windowsAndSearches(text: String, command: InstantCommand) {
        #expect(Instant.match(text) == command)
    }

    @Test(arguments: [
        "minimise this tab", "minimise", "search youtube for lo-fi and play the first one", "search youtube", "google",
        "search bing for lo-fi",
    ])
    func unclearWindowAndSearchRequestsGoToTheModel(text: String) {
        #expect(Instant.match(text) == nil)
    }

    @Test func anAppNamedGoogleSomethingIsNotASearch() {
        #expect(Instant.match("(spoken) Google Chrome", apps: ["Google Chrome"]) == nil)
        #expect(Instant.match("google chrome tips", apps: ["Google Chrome"]) == .web("https://www.google.com/search?q=chrome%20tips"))
    }

    @Test(arguments: ["open orbit", "go back", "go forward", "zoom in", "minimise this", "google lo-fi"])
    func overheardWordsAreCheckedFirstForTheseCommands(text: String) {
        #expect(Instant.match(text, apps: Self.apps)?.needsNoCheck == false)
    }

    @Test(arguments: ["scroll down", "scroll a little", "page down", "next tab"])
    func theseRunAtOnce(text: String) {
        #expect(Instant.match(text, apps: Self.apps)?.needsNoCheck == true)
    }

    @Test(arguments: [
        "scroll down to the pricing section", "scroll down and click save", "open the next tab's settings",
        "close the next tab", "what does scroll down do", "next", "down", "don't scroll down", "",
    ])
    func everythingElseGoesToTheModel(text: String) {
        #expect(Instant.match(text) == nil)
    }
}
