import AppKit
import ImageIO

/// A picture added to a chat message. Only the file name is saved; the picture itself is in `Attachments.folder`.
struct Attachment: Codable, Equatable, Hashable {
    let file: String
    /// For an area marked on screen: where it was, in global screen points (top-left origin).
    var region: CGRect?
}

enum Attachments {
    static let limit = 4
    /// Claude shrinks anything larger, so a bigger picture only costs upload time.
    static let longEdge = 1568
    static let maxBytes = 30_000_000
    static let maxDataBytes = 200_000_000
    static let maxPixels = 120_000_000

    static var folder: URL { Journal.home.appendingPathComponent("attachments") }

    enum Source {
        case file(URL), data(Data), image(CGImage)
    }

    private static let tooBig = GlideError("That picture is too large. Use one under 30 MB.")
    private static let unreadable = GlideError("That file is not a picture Glide can read.")

    /// Shrinks the picture to `longEdge`, saves it as JPEG and returns its file name. Runs off the main thread.
    static func prepare(_ source: Source, in folder: URL = folder) async throws -> String {
        try await Task.detached(priority: .userInitiated) { try store(source, in: folder) }.value
    }

    static func store(_ source: Source, in folder: URL) throws -> String {
        let data = try jpeg(downscaled(source), quality: 0.85)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let name = UUID().uuidString + ".jpg"
        guard fm.createFile(atPath: folder.appendingPathComponent(name).path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw GlideError("Glide could not save the picture in \(folder.path).")
        }
        return name
    }

    /// The size is checked before anything is decoded, so a huge file cannot stall or exhaust memory.
    static func downscaled(_ source: Source) throws -> CIImage {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let imageSource: CGImageSource?
        switch source {
        case .image(let image):
            let k = min(1, Double(longEdge) / Double(max(image.width, image.height, 1)))
            return CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true)
        case .file(let url):
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { throw unreadable }
            guard values?.fileSize ?? 0 <= maxBytes else { throw tooBig }
            imageSource = CGImageSourceCreateWithURL(url as CFURL, options)
        case .data(let data):
            // Already in memory, and a clipboard picture is often uncompressed TIFF; the pixel limit below still applies.
            guard data.count <= maxDataBytes else { throw tooBig }
            imageSource = CGImageSourceCreateWithData(data as CFData, options)
        }
        guard let imageSource, CGImageSourceGetCount(imageSource) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, options) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
        else { throw unreadable }
        guard w <= maxPixels / h else { throw tooBig }
        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge, kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnail as CFDictionary) else { throw unreadable }
        return CIImage(cgImage: image)
    }

    /// Only names Glide made: chat.json can be edited by hand, and must not point at other files.
    static func isOwn(_ file: String) -> Bool {
        file.range(of: #"^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\.jpg$"#, options: .regularExpression) != nil
    }

    static func url(_ file: String, in folder: URL = folder) -> URL? {
        isOwn(file) ? folder.appendingPathComponent(file) : nil
    }

    /// The pictures that are still on disk, with their bytes. Reads files, so not for the main thread.
    static func load(_ list: [Attachment], in folder: URL = folder) -> [(Attachment, Data)] {
        list.compactMap { a in url(a.file, in: folder).flatMap { try? Data(contentsOf: $0) }.map { (a, $0) } }
    }

    static func remove(_ files: [String], in folder: URL = folder) {
        for file in files { if let url = url(file, in: folder) { try? FileManager.default.removeItem(at: url) } }
    }

    /// Deletes pictures no message refers to any more, such as ones from turns the chat let go of.
    static func removeAll(except keep: Set<String>, in folder: URL = folder) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        remove(names.filter { !keep.contains($0) }, in: folder)
    }

    private static let thumbnails = NSCache<NSString, NSImage>()

    static func thumbnail(_ file: String) async -> NSImage? {
        if let hit = thumbnails.object(forKey: file as NSString) { return hit }
        let image = await Task.detached(priority: .userInitiated) { () -> NSImage? in
            guard let url = url(file), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }.value
        if let image { thumbnails.setObject(image, forKey: file as NSString) }
        return image
    }
}
