import AppKit
import ImageIO

/// "Click this", "what's here": where the user had the pointer when they began asking, shown to the model as a note
/// and a ring on the frame. Only for requests whose words point at something.
enum Pointing {
    private static let words: Set<String> = [
        "this", "here", "that", "these",
        "yeh", "ye", "yahan", "yahaan", "yaha", "idhar",
        "यह", "ये", "यहाँ", "यहां", "इधर",
    ]

    static func mentionsPlace(_ text: String) -> Bool {
        let tokens = text.lowercased().split { !$0.isLetter }.map(String.init)
        if tokens.contains(where: words.contains) { return true }
        return zip(tokens, tokens.dropFirst()).contains { ["is", "iss", "इस"].contains($0) && ["wale", "wala", "wali", "वाले", "वाला"].contains($1) }
    }

    /// The pointer now, or nil when it is over one of Glide's own windows, where it says nothing about the task.
    @MainActor static func capture() -> CGPoint? {
        // The window a click there would reach: a Chat window covered by another app does not count.
        let top = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        guard !NSApp.windows.contains(where: { $0.windowNumber == top }), let p = CGEvent(source: nil)?.location else { return nil }
        // Over an app Glide must never touch, the place says nothing Glide may use.
        return NeverTouch.refusal(front: nil, points: [p]) == nil ? p : nil
    }

    /// A global rectangle (top-left origin) in the frame of the display at `bounds`: pixels of `frame`, or 0-1000 when
    /// `normalized`. Nil when it is not on that display.
    static func frameRect(_ r: CGRect, bounds: CGRect, frame: CGSize, normalized: Bool) -> CGRect? {
        let on = r.intersection(bounds)
        guard !on.isNull, bounds.width > 0, bounds.height > 0 else { return nil }
        let w = normalized ? 1000 : frame.width, h = normalized ? 1000 : frame.height
        let kx = w / bounds.width, ky = h / bounds.height
        return CGRect(x: ((on.minX - bounds.minX) * kx).rounded(), y: ((on.minY - bounds.minY) * ky).rounded(),
                      width: (on.width * kx).rounded(), height: (on.height * ky).rounded())
    }

    static func framePoint(_ p: CGPoint, bounds: CGRect, frame: CGSize, normalized: Bool) -> CGPoint? {
        guard bounds.contains(p) else { return nil }
        return frameRect(CGRect(origin: p, size: .zero), bounds: bounds, frame: frame, normalized: normalized)?.origin
    }

    static func pointerNote(_ p: CGPoint, normalized: Bool) -> String {
        "The user's pointer was at \(Int(p.x)), \(Int(p.y))\(normalized ? " on the 0-1000 scale of" : " in") this frame when they asked, " +
            "marked with a ring that is not part of the screen. \"This\", \"here\" and \"that\" most likely mean what is under it."
    }

    static func regionNote(picture: Int, _ r: CGRect?, normalized: Bool) -> String {
        guard let r else { return "Picture \(picture) is an area the user marked on another display, not the one in this frame." }
        return "Picture \(picture) is an area the user marked on screen, at \(Int(r.minX)), \(Int(r.minY)), " +
            "\(Int(r.width)) wide and \(Int(r.height)) high\(normalized ? " on the 0-1000 scale of" : " in") this frame."
    }

    static func pixelSize(of jpeg: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double
        else { return nil }
        return CGSize(width: w, height: h)
    }

    /// The frame with a ring around `p` (frame pixels, top-left origin).
    static func ring(on frame: Data, at p: CGPoint) -> Data? {
        guard let source = CGImageSourceCreateWithData(frame as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let center = CGPoint(x: p.x, y: Double(image.height) - p.y)
        let circle = CGRect(x: center.x - 16, y: center.y - 16, width: 32, height: 32)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
        ctx.setLineWidth(6)
        ctx.strokeEllipse(in: circle)
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.1, blue: 0.45, alpha: 1))
        ctx.setLineWidth(3)
        ctx.strokeEllipse(in: circle)
        guard let marked = ctx.makeImage() else { return nil }
        return try? jpeg(CIImage(cgImage: marked))
    }
}
