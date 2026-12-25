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

    @Test func technicalTextIsOnlyInTheReport() {
        let item = HealthItem(id: "f", title: "Microphone", .fail, "The microphone could not start.", fix: "Pick another.", technical: "error -10868")
        #expect(!item.detail.contains("10868"))
        #expect(HealthCheck.render([item]).contains("    Details: error -10868"))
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

    @Test func aClaudeWithoutTheFlagsGlidePassesIsTooOld() {
        #expect(HealthCheck.versionAtLeast("2.1.258 (Claude Code)", HealthCheck.minimumClaude) == false)
        #expect(HealthCheck.versionAtLeast("2.1.259 (Claude Code)", HealthCheck.minimumClaude) == true)
    }

    @Test(arguments: [
        (Detection(provider: .custom, path: "/bin/claude", version: "2.1.300"), HealthStatus.ok, false),
        (Detection(provider: .custom, path: "/bin/claude", problem: .notSetUp), .fail, false),
        (Detection(provider: .antigravity, problem: .missing), .fail, true),
        (Detection(provider: .antigravity, path: "/bin/agy", problem: .signedOut), .fail, true),
        (Detection(provider: .claude, path: "/bin/claude", problem: .signedOut), .fail, true),
        (Detection(provider: .codex, path: "/bin/codex", problem: .paidKey), .fail, true),
        (Detection(provider: .claude, path: "/bin/claude", problem: .noAnswer), .warn, false),
    ])
    func theAIRowReportsTheProviderInUse(found: Detection, status: HealthStatus, hasButton: Bool) {
        let item = HealthCheck.item(found, on: ConnectionMemory(TestSetup.defaults()).connection(found.provider))
        #expect(item.status == status)
        #expect((item.action != nil) == hasButton)
        #expect(status == .ok || item.fix != nil)
    }

    @Test func aRejectedKeyIsNamedAndPutRightInSettings() {
        var found = Detection(provider: .claude, path: "/bin/claude", problem: .notSetUp)
        found.trouble = .keyRejected
        found.reason = KeyCheck.Outcome.rejected.message
        let item = HealthCheck.item(found, on: .apiKey)
        #expect(item.detail.hasPrefix("Anthropic API key: "))
        #expect(item.fix?.contains("Settings > AI") == true)
        found.trouble = .awsSignedOut
        #expect(HealthCheck.item(found, on: .bedrock).actionTitle == "Sign in")
    }

    @Test func beingOfflineIsNotBlamedOnAServerTheUserDoesNotHave() {
        let found = Detection(provider: .claude, path: "/bin/claude", problem: .noServer)
        #expect(HealthCheck.item(found, on: .apiKey).fix?.contains("internet") == true)
        #expect(HealthCheck.item(Detection(provider: .custom, problem: .noServer), on: .custom).fix?.contains("server is running") == true)
    }
}
