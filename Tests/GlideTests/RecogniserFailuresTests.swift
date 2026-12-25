import Testing
@testable import Glide

struct RecogniserFailuresTests {
    @Test func onlyQuickFailuresInARowCountAsBroken() {
        var f = RecogniserFailures()
        let durations: [Double] = [0.1, 0.1, 0.1, 0.1, 30, 0.1, 0.1, 0.1, 0.1, 0.1]
        let broken = durations.map { f.isBroken(after: $0) }
        #expect(broken == Array(repeating: false, count: 9) + [true])
    }

    @Test func aStretchOfSilenceIsNotAQuickFailure() {
        #expect(RecogniserFailures.isQuick(0.1))
        #expect(!RecogniserFailures.isQuick(8))
    }
}
