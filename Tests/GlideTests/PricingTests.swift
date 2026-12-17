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
        let now = Date()
        Usage.record("task", Tokens(input: 1_000_000), model: "opus", to: url, at: now)
        Usage.record("task", Tokens(input: 1_000_000), to: url, at: now - 3 * 86400)
        let spent = Usage.summaries(sinceToday: now - 3600, in: url)
        let total = try #require(spent.all["task"])
        #expect(total.tokens.input == 2_000_000)
        #expect(abs((total.dollars ?? 0) - 6) < 1e-9)
        #expect(abs((spent.today["task"]?.dollars ?? 0) - 4) < 1e-9)
    }

    @Test func reportedCostWinsAndUnpricedLinesHaveNoDollars() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        Usage.record("task", Tokens(input: 1_000_000), model: "opus", cost: 0.5, to: url)
        Usage.record("hands-free", Tokens(input: 1_000_000), model: "gemini", cost: 9, unpriced: true, to: url)
        let all = Usage.summaries(sinceToday: .distantPast, in: url).all
        #expect(all["task"]?.dollars == 0.5)
        #expect(all["hands-free"]?.tokens.input == 1_000_000)
        #expect(all["hands-free"]?.dollars == nil)
    }

    @Test func costIsTheTurnsShareOfTheSessionAndSumsEveryModel() {
        var meter = CostMeter()
        #expect(meter.turn(["total_cost_usd": 0.25]) == 0.25)
        #expect(meter.turn(["total_cost_usd": 0.75]) == 0.5)
        let models: [String: Any] = ["modelUsage": ["claude-haiku-4-5": ["costUSD": 0.25], "claude-opus-4-5": ["costUSD": 1.0]]]
        #expect(Usage.cost(of: models) == 1.25)
        #expect(meter.turn([:]) == nil)
    }

    @Test func trimDropsOnlyOldLines() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date()
        Usage.record("task", Tokens(input: 1), to: url, at: now - 100 * 86400)
        Usage.record("task", Tokens(input: 2), to: url, at: now)
        Usage.trim(url, before: now - Usage.keepDays * 86400)
        #expect(Usage.totals(in: url)["task"] == Tokens(input: 2))
    }
}
