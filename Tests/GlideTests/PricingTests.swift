import Foundation
import Testing
@testable import Glide

struct PricingTests {
    @Test func sizesAreInMillionsAndThousands() {
        #expect(Usage.short(24_300_000) == "24.3M")
        #expect(Usage.short(340_000) == "340K")
        #expect(Usage.short(1_500) == "1.5K")
        #expect(Usage.short(85) == "85")
        #expect(Usage.short(242_000_000) == "242.0M")
    }

    @Test func dollarsAreShortAndNeverZeroByMistake() {
        #expect(Usage.dollars(0) == "$0.00")
        #expect(Usage.dollars(0.004) == "<$0.01")
        #expect(Usage.dollars(12.345) == "$12.35")
        #expect(Usage.dollars(480) == "$480")
    }

    @Test func costFollowsTheModelsRates() {
        let t = Tokens(input: 1_000_000, output: 1_000_000, cacheWrite: 1_000_000, cacheRead: 1_000_000)
        #expect(Pricing.rates(for: "claude-sonnet-5-5").cost(t) == 2 + 10 + 2.5 + 0.1)
        #expect(Pricing.rates(for: "opus").cost(t) == 4 + 20 + 5 + 0.2)
        #expect(Pricing.rates(for: "claude-sonnet-4-6").cost(t) == 3 + 15 + 3.75 + 0.3)
        #expect(Pricing.rates(for: nil) == Pricing.rates(for: "sonnet"))
    }

    @Test func summaryPricesEachLineByItsOwnModel() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        Usage.record("task", Tokens(input: 1_000_000), model: "opus", to: url)
        Usage.record("task", Tokens(input: 1_000_000), to: url)
        let total = try #require(Usage.summary(in: url)["task"])
        #expect(total.tokens.input == 2_000_000)
        #expect(total.dollars == 4 + 2)
    }
}
