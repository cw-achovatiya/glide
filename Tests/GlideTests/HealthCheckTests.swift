import Foundation
import Testing
@testable import Glide

struct HealthCheckTests {
    let items = [
        HealthItem(id: "a", title: "Speaker", .ok, "Built-in speakers."),
        HealthItem(id: "b", title: "Microphone", .warn, "Almost no sound.", fix: "Raise the input volume."),
        HealthItem(id: "c", title: "Screen Recording", .fail, "Not allowed.", fix: "Turn on Glide."),
        HealthItem(id: "d", title: "Accessibility", .fail, "Blocked.", fix: "Add Glide again."),
        HealthItem(id: "e", title: "Claude Code", .skipped, "Uses Antigravity."),
    ]

    @Test func problemsComeFirstAndKeepTheirOrder() {
        #expect(HealthCheck.ordered(items).map(\.id) == ["c", "d", "b", "a", "e"])
    }

    @Test func reportCountsProblemsAndGivesEveryOneItsFix() {
        let report = HealthCheck.render(items)
        #expect(report.contains("3 things need attention"))
        #expect(report.contains("[BROKEN] Screen Recording: Not allowed.\n    Fix: Turn on Glide."))
        #expect(report.contains("[CHECK] Microphone: Almost no sound.\n    Fix: Raise the input volume."))
        #expect(report.components(separatedBy: "Fix:").count - 1 == 3)
    }

    @Test func allGoodSaysSo() {
        #expect(HealthCheck.summary([items[0]]) == "Everything works")
        #expect(HealthCheck.summary([items[0], items[1]]) == "1 thing needs attention")
    }

    @Test func comparesClaudeVersions() {
        #expect(HealthCheck.versionAtLeast("2.1.3 (Claude Code)", "2.0.0") == true)
        #expect(HealthCheck.versionAtLeast("1.0.128 (Claude Code)", "2.0.0") == false)
        #expect(HealthCheck.versionAtLeast("2.0", "2.0.0") == true)
        #expect(HealthCheck.versionAtLeast("not found", "2.0.0") == nil)
    }
}
