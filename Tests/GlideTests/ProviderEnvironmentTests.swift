import Foundation
import Testing
@testable import Glide

struct ProviderEnvironmentTests {
    @Test func loginShellOutputIsReadBetweenTheMarkers() {
        let env = Providers.parseEnvironment("Welcome!\n<<glide>>PATH=/a:/b\nANTHROPIC_API_KEY=sk=1\n=junk\n<<glide>>")
        #expect(env == ["PATH": "/a:/b", "ANTHROPIC_API_KEY": "sk=1"])
        #expect(Providers.parseEnvironment("no markers").isEmpty)
    }

    @Test func accountSettingsNeverGoToTheCustomServer() {
        for key in ["ANTHROPIC_API_KEY", "CLAUDE_CODE_USE_BEDROCK", "AWS_PROFILE", "GOOGLE_CLOUD_PROJECT"] {
            #expect(Providers.passesThrough(key, custom: false))
            #expect(!Providers.passesThrough(key, custom: true))
        }
        #expect(Providers.passesThrough("https_proxy", custom: true))
        #expect(Providers.passesThrough("NODE_EXTRA_CA_CERTS", custom: true))
        #expect(!Providers.passesThrough("SECRET_TOKEN", custom: false))
    }
}

@Test func signInIsReadFromClaudeSettingsAndNothingElse() {
    let settings = #"{"apiKeyHelper":"get-key","hooks":{},"permissions":{},"env":{"ANTHROPIC_API_KEY":"k","EDITOR":"vim"}}"#
    let signIn = Providers.signIn(fromSettings: Data(settings.utf8))
    #expect(signIn.env == ["ANTHROPIC_API_KEY": "k"])
    #expect(signIn.arguments == ["--settings", #"{"apiKeyHelper":"get-key"}"#])
    #expect(Providers.signIn(fromSettings: Data("{}".utf8)).arguments.isEmpty)
}
