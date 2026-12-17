import Foundation
import Testing
@testable import Glide

@MainActor
struct ChatLogTests {
    @Test func aTurnSurvivesBeingSavedAndLoaded() throws {
        let log = ChatLog()
        log.asked("(spoken) open the calendar")
        log.step("Opening Calendar")
        log.step("Done for today.", said: true)
        log.ended(.failed("No luck"))
        let data = try JSONEncoder().encode(log.turns)
        let back = try JSONDecoder().decode([ChatLog.Turn].self, from: data)
        #expect(back.count == 1)
        #expect(back[0].request == log.turns[0].request)
        #expect(back[0].spoken)
        #expect(back[0].steps == log.turns[0].steps)
        #expect(back[0].outcome == .failed("No luck"))
    }
}
