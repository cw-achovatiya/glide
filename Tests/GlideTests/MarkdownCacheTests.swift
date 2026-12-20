import Foundation
import Testing
@testable import Glide

struct MarkdownCacheTests {
    @Test func sameTextIsParsedOnceAndTheCacheStaysBounded() {
        let cache = MarkdownCache(limit: 3)
        #expect(cache.text("**a**") == markdown("**a**"))
        _ = cache.text("**a**")
        #expect(cache.count == 1)
        for i in 0..<10 { _ = cache.text("t\(i)") }
        #expect(cache.count == 3)
    }
}
