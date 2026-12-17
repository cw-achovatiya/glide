import Foundation
import Testing
@testable import Glide

struct GateSessionTests {
    @Test func antigravitySessionRequestCarriesThePromptAsText() throws {
        let params = Gate.sessionParams(language: "en-IN")
        try #require(JSONSerialization.isValidJSONObject(params))
        let meta = params["_meta"] as? [String: [String: [String: String]]]
        #expect(meta?["antigravity"]?["systemPrompt"]?["append"] == gatePrompt(language: "en-IN"))
    }
}
