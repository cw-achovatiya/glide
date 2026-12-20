import Foundation
import Testing
@testable import Glide

struct ProcessOutputLatencyTests {
    private func medianMilliseconds(_ path: String, _ arguments: [String]) throws -> Double {
        var times: [Double] = []
        for _ in 0..<20 {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = arguments
            p.standardOutput = out
            try p.run()
            let t0 = Date()
            _ = Providers.output(of: p, out, within: 5)
            times.append(Date().timeIntervalSince(t0) * 1000)
        }
        return times.sorted()[times.count / 2]
    }

    @Test func aTrivialCommandReturnsAsSoonAsItEndsNotAfterAFixedWait() throws {
        let quiet = try medianMilliseconds("/usr/bin/true", [])
        let talking = try medianMilliseconds("/bin/echo", ["hi"])
        print("Providers.output median ms: true \(quiet), echo \(talking)")
        #expect(quiet < 150 && talking < 150)
    }
}
