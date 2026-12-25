import Foundation
import Testing
@testable import Glide

struct ProviderEnvironmentTests {
    @Test(arguments: [["HTTP_PROXY": "http://proxy.example.com:8080"],
                      ["HTTP_PROXY": "http://proxy.example.com:8080", "NO_PROXY": "corp.example"]])
    func aProxyInClaudesSettingsIsNotUsedForThisMac(settings: [String: String]) {
        let env = Providers.environment(for: "/bin/claude", as: .claudeCode, settings: settings)
        #expect(env["HTTP_PROXY"] == settings["HTTP_PROXY"])
        let direct = (env["NO_PROXY"] ?? "").components(separatedBy: ",")
        #expect(direct.contains("127.0.0.1"))
        if let own = settings["NO_PROXY"] { #expect(direct.contains(own)) }
    }

    @Test func loginShellOutputIsReadBetweenTheMarkers() {
        let env = Providers.parseEnvironment("Welcome!\n<<glide>>PATH=/a:/b\nANTHROPIC_API_KEY=sk=1\n=junk\n<<glide>>")
        #expect(env == ["PATH": "/a:/b", "ANTHROPIC_API_KEY": "sk=1"])
        #expect(Providers.parseEnvironment("no markers").isEmpty)
    }

    @Test func accountSettingsNeverGoToTheCustomServer() {
        for key in ["ANTHROPIC_API_KEY", "CLAUDE_CODE_USE_BEDROCK", "AWS_PROFILE", "GOOGLE_CLOUD_PROJECT",
                    "CLOUD_ML_REGION", "VERTEX_REGION_CLAUDE_4_0_OPUS", "AZURE_CLIENT_ID"] {
            #expect(Providers.passesThrough(key, provider: .claude))
            #expect(!Providers.passesThrough(key, provider: .custom))
        }
        for key in ["https_proxy", "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE"] { #expect(Providers.passesThrough(key, provider: .custom)) }
        #expect(!Providers.passesThrough("SECRET_TOKEN", provider: .claude))
    }

    @Test func antigravityGetsOnlyGooglesSettings() {
        for key in ["ANTHROPIC_API_KEY", "CLAUDE_CODE_USE_BEDROCK", "AWS_SECRET_ACCESS_KEY", "AZURE_CLIENT_SECRET"] {
            #expect(!Providers.passesThrough(key, provider: .antigravity))
        }
        #expect(Providers.passesThrough("GOOGLE_CLOUD_PROJECT", provider: .antigravity))
        #expect(Providers.passesThrough("HTTPS_PROXY", provider: .antigravity))
    }

    @Test func companyCertificatesReachGlidesOwnAccounts() {
        for connection in [Connection.apiKey, .bedrock] {
            #expect(Providers.passesThrough("CLAUDE_CODE_CERT_STORE", provider: .claude, as: connection))
            #expect(!Providers.passesThrough("CLAUDE_CODE_OAUTH_TOKEN", provider: .claude, as: connection))
        }
        let codex = Codex.environment(path: "/bin/codex", token: "", parent: ["CODEX_CA_CERTIFICATE": "/ca.pem"], loginPath: "")
        #expect(codex["CODEX_CA_CERTIFICATE"] == "/ca.pem")
    }

    @Test func theSystemProxyIsPassedOnButNotForAServerOnTheLocalNetwork() {
        let system: [String: Any] = ["HTTPSEnable": 1, "HTTPSProxy": "proxy.example.com", "HTTPSPort": 8080]
        func direct(_ server: String?, _ env: [String: String] = [:]) -> [String] {
            (Providers.withProxy(env, server: server, system: system)["NO_PROXY"] ?? "").components(separatedBy: ",")
        }
        #expect(Providers.withProxy(["A": "b"], system: system)["HTTPS_PROXY"] == "http://proxy.example.com:8080")
        #expect(Providers.withProxy(["A": "b"], system: system)["A"] == "b")
        #expect(direct(nil).contains("127.0.0.1"))
        #expect(direct("http://192.168.1.20:11434").contains("192.168.1.20"))
        #expect(!direct("https://openrouter.ai/api").contains("openrouter.ai"), "only the proxy reaches it")
        #expect(!direct("http://192.168.1.20:1", ["HTTP_PROXY": "http://mine:1"]).contains("192.168.1.20"), "the user's own proxy stays as it was")
        #expect(Providers.withProxy(["A": "b"], system: [:]) == ["A": "b"])
    }

    @Test func toolsGetUTF8OnlyWhenNothingElseIsSet() {
        #expect(Providers.textEncoding(for: ["LANG": ""]) == ["LC_CTYPE": "UTF-8"])
        #expect(Providers.textEncoding(for: ["LANG": "de_DE.UTF-8"]).isEmpty)
        #expect(Providers.textEncoding(for: ["LC_ALL": "C"]).isEmpty)
    }
}

@Test func signInIsReadFromClaudeSettingsAndNothingElse() {
    let settings = #"{"apiKeyHelper":"get-key","hooks":{},"permissions":{},"env":{"ANTHROPIC_API_KEY":"k","EDITOR":"vim"}}"#
    let signIn = Providers.signIn(fromSettings: Data(settings.utf8))
    #expect(signIn.env == ["ANTHROPIC_API_KEY": "k"])
    #expect(signIn.arguments == ["--settings", #"{"apiKeyHelper":"get-key"}"#])
    #expect(Providers.signIn(fromSettings: Data("{}".utf8)).arguments.isEmpty)
}

@Test func aNumberOrBooleanInClaudeSettingsDoesNotCostTheKeyBesideIt() {
    let settings = #"{"env":{"ANTHROPIC_API_KEY":"k","CLAUDE_CODE_MAX_OUTPUT_TOKENS":600000,"CLAUDE_CODE_USE_BEDROCK":true,"API_TIMEOUT_MS":1}}"#
    #expect(Providers.signIn(fromSettings: Data(settings.utf8)).env
        == ["ANTHROPIC_API_KEY": "k", "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "600000", "CLAUDE_CODE_USE_BEDROCK": "true"])
}
