import Foundation
import Network

/// The smallest MCP server Claude Code will talk to: JSON-RPC over HTTP POST on localhost, bearer token.
final class MCPServer {
    let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    private(set) var port: UInt16 = 0
    private static let maxHeaders = 64 * 1024
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "glide.mcp")
    let tools: Tools
    private var calls: [UUID: Task<Void, Never>] = [:]

    init(tools: Tools) { self.tools = tools }

    func start() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: params)
        listener = l
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: self.queue)
            self.read(c, Data())
        }
        port = try await withCheckedThrowingContinuation { cont in
            l.stateUpdateHandler = { [weak l] state in
                switch state {
                case .ready:
                    l?.stateUpdateHandler = nil
                    cont.resume(returning: l?.port?.rawValue ?? 0)
                case .failed(let e):
                    l?.stateUpdateHandler = nil
                    cont.resume(throwing: e)
                default: break
                }
            }
            l.start(queue: queue)
        }
    }

    func cancelCalls() {
        queue.async {
            self.calls.values.forEach { $0.cancel() }
        }
    }

    private func read(_ c: NWConnection, _ buffered: Data) {
        var buffer = buffered
        let end = buffer.range(of: Data("\r\n\r\n".utf8))
        // Any local program can connect, so what it sends before showing the token is limited.
        guard buffer.distance(from: buffer.startIndex, to: end?.lowerBound ?? buffer.endIndex) <= Self.maxHeaders else { c.cancel(); return }
        if let end {
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            let lines = head.components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            guard headers["authorization"] == "Bearer \(token)" else {
                send(c, status: "401 Unauthorized", body: Data()) { c.cancel() }
                return
            }
            let length = Int(headers["content-length"] ?? "") ?? 0
            guard length >= 0, length < 16_000_000 else { c.cancel(); return }
            if buffer.distance(from: end.upperBound, to: buffer.endIndex) >= length {
                let bodyEnd = buffer.index(end.upperBound, offsetBy: length)
                let body = Data(buffer[end.upperBound..<bodyEnd])
                let rest = Data(buffer[bodyEnd...])
                guard lines.first?.hasPrefix("POST ") == true else {
                    send(c, status: "405 Method Not Allowed", body: Data()) { self.read(c, rest) }
                    return
                }
                let id = UUID()
                let normalized = lines.first?.hasPrefix("POST /mcp/normalized ") == true
                calls[id] = Task {
                    let reply = await self.handle(body, normalized: normalized)
                    self.queue.async {
                        self.calls[id] = nil
                        self.send(c, status: reply == nil ? "202 Accepted" : "200 OK", body: reply ?? Data()) {
                            self.read(c, rest)
                        }
                    }
                }
                return
            }
        }
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { buffer.append(data) }
            if error != nil || (done && data == nil) { c.cancel(); return }
            self.read(c, buffer)
        }
    }

    private func send(_ c: NWConnection, status: String, body: Data, then: @escaping () -> Void) {
        var out = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n".utf8)
        out.append(body)
        c.send(content: out, completion: .contentProcessed { error in
            if error != nil { c.cancel() } else { then() }
        })
    }

    /// `normalized`: the client (Gemini through agy) gives coordinates on a 0-1000 scale; Tools converts them.
    private func handle(_ body: Data, normalized: Bool) async -> Data? {
        guard let msg = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let id = msg["id"], let method = msg["method"] as? String
        else { return nil }
        let params = msg["params"] as? [String: Any] ?? [:]
        var response: [String: Any] = ["jsonrpc": "2.0", "id": id]
        switch method {
        case "initialize":
            response["result"] = [
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "glide", "version": "1.0"],
            ] as [String: Any]
        case "ping":
            response["result"] = [String: Any]()
        case "tools/list":
            response["result"] = ["tools": tools.available]
        case "tools/call":
            let content = await tools.call(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:], normalized: normalized)
            response["result"] = content
        default:
            response["error"] = ["code": -32601, "message": "method not found"] as [String: Any]
        }
        return try? JSONSerialization.data(withJSONObject: response)
    }
}
