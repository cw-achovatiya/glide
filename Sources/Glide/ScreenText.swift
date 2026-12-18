import Foundation
import ImageIO
import Vision

/// On-device OCR of a frame, for what the accessibility tree does not name.
enum ScreenText {
    /// One "text" element per recognised line, in the frame's pixels. Empty on timeout or error.
    static func elements(in frame: Data, firstID: Int, timeout: TimeInterval = 1) async -> [UIElement] {
        let (results, continuation) = AsyncStream.makeStream(of: [UIElement].self)
        // A task group would wait for Vision to return, and its first call can stall while the model loads.
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.yield(recognise(frame, firstID: firstID))
            continuation.finish()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            continuation.yield([])
            continuation.finish()
        }
        return await results.first { _ in true } ?? []
    }

    private static func recognise(_ frame: Data, firstID: Int) -> [UIElement] {
        guard let source = CGImageSourceCreateWithData(frame as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return [] }

        let lines = (request.results ?? []).compactMap { line in
            line.topCandidates(1).first.map { (name: $0.string, box: line.boundingBox) }
        }
        return lines.enumerated().map { index, line in
            var rect = VNImageRectForNormalizedRect(line.box, image.width, image.height)
            // Vision's origin is bottom-left.
            rect.origin.y = CGFloat(image.height) - rect.maxY
            return UIElement(id: firstID + index, role: "text", name: line.name, rect: rect)
        }
    }
}
