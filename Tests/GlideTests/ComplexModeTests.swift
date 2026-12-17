import Testing
@testable import Glide

struct ComplexModeTests {
    @Test(arguments: [
        "find flats for rent near the office by scrolling through the site and ignore the ones already listed in the document in my Downloads",
        "(spoken) research the top ten competitors and collect their pricing in a spreadsheet, and make sure you skip the Indian ones",
    ])
    func severalInstructionsInOneGoLookComplex(_ text: String) {
        #expect(ComplexMode.looksComplex(text))
    }

    @Test(arguments: ["open Chrome", "hello, how are you", "find my invoice","reply to the last email saying I'll join at four and keep it short please"])
    func everydayRequestsDoNot(_ text: String) {
        #expect(!ComplexMode.looksComplex(text))
    }

    @Test func fileToolsAreAddedOnce() {
        #expect(ComplexMode.tools(adding: "Read,WebSearch") == "Read,WebSearch,Write,Edit,Glob,Grep")
    }
}
