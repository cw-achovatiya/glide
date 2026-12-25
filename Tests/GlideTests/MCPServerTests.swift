import Foundation
import Testing
@testable import Glide

private final class NoDesktop: Desktop {
    func frame() async throws -> Data { throw GlideError("no screen in tests") }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { throw GlideError("no screen in tests") }
    func perform(_ action: Action) async throws { throw GlideError("no screen in tests") }
    func settle() async {}
    func context() async -> String { "" }
}

private final class Cards: Presenter {
    private let lock = NSLock()
    private var texts: [String] = []
    var shown: [String] { lock.withLock { texts } }
    func show(_ text: String) async { lock.withLock { texts.append(text) } }
    func highlight(x: Double, y: Double, width: Double, height: Double, label: String) async {}
    func confirm(_ summary: String) async -> ConfirmAnswer { .no }
}

struct MCPServerTests {
    private let cards = Cards()

    private func server() async throws -> MCPServer {
        let server = MCPServer(tools: Tools(desktop: NoDesktop(), presenter: cards, elementControl: { false }))
        try await server.start()
        return server
    }

    private func request(_ text: String, token: String?, verb: String = "POST", length: String? = nil) -> Data {
        let body = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"show","arguments":{"text":"\#(text)"}}}"#
        let head = "\(verb) /mcp HTTP/1.1\r\n" + (token.map { "Authorization: Bearer \($0)\r\n" } ?? "")
            + "Content-Length: \(length ?? String(body.utf8.count))\r\n\r\n"
        return Data((head + body).utf8)
    }

    /// Sends `parts` one after the other and reads until `replies` have come, the server closes, or 3 s of silence.
    private func talk(_ port: UInt16, _ parts: [Data], replies: Int = 1) async -> (text: String, closed: Bool) {
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                let fd = socket(AF_INET, SOCK_STREAM, 0)
                defer { close(fd) }
                var limit = timeval(tv_sec: 3, tv_usec: 0), on: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                var address = sockaddr_in()
                address.sin_family = sa_family_t(AF_INET)
                address.sin_port = port.bigEndian
                address.sin_addr.s_addr = inet_addr("127.0.0.1")
                let connected = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
                guard connected == 0 else { return done.resume(returning: ("could not connect", false)) }
                for (i, part) in parts.enumerated() {
                    if i > 0 { usleep(100_000) }
                    _ = part.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
                }
                var got = Data(), closed = false
                var chunk = [UInt8](repeating: 0, count: 65_536)
                while String(decoding: got, as: UTF8.self).components(separatedBy: "HTTP/1.1 ").count - 1 < replies {
                    let n = recv(fd, &chunk, chunk.count, 0)
                    if n > 0 { got.append(contentsOf: chunk[0..<n]); continue }
                    closed = n == 0 || errno == ECONNRESET
                    break
                }
                done.resume(returning: (String(decoding: got, as: UTF8.self), closed))
            }
        }
    }

    @Test func withoutTheTokenNothingRuns() async throws {
        let server = try await server()
        for token in [nil, "wrong"] {
            #expect(await talk(server.port, [request("hi", token: token)]).text.hasPrefix("HTTP/1.1 401"))
        }
        #expect(cards.shown.isEmpty)
    }

    /// The answer comes before the body, so a program without the token cannot make Glide hold 16 MB of it.
    @Test func theTokenIsCheckedBeforeTheBody() async throws {
        let server = try await server()
        let reply = await talk(server.port, [request("hi", token: "wrong", length: "15000000")])
        #expect(reply.text.hasPrefix("HTTP/1.1 401"))
    }

    @Test func onlyPostIsAnswered() async throws {
        let server = try await server()
        #expect(await talk(server.port, [request("hi", token: server.token, verb: "GET")]).text.hasPrefix("HTTP/1.1 405"))
        #expect(cards.shown.isEmpty)
    }

    @Test func aRequestInPiecesAndTwoInOnePacketBothWork() async throws {
        let server = try await server()
        let first = request("one", token: server.token)
        #expect(await talk(server.port, [first.prefix(20), Data(first.dropFirst(20).dropLast(5)), first.suffix(5)]).text.contains("Shown."))
        let both = await talk(server.port, [request("two", token: server.token) + request("three", token: server.token)], replies: 2)
        #expect(both.text.components(separatedBy: "HTTP/1.1 200").count == 3)
        #expect(cards.shown == ["one", "two", "three"])
    }

    @Test(arguments: ["-1", "99999999999"])
    func aLengthThatCannotBeRightClosesTheConnection(length: String) async throws {
        let server = try await server()
        #expect(await talk(server.port, [request("hi", token: server.token, length: length)]).closed)
        #expect(cards.shown.isEmpty)
    }

    @Test func headersWithoutAnEndAreCutOff() async throws {
        let server = try await server()
        #expect(await talk(server.port, [Data(repeating: 65, count: 200_000)]).closed)
    }
}
