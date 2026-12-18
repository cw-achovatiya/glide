import AppKit
import Testing
@testable import Glide

struct ScreenTextTests {
    @Test func findsLinesWithTopLeftPixelRects() async throws {
        let frame = try frame(width: 1024, height: 640)
        let clock = ContinuousClock()
        var found: [UIElement] = []
        // Generous limit: the first call on a machine loads the model.
        let cold = await clock.measure { found = await ScreenText.elements(in: frame, firstID: 7, timeout: 30) }
        let warm = await clock.measure { found = await ScreenText.elements(in: frame, firstID: 7, timeout: 30) }
        print("OCR cold \(cold), warm \(warm)")

        let top = try #require(found.first { $0.name.contains("Settings") })
        let bottom = try #require(found.first { $0.name.contains("Download") })
        #expect(CGRect(x: 0, y: 0, width: 512, height: 320).contains(top.rect))
        #expect(CGRect(x: 512, y: 320, width: 512, height: 320).contains(bottom.rect))
        #expect(found.map(\.id).sorted() == [7, 8])
        #expect(found.allSatisfy { $0.role == "text" })
    }

    @Test func returnsNothingForUnreadableData() async {
        #expect(await ScreenText.elements(in: Data("not an image".utf8), firstID: 1).isEmpty)
    }

    /// "Settings" near the top left, "Download" near the bottom right.
    private func frame(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black]
        // This context's origin is bottom-left.
        ("Settings" as NSString).draw(at: CGPoint(x: 60, y: height - 100), withAttributes: style)
        ("Download" as NSString).draw(at: CGPoint(x: 720, y: 60), withAttributes: style)
        let image = try #require(context.makeImage())
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]))
    }
}
