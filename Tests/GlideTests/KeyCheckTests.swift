import Foundation
import Testing
@testable import Glide

struct KeyCheckTests {
    @Test func aWebPageIsNotAnAnswerFromAServer() {
        let page = (200, "\n<!DOCTYPE html><html></html>")
        let target = KeyCheck.Target.server(address: "https://example.com", key: "k", model: "m")
        #expect(KeyCheck.run(target, fetch: Server(["/v1/models": page, "/v1/messages": page]).fetch) == .badAddress)
        #expect(KeyCheck.run(target, fetch: Server(["/v1/models": page, "/v1/messages": (200, "{}")]).fetch).works)
    }

    /// Answers by path and keeps what was asked.
    private final class Server {
        var asked: [URLRequest] = []
        let replies: [String: (Int, String)]
        init(_ replies: [String: (Int, String)]) { self.replies = replies }
        func fetch(_ request: URLRequest, _ seconds: TimeInterval) -> KeyCheck.Reply {
            asked.append(request)
            let reply = replies[request.url?.path ?? ""] ?? (404, "")
            return .http(reply.0, Data(reply.1.utf8))
        }
    }

    private func check(_ target: KeyCheck.Target, _ reply: KeyCheck.Reply) -> KeyCheck.Outcome { KeyCheck.run(target) { _, _ in reply } }

    private func http(_ status: Int, _ body: String = "") -> KeyCheck.Reply { .http(status, Data(body.utf8)) }

    @Test func anAnthropicKeyIsProvedByTheModelList() {
        let key = KeyCheck.Target.anthropic(key: "sk-ant-1")
        #expect(check(key, http(200, #"{"data":[{"id":"claude-x","display_name":"Claude X"}]}"#)) == .works([.init(id: "claude-x", name: "Claude X")]))
        #expect(check(key, http(401)) == .rejected)
        #expect(check(key, http(429)) == .limited)
        #expect(check(key, http(400, #"{"error":{"message":"set the anthropic-workspace-id header"}}"#)) == .needsWorkspaceKey)
        #expect(check(key, .failed(.notConnectedToInternet)) == .offline)
        #expect(check(key, .failed(.timedOut)) == .unreachable("api.anthropic.com"))
        #expect(check(key, http(302)) == .refused("api.anthropic.com", "error 302"), "a redirect is not followed and proves nothing")
    }

    @Test func aKeyThatCannotBeSentNeverReachesTheNetwork() {
        for (key, outcome) in [("", KeyCheck.Outcome.missingKey), ("sk\nx: y", .rejected), ("sk-“1”", .rejected)] {
            let server = Server([:])
            #expect(KeyCheck.run(.anthropic(key: key), fetch: server.fetch) == outcome)
            #expect(server.asked.isEmpty)
        }
    }

    @Test func openRoutersPublicModelListDoesNotProveAKey() {
        let models = (200, #"{"data":[{"id":"anthropic/claude-x","name":"Claude X"}]}"#)
        let target = KeyCheck.Target.server(address: "https://openrouter.ai/api/v1", key: "bad", model: "anthropic/claude-x")
        #expect(KeyCheck.run(target, fetch: Server(["/api/v1/key": (401, ""), "/api/v1/models": models]).fetch) == .rejected)
        #expect(KeyCheck.run(target, fetch: Server(["/api/v1/key": (200, "{}"), "/api/v1/models": models]).fetch).works)
    }

    @Test func aModelThatCannotSeeOrUseToolsIsMarked() {
        let list = #"""
            {"data":[{"id":"text","architecture":{"input_modalities":["text"]}},
            {"id":"no-tools","architecture":{"input_modalities":["text","image"]},"supported_parameters":["seed"]},
            {"id":"good","architecture":{"input_modalities":["text","image"]},"supported_parameters":["tools"]},
            {"id":"silent"}]}
            """#
        let found = KeyCheck.run(.server(address: "localhost:11434", key: "", model: ""), fetch: Server(["/v1/models": (200, list)]).fetch)
        guard case .needsModel(let models) = found else { Issue.record("\(found)"); return }
        #expect(models.map(\.suitsGlide) == [false, false, true, nil])
    }

    @Test func aServersModelNameIsLookedUpInItsList() {
        let list = ["/v1/models": (200, #"{"data":[{"id":"qwen3:latest"}]}"#)]
        func run(_ model: String) -> KeyCheck.Outcome {
            KeyCheck.run(.server(address: "localhost:11434", key: "", model: model), fetch: Server(list).fetch)
        }
        #expect(run("qwen3").works)
        #expect(run("llama") == .noModel("llama"))
        #expect(run("") == .needsModel([.init(id: "qwen3:latest", name: "qwen3:latest")]))
    }

    @Test func aServerWithoutAModelListIsAskedForOneWord() {
        let server = Server(["/v1/messages": (200, "{}")])
        #expect(KeyCheck.run(.server(address: "https://example.com", key: "k", model: "m"), fetch: server.fetch).works)
        #expect(server.asked.map { $0.url?.path } == ["/v1/models", "/v1/messages"])
    }

    @Test func aKeyNeverGoesOverPlainHttpToTheInternet() {
        let server = Server([:])
        #expect(KeyCheck.run(.server(address: "http://example.com", key: "k", model: "m"), fetch: server.fetch) == .insecure)
        #expect(server.asked.isEmpty)
        for host in ["localhost", "127.0.0.1", "192.168.1.4", "10.0.0.2", "172.20.0.1", "studio.local", "studio", "app.localhost", "[::1]", "fd12:3456::1", "fe80::1", "169.254.1.2", "100.64.0.1"] { #expect(KeyCheck.isLocal(host)) }
        for host in ["example.com", "172.32.0.1", "10.evil.com", "127.0.0.1.evil.com", "1.2.3.4", "2606:4700::1111", "100.128.0.1", ""] { #expect(!KeyCheck.isLocal(host)) }
    }

    @Test(arguments: [
        ("https://openrouter.ai/api/v1/", "https://openrouter.ai/api"), ("localhost:1234", "http://localhost:1234"),
        ("gateway.example.com", "https://gateway.example.com"), (" http://10.0.0.2:80 ", "http://10.0.0.2:80"),
        ("https://gateway.example.com/v1/messages", "https://gateway.example.com"), ("https://:pw@a.b", nil), ("", nil), ("ftp://a.b", nil), ("https://user:pw@a.b", nil), ("not an address", nil),
    ] as [(String, String?)])
    func anAddressIsTidied(typed: String, expected: String?) {
        #expect(KeyCheck.address(typed) == expected)
    }

    @Test func aBedrockKeyIsSentOnlyToARealRegion() {
        for region in ["evil.com/", "us-east-1.evil.com", "", "us_east_1"] {
            let server = Server([:])
            #expect(KeyCheck.run(.bedrock(key: "k", region: region, model: ""), fetch: server.fetch) == .badRegion)
            #expect(server.asked.isEmpty)
        }
        #expect(KeyCheck.isRegion("us-gov-west-1"))
    }

    @Test func bedrocksAnswersAreToldApart() {
        let target = KeyCheck.Target.bedrock(key: "k", region: "us-east-1", model: "us.anthropic.claude-x")
        let list = #"{"inferenceProfileSummaries":[{"inferenceProfileId":"us.anthropic.claude-x","inferenceProfileName":"X"},{"inferenceProfileId":"us.meta.y"}]}"#
        #expect(check(target, http(200, list)) == .works([.init(id: "us.anthropic.claude-x", name: "X")]))
        #expect(check(.bedrock(key: "k", region: "us-east-1", model: "eu.anthropic.claude-x"), http(200, list)) == .noModel("eu.anthropic.claude-x"))
        let fast = KeyCheck.Target.bedrock(key: "k", region: "us-east-1", model: "us.anthropic.claude-x", fastModel: "us.anthropic.haiku-typo")
        #expect(check(fast, http(200, list)) == .noModel("us.anthropic.haiku-typo"))
        #expect(check(.bedrock(key: "k", region: "us-est-1", model: ""), .failed(.cannotFindHost)) == .unreachableRegion("us-est-1"))
        #expect(check(target, http(403, #"{"Message":"Invalid API Key format"}"#)) == .rejected)
        #expect(check(target, http(403, #"{"Message":"User is not authorized to perform: bedrock:ListInferenceProfiles"}"#)).works)
    }

    @Test(arguments: [
        ("API Error: Could not load AWS credentials", KeyCheck.Outcome.awsSignedOut),
        ("API Error: 403 The security token included in the request is expired", .awsSignedOut),
        ("API Error: 400 Invocation of model ID x with on-demand throughput isn't supported", .noModel("m")),
        ("API Error: 403 User is not authorized to perform bedrock:InvokeModel", .notAllowed),
    ])
    func aProfileTestSaysWhatToFix(said: String, expected: KeyCheck.Outcome) throws {
        let output = try JSONSerialization.data(withJSONObject: ["is_error": true, "result": said])
        #expect(KeyCheck.bedrockTurn(output, model: "m") == expected)
        #expect(KeyCheck.bedrockTurn(Data(#"{"is_error":false,"result":"OK"}"#.utf8), model: "m").works)
        #expect(!KeyCheck.bedrockTurn(nil, model: "m").works)
    }
}
