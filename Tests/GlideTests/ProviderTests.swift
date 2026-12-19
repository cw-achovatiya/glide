import Foundation
import Testing
@testable import Glide

struct ACPPermissionTests {
    private func request(name: String, server: String?) -> [String: Any] {
        var raw: [String: Any] = ["Arguments": [String: Any]()]
        if let server { raw["ServerName"] = server }
        return ["jsonrpc": "2.0", "id": "7", "method": "session/request_permission", "params": [
            "toolCall": ["name": name, "rawInput": raw],
            "options": [["optionId": "allow", "kind": "allow_once"], ["optionId": "deny", "kind": "reject_once"]],
        ] as [String: Any]]
    }

    private func picked(_ reply: [String: Any]) -> String? {
        ((reply["result"] as? [String: Any])?["outcome"] as? [String: Any])?["optionId"] as? String
    }

    @Test func onlyGlidesOwnToolsAreAllowed() {
        #expect(picked(ACP.permissionReply(request(name: "call_mcp_tool", server: "glide"))) == "allow")
        #expect(ACP.permissionReply(request(name: "call_mcp_tool", server: "glide"))["id"] as? String == "7")
        #expect(picked(ACP.permissionReply(request(name: "call_mcp_tool", server: "other"))) == "deny")
        #expect(picked(ACP.permissionReply(request(name: "run_command", server: nil))) == "deny")
        // A shell call whose input happens to name the glide server is still a shell call.
        #expect(picked(ACP.permissionReply(request(name: "run_command", server: "glide"))) == "deny")
        #expect(picked(ACP.permissionReply(request(name: "read_file", server: nil))) == "deny")
    }
}

struct ACPTranslationTests {
    @Test func glideToolCallsBecomeClaudeToolUses() {
        let event = ACP.event(["sessionUpdate": "tool_call", "toolCallId": "c1", "title": "MCP Tool act",
                               "rawInput": ["ServerName": "glide", "ToolName": "act", "Arguments": ["say": "Opening mail"]]])
        let block = ((event?["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first
        #expect(event?["type"] as? String == "assistant")
        #expect(block?["name"] as? String == "mcp__glide__act")
        #expect(block?["id"] as? String == "c1")
        #expect(Agent.describe(block?["name"] as? String ?? "", block?["input"] as? [String: Any] ?? [:]) == "Opening mail")
    }

    @Test func failedToolCallsBecomeErrors() {
        let event = ACP.event(["sessionUpdate": "tool_call_update", "toolCallId": "c1", "status": "failed",
                               "content": [["type": "content", "content": ["type": "text", "text": "Nothing was typed"]]]])
        let block = ((event?["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first
        #expect(block?["is_error"] as? Bool == true)
        #expect(block?["content"] as? String == "Nothing was typed")
        let done = ACP.event(["sessionUpdate": "tool_call_update", "toolCallId": "c1", "status": "completed"])
        let doneBlock = ((done?["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first
        #expect(doneBlock?["is_error"] as? Bool == false)
        #expect(doneBlock?["tool_use_id"] as? String == "c1")
        #expect(ACP.event(["sessionUpdate": "tool_call_update", "toolCallId": "c1", "status": "in_progress"]) == nil)
    }

    @Test func thoughtsAndPlansBecomeLiveActivity() throws {
        let thought = try #require(ACP.event(["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "Mail is open"]]))
        #expect(Activity.delta(thought) == .thinking("Mail is open"))
        #expect(ACP.event(["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": ""]]) == nil)
        let plan = ACP.event(["sessionUpdate": "plan", "entries": [["content": "Open Mail", "status": "completed"],
                                                                     ["content": "Reply to Sam", "status": "pending"], ["content": ""]]])
        #expect(plan?["subtype"] as? String == "plan")
        #expect(plan?["entries"] as? [String] == ["✓ Open Mail", "Reply to Sam"])
    }

    @Test func promptResultsCarryTextUsageAndFailures() {
        let done = ACP.result(["id": 4, "result": ["stopReason": "end_turn", "usage": [
            "inputTokens": 10, "outputTokens": 2, "cachedReadTokens": 30, "cachedWriteTokens": 1, "thoughtTokens": 1,
        ]]], text: "Done.")
        #expect(done["result"] as? String == "Done.")
        #expect(done["is_error"] as? Bool == false)
        #expect(Tokens(event: done) == Tokens(input: 10, output: 2, cacheWrite: 1, cacheRead: 30))
        #expect(ACP.result(["id": 4, "result": ["stopReason": "cancelled"]], text: "")["is_error"] as? Bool == false)
        #expect(ACP.result(["id": 4, "result": ["stopReason": "refusal"]], text: "")["is_error"] as? Bool == true)
        let failed = ACP.result(["id": 4, "error": ["code": 429, "message": "quota exhausted"]], text: "")
        #expect(failed["is_error"] as? Bool == true)
        #expect((failed["result"] as? String)?.contains("quota exhausted") == true)
    }

    @Test func imagesAreConvertedForThePrompt() {
        let blocks = ACP.prompt([
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": "abc"]],
            ["type": "text", "text": "hi"],
        ])
        #expect(blocks.count == 2)
        #expect(blocks[0]["mimeType"] as? String == "image/jpeg")
        #expect(blocks[0]["data"] as? String == "abc")
        #expect(blocks[1]["text"] as? String == "hi")
    }
}

struct NormalizedCoordinateTests {
    @Test func geminiPositionsBecomeFramePixels() {
        let size = CGSize(width: 1280, height: 800)
        let act = Tools.scaled(["say": "Closing", "actions": [["do": "drag", "x": 500, "y": 250, "to_x": 1000, "to_y": 0], ["do": "type", "text": "hi"]]], to: size)
        let actions = act["actions"] as? [[String: Any]] ?? []
        #expect(actions[0]["x"] as? Double == 640 && actions[0]["y"] as? Double == 200)
        #expect(actions[0]["to_x"] as? Double == 1280 && actions[0]["to_y"] as? Double == 0)
        #expect(actions[1]["text"] as? String == "hi")
        #expect(act["say"] as? String == "Closing")
        let zoom = Tools.scaled(["x": 100, "y": 100, "width": 250, "height": 500], to: size)
        #expect(zoom["width"] as? Double == 320 && zoom["height"] as? Double == 400)
    }
}

struct ProviderCheckTests {
    private func usage(_ fractions: [Double]) -> [String: Any] {
        ["command": ["data": ["groups": [["buckets": fractions.map { ["remaining_fraction": $0] }]]]]]
    }

    @Test func antigravityNeedsQuotaInEveryBucket() {
        #expect(Providers.hasQuota(usage([0.92, 0.95])))
        #expect(!Providers.hasQuota(usage([0.92, 0])))
        #expect(!Providers.hasQuota(usage([])))
        #expect(!Providers.hasQuota([:]))
    }

    @Test func customEndpointNeverFallsBackToTheClaudeSignIn() {
        let env = Providers.customEnvironment(url: "http://localhost:11434", model: "qwen3", token: "")
        #expect(env["ANTHROPIC_BASE_URL"] == "http://localhost:11434")
        #expect(env["ANTHROPIC_AUTH_TOKEN"] == "none")
        #expect(Providers.customEnvironment(url: "u", model: "m", token: "sk-1")["ANTHROPIC_AUTH_TOKEN"] == "sk-1")
    }
}
