import Foundation
import Testing
@testable import Glide

@MainActor
struct HandoverTests {
    @Test func aStepThatNeverFinishesDoesNotHoldUpTheNextUtterance() async throws {
        let handover = Handover()
        var heard: [String] = []
        var passedBy = false
        // Like Apple's recogniser never answering on a saved file.
        handover.add(within: 0.2) { _ in try? await Task.sleep(nanoseconds: 60_000_000_000) }
        handover.add(within: 5) { late in
            passedBy = late
            heard.append("open my mail")
        }
        for _ in 0..<50 where heard.isEmpty { try await Task.sleep(nanoseconds: 100_000_000) }
        #expect(heard == ["open my mail"])
        #expect(passedBy)
    }

    @Test func aStepPassedByStillGetsItsFullTimeBeforeTheNextOne() async throws {
        let handover = Handover()
        var heard: [(String, Date)] = []
        handover.add(within: 1) { _ in try? await Task.sleep(nanoseconds: 60_000_000_000) }
        handover.add(within: 2) { _ in
            heard.append(("second", Date()))
            try? await Task.sleep(nanoseconds: 60_000_000_000)
        }
        handover.add(within: 5) { _ in heard.append(("third", Date())) }
        for _ in 0..<100 where heard.count < 2 { try await Task.sleep(nanoseconds: 100_000_000) }
        #expect(heard.map(\.0) == ["second", "third"])
        // Queued at the same moment as the second, the third still waits out the second's own 2 s.
        if heard.count == 2 { #expect(heard[1].1.timeIntervalSince(heard[0].1) > 1.8) }
    }

    @Test func stepsStillRunInOrder() async {
        let handover = Handover()
        var heard: [String] = []
        handover.add(within: 5) { _ in
            try? await Task.sleep(nanoseconds: 200_000_000)
            heard.append("first")
        }
        handover.add(within: 5) { late in heard.append(late ? "late" : "second") }
        await handover.idle()
        #expect(heard == ["first", "second"])
    }
}

struct SavedSpeechTests {
    @Test(.timeLimit(.minutes(1))) func aRecogniserThatNeverAnswersTimesOutAndIsCancelled() async {
        let cancelled = Flag()
        let began = Date()
        let text: String? = await SavedSpeech.firstAnswer(within: 0.3) { _ in { cancelled.set() } }
        #expect(text == nil)
        #expect(cancelled.isSet)
        #expect(Date().timeIntervalSince(began) < 5)
    }

    @Test func onlyTheFirstAnswerCounts() async {
        let text: String? = await SavedSpeech.firstAnswer(within: 5) { finish in
            finish("hello")
            finish("")
            return {}
        }
        #expect(text == "hello")
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }
}

struct WaitingRestTests {
    @Test func stillTalkingWaitsAgainInsteadOfDroppingTheText() {
        #expect(WaitingRest.next(talking: true, usual: true) == .waitAgain)
        #expect(WaitingRest.next(talking: false, usual: true) == .act)
        #expect(WaitingRest.next(talking: true, usual: false) == .giveUp)
    }
}
