import Foundation
import Testing
@testable import Glide

struct MarkdownCacheTests {
    @Test func sameTextIsParsedOnceAndTheCacheStaysBounded() {
        var parses = 0
        let cache = MarkdownCache(limit: 3) {
            parses += 1
            return markdown($0)
        }
        #expect(cache.text("**a**") == markdown("**a**"))
        #expect(cache.text("**a**") == markdown("**a**"))
        #expect(parses == 1)
        for i in 0..<10 { _ = cache.text("t\(i)") }
        #expect(cache.count == 3)
    }
}
