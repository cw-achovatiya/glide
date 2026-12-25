import Foundation
import Testing
@testable import Glide

struct SystemProxyTests {
    private let system: [String: Any] = ["HTTPSEnable": 1, "HTTPSProxy": "proxy.example.com", "HTTPSPort": 8080,
                                         "ExceptionsList": ["*.local", "169.254/16"]]

    @Test func theProxyInSystemSettingsIsPassedOnButNeverForThisMac() {
        let added = SystemProxy.variables(for: [:], system: system)
        #expect(added["HTTPS_PROXY"] == "http://proxy.example.com:8080")
        #expect(added["HTTP_PROXY"] == "http://proxy.example.com:8080")
        #expect(added["NO_PROXY"] == ".local,169.254/16,localhost,127.0.0.1,::1")
        #expect(added["no_proxy"] == added["NO_PROXY"])
    }

    @Test func anExportedProxyWinsAndKeepsItsExceptions() {
        let added = SystemProxy.variables(for: ["http_proxy": "http://mine:1", "no_proxy": "corp.example, localhost"], system: system)
        #expect(added == ["NO_PROXY": "corp.example,localhost,127.0.0.1,::1", "no_proxy": "corp.example,localhost,127.0.0.1,::1"])
    }

    @Test func withoutAProxyNothingIsAdded() {
        #expect(SystemProxy.variables(for: [:], system: [:]).isEmpty)
        #expect(SystemProxy.variables(for: ["HTTPS_PROXY": ""], system: system.merging(["HTTPSEnable": 0]) { $1 }).isEmpty)
        #expect(SystemProxy.variables(for: [:], system: ["HTTPSEnable": 1, "HTTPSProxy": "p"]).isEmpty, "no port")
    }
}
