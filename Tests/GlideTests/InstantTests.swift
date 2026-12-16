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

    @Test(arguments: [
        "scroll down to the pricing section", "scroll down and click save", "open the next tab's settings",
        "close the next tab", "what does scroll down do", "next", "down", "don't scroll down", "",
    ])
    func everythingElseGoesToTheModel(text: String) {
        #expect(Instant.match(text) == nil)
    }
}
