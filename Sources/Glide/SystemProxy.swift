import CFNetwork
import Foundation

/// The proxy set in System Settings, for the command line AIs, which only look at environment variables.
enum SystemProxy {
    static var settings: [String: Any] { CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:] }

    /// What to add to a child's environment. A proxy the user exported wins. With either one, this Mac's own addresses
    /// are left out: Glide's server and a local model must not be asked for through a proxy.
    /// shortcut: automatic proxy files (PAC) and SOCKS are not read, add them when someone's network needs it.
    static func variables(for env: [String: String], system: [String: Any] = settings) -> [String: String] {
        let exported = env.contains { ["https_proxy", "http_proxy", "all_proxy"].contains($0.key.lowercased()) && !$0.value.isEmpty }
        var added: [String: String] = [:]
        var exceptions: [String] = []
        if !exported {
            guard (system[kCFNetworkProxiesHTTPSEnable as String] as? NSNumber)?.boolValue == true,
                  let host = system[kCFNetworkProxiesHTTPSProxy as String] as? String, !host.isEmpty,
                  let port = (system[kCFNetworkProxiesHTTPSPort as String] as? NSNumber)?.intValue, (1...65_535).contains(port) else { return [:] }
            let address = "http://\(host.contains(":") ? "[\(host)]" : host):\(port)"
            added = ["HTTPS_PROXY": address, "HTTP_PROXY": address]
            // macOS writes "*.local" where these variables take ".local".
            exceptions = (system[kCFNetworkProxiesExceptionsList as String] as? [String] ?? []).map { $0.hasPrefix("*.") ? String($0.dropFirst()) : $0 }
        }
        let own = [env["NO_PROXY"], env["no_proxy"]].compactMap { $0 }.flatMap { $0.split(separator: ",") }.map { $0.trimmingCharacters(in: .whitespaces) }
        var direct: [String] = []
        for host in own + exceptions + ["localhost", "127.0.0.1", "::1"] where !host.isEmpty && !direct.contains(host) { direct.append(host) }
        added["NO_PROXY"] = direct.joined(separator: ",")
        added["no_proxy"] = added["NO_PROXY"]
        return added
    }
}
