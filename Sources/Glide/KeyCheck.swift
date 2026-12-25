import Foundation

/// Proves a key or a server address with one small request before Glide saves it. The model list costs nothing to read.
enum KeyCheck {
    struct Model: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        /// Whether it can read pictures and use tools. Nil when the list does not say.
        var suitsGlide: Bool?
    }

    enum Target: Equatable, Sendable {
        case anthropic(key: String)
        /// A server that speaks Claude's protocol. The key can be empty; without a model the check only lists them.
        case server(address: String, key: String, model: String)
        case bedrock(key: String, region: String, model: String, fastModel: String = "")
    }

    enum Outcome: Equatable, Sendable {
        case works([Model])
        /// The server answers, and a model still has to be picked from the list.
        case needsModel([Model])
        case limited, rejected, missingKey, needsWorkspaceKey, notAllowed
        case noModel(String)
        case badAddress, badRegion, insecure
        case unreachable(String)
        /// No Amazon Bedrock address for the region: it is mistyped, or the network could not look it up.
        case unreachableRegion(String)
        case offline
        /// The AWS profile has no usable sign-in: it ran out, or was never made.
        case awsSignedOut
        /// The host, and what it said.
        case refused(String, String)
        case notSaved, notRemoved
        /// A key is saved, but macOS did not let Glide read it: the user pressed Deny, or the keychain is locked.
        case keychainRefused
        /// An AWS profile can only be tested through Claude Code, and there is none that is new enough.
        case needsClaude
        case stopped

        /// Whether what was tested can be saved.
        var works: Bool {
            switch self {
            case .works, .limited: return true
            default: return false
            }
        }

        /// Whether to offer "Save anyway": it could not be tested, or the server may take a name it does not list.
        var canSaveAnyway: Bool {
            switch self {
            case .offline, .noModel: return true
            default: return false
            }
        }

        var models: [Model] {
            switch self {
            case .works(let models), .needsModel(let models): return models
            default: return []
            }
        }

        var message: String {
            switch self {
            case .works(let models): return models.isEmpty ? "It works." : "It works. \(Self.count(models)) found."
            case .needsModel(let models): return models.isEmpty ? "The server answers. Type a model name." : "\(Self.count(models)) found. Pick one."
            case .limited: return "The key works, but it has reached its limit for now."
            case .rejected: return "That key was rejected. Copy it again from your provider."
            case .missingKey: return "Paste your key first."
            case .needsWorkspaceKey: return "That key is for a whole organization. Use a key made in a workspace."
            case .notAllowed: return "This account isn't allowed to use that model."
            case .noModel(let name): return "There is no model called \"\(name)\" there."
            case .badAddress: return "That address isn't right. It should look like https://openrouter.ai/api"
            case .badRegion: return "That region isn't right. It should look like us-east-1"
            case .insecure: return "Use https. Plain http would send your key unprotected."
            case .unreachable(let host): return "Can't reach \(host). Check the address and your connection."
            case .unreachableRegion(let region): return "Can't reach Amazon Bedrock in \(region). Check the region and your connection."
            case .offline: return "You're offline. Connect to the internet and try again."
            case .awsSignedOut: return "Your AWS sign-in has run out or isn't set up. Sign in to AWS, then test again."
            case .refused(let host, let why): return "\(host) said: \(why)"
            case .notSaved: return "Couldn't save the key in your Mac's Keychain. Try again, and allow it if macOS asks."
            case .notRemoved: return "Couldn't remove the key from your Mac's Keychain. Try again, and allow it if macOS asks."
            case .keychainRefused: return "macOS didn't let Glide read your saved key. Try again and choose Always Allow, or paste the key again."
            case .needsClaude: return "Install or update Claude Code first, then test again."
            case .stopped: return "Stopped."
            }
        }

        private static func count(_ models: [Model]) -> String { "\(models.count) model\(models.count == 1 ? "" : "s")" }
    }

    enum Reply: Sendable {
        case http(Int, Data)
        case failed(URLError.Code)
        case stopped
    }

    typealias Fetch = (_ request: URLRequest, _ seconds: TimeInterval) -> Reply

    /// Waits for the network, so never call it on the main thread. Ends within the time limits, or at once when cancelled.
    static func run(_ target: Target, cancel: Codex.Cancel? = nil) -> Outcome {
        run(target) { fetch($0, within: $1, cancel: cancel) }
    }

    static func run(_ target: Target, fetch: Fetch) -> Outcome {
        switch target {
        case .anthropic(let key):
            guard !key.isEmpty else { return .missingKey }
            guard sendable(key), let url = URL(string: "https://api.anthropic.com/v1/models?limit=1000") else { return .rejected }
            var request = URLRequest(url: url)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            return outcome(of: fetch(request, 10), host: "api.anthropic.com")
        case .server(let address, let key, let model): return server(address, key, model, fetch)
        case .bedrock(let key, let region, let model, let fastModel): return bedrock(key, region, [model, fastModel], fetch)
        }
    }

    // MARK: Custom servers

    private static func server(_ typed: String, _ key: String, _ model: String, _ fetch: Fetch) -> Outcome {
        guard let address = address(typed), let base = URL(string: address), let host = base.host else { return .badAddress }
        guard key.isEmpty || sendable(key) else { return .rejected }
        guard key.isEmpty || base.scheme == "https" || isLocal(host) else { return .insecure }
        func request(_ path: String) -> URLRequest {
            var request = URLRequest(url: base.appendingPathComponent(path))
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            return request
        }
        if host == "openrouter.ai" {
            // Its model list is public, so only this request proves the key.
            guard !key.isEmpty else { return .missingKey }
            let account = outcome(of: fetch(request("v1/key"), 10), host: host)
            guard account.works else { return account }
        }
        let reply = fetch(request("v1/models"), 10)
        if case .http(let status, let data) = reply, [404, 405, 501].contains(status) || (200..<300).contains(status) && isPage(data) {
            guard !model.isEmpty else { return .needsModel([]) }
            // No list to read, so one word is asked for. A local server may load the model first, which takes a while.
            var message = request("v1/messages")
            message.httpMethod = "POST"
            message.setValue("application/json", forHTTPHeaderField: "content-type")
            message.httpBody = try? JSONSerialization.data(withJSONObject: [
                "model": model, "max_tokens": 1, "messages": [["role": "user", "content": "Hi"]],
            ] as [String: Any])
            let answer = fetch(message, 60)
            if case .http(200..<300, let data) = answer, isPage(data) { return .badAddress }
            return outcome(of: answer, host: host, model: model)
        }
        let listed = outcome(of: reply, host: host)
        guard case .works(let models) = listed else { return listed }
        guard !model.isEmpty else { return .needsModel(models) }
        return models.isEmpty || isListed(model, in: models) ? listed : .noModel(model)
    }

    /// Some servers answer every path with their web page, which proves nothing.
    private static func isPage(_ data: Data) -> Bool {
        String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<")
    }

    /// Presets and routes of OpenRouter are not in its list, and Ollama lists "qwen3" as "qwen3:latest".
    private static func isListed(_ model: String, in models: [Model]) -> Bool {
        if model.hasPrefix("@") || model.hasPrefix("~") { return true }
        let ids = Set(models.map(\.id))
        if ids.contains(model) || ids.contains("\(model):latest") { return true }
        guard let colon = model.lastIndex(of: ":") else { return false }
        return ids.contains(String(model[..<colon]))
    }

    /// The address as claude needs it: with a scheme, and without the "/v1" that claude adds itself. Nil when it is not one.
    static func address(_ typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") {
            let host = URL(string: "http://\(text)")?.host ?? ""
            text = (isLocal(host) ? "http://" : "https://") + text
        }
        while text.hasSuffix("/") { text.removeLast() }
        for ending in ["/v1/messages", "/v1"] where text.hasSuffix(ending) { text.removeLast(ending.count) }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme ?? ""), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        return text
    }

    /// This Mac or the network it is on, where plain http is normal.
    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") || host.hasSuffix(".localhost") { return true }
        if host.contains(":") { return host.range(of: "^(f[cd][0-9a-f]{2}|fe[89ab][0-9a-f]):", options: .regularExpression) != nil }
        let words = host.split(separator: ".", omittingEmptySubsequences: false)
        let parts = words.compactMap { UInt8($0) }
        guard parts.count == 4, words.count == 4 else { return !host.isEmpty && !host.contains(".") }
        // 100.64 to 100.127 is what Tailscale gives the computers in one network.
        return parts[0] == 127 || parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 172 && (16...31).contains(parts[1]))
            || (parts[0] == 169 && parts[1] == 254) || (parts[0] == 100 && (64...127).contains(parts[1]))
    }

    // MARK: Amazon Bedrock

    private static func bedrock(_ key: String, _ region: String, _ wanted: [String], _ fetch: Fetch) -> Outcome {
        guard !key.isEmpty else { return .missingKey }
        guard sendable(key) else { return .rejected }
        // The region becomes part of the host the key is sent to.
        guard isRegion(region), let url = URL(string: "https://bedrock.\(region).amazonaws.com/inference-profiles?maxResults=1000") else { return .badRegion }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let reply = fetch(request, 10)
        if case .failed(let code) = reply, [.cannotFindHost, .dnsLookupFailed].contains(code) { return .unreachableRegion(region) }
        let listed = outcome(of: reply, host: "Amazon Bedrock")
        guard case .works(let models) = listed, !models.isEmpty else { return listed }
        // Only regional names such as us.anthropic.… are in this list, not a plain model id or an ARN.
        let unlisted = wanted.first { model in
            model.range(of: #"^[a-z-]+\.anthropic\."#, options: .regularExpression) != nil && !models.contains { $0.id == model }
        }
        return unlisted.map { .noModel($0) } ?? listed
    }

    static func isRegion(_ text: String) -> Bool {
        text.range(of: #"^[a-z]{2}(-[a-z]+)+-[0-9]{1,2}$"#, options: .regularExpression) != nil
    }

    /// What one short `claude -p` turn on an AWS profile printed. Nil when it printed nothing in time.
    static func bedrockTurn(_ output: Data?, model: String) -> Outcome {
        guard let output, let reply = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any],
              let failed = reply["is_error"] as? Bool else { return .unreachable("Amazon Bedrock") }
        guard failed else { return .works([]) }
        let said = reply["result"] as? String ?? ""
        func has(_ pattern: String) -> Bool { said.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if has(#"could not load|expired|sso session|unrecognizedclient|security token|credential resolve timed out"#) { return .awsSignedOut }
        if has(#"on-demand throughput|model identifier|model.{0,80}(not found|not exist|not available)|selected model"#) {
            return .noModel(model.isEmpty ? "sonnet" : model)
        }
        if has(#"not authorized|access ?denied|have access|\b403\b"#) { return .notAllowed }
        if has(#"\b429\b|too many"#) { return .limited }
        if has(#"enotfound|econnrefused|unable to connect|connection error|timed? ?out"#) { return .unreachable("Amazon Bedrock") }
        return .refused("Amazon Bedrock", said.isEmpty ? "the test failed" : String(said.prefix(160)))
    }

    // MARK: Replies

    private static func outcome(of reply: Reply, host: String, model: String? = nil) -> Outcome {
        switch reply {
        case .stopped: return .stopped
        case .failed(.notConnectedToInternet): return .offline
        // macOS itself refuses plain http to an address outside the local network.
        case .failed(.appTransportSecurityRequiresSecureConnection): return .insecure
        case .failed: return .unreachable(host)
        case .http(200..<300, let data): return .works(models(in: data))
        case .http(let status, let data):
            let said = words(in: data)
            switch status {
            case 400 where said.contains("anthropic-workspace-id"): return .needsWorkspaceKey
            case 401: return .rejected
            // AWS answers a bad key with 403 too. A good one that may not read the list says "not authorized to perform".
            case 403 where host == "Amazon Bedrock": return said.contains("not authorized to perform") ? .works([]) : .rejected
            case 403: return model == nil ? .rejected : .notAllowed
            case 404: if let model { return .noModel(model) }
            case 429: return .limited
            default: break
            }
            return .refused(host, said.isEmpty ? "error \(status)" : said)
        }
    }

    /// The error text of a reply, short enough for one line.
    private static func words(in data: Data) -> String {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = json?["error"] as? [String: Any]
        return String((error?["message"] as? String ?? json?["error"] as? String ?? json?["message"] as? String ?? json?["Message"] as? String ?? "").prefix(300))
    }

    /// Anthropic's and OpenAI's lists hold `data`, Bedrock's holds `inferenceProfileSummaries`.
    private static func models(in data: Data) -> [Model] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        if let profiles = json["inferenceProfileSummaries"] as? [[String: Any]] {
            return profiles.compactMap { row in
                guard let id = row["inferenceProfileId"] as? String, id.contains("anthropic.") else { return nil }
                return Model(id: id, name: row["inferenceProfileName"] as? String ?? id)
            }
        }
        return (json["data"] as? [[String: Any]] ?? []).compactMap { row in
            guard let id = row["id"] as? String, !id.isEmpty else { return nil }
            // Only OpenRouter says these.
            let sees = ((row["architecture"] as? [String: Any])?["input_modalities"] as? [String])?.contains("image")
            let usesTools = (row["supported_parameters"] as? [String])?.contains("tools")
            return Model(id: id, name: row["display_name"] as? String ?? row["name"] as? String ?? id,
                         suitsGlide: sees == false || usesTools == false ? false : sees)
        }
    }

    /// Whether the key can go in a header as it is: a line break or a curly quote from copying cannot.
    private static func sendable(_ key: String) -> Bool { key.unicodeScalars.allSatisfy { (33...126).contains($0.value) } }

    /// Never follows a redirect: that would hand the key to another address.
    private final class StaysPut: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: StaysPut(), delegateQueue: nil)
    }()

    private static func fetch(_ request: URLRequest, within seconds: TimeInterval, cancel: Codex.Cancel?) -> Reply {
        final class Box: @unchecked Sendable { var reply = Reply.failed(.unknown) }
        let box = Box(), done = DispatchSemaphore(value: 0)
        var request = request
        request.timeoutInterval = seconds
        let task = session.dataTask(with: request) { data, response, error in
            if let response = response as? HTTPURLResponse {
                box.reply = .http(response.statusCode, data ?? Data())
            } else {
                box.reply = .failed((error as? URLError)?.code ?? .unknown)
            }
            done.signal()
        }
        task.resume()
        let deadline = Date().addingTimeInterval(seconds)
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            guard cancel?.isCancelled != true, Date() < deadline else {
                task.cancel()
                return cancel?.isCancelled == true ? .stopped : .failed(.timedOut)
            }
        }
        return box.reply
    }
}
