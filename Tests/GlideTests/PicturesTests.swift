import AppKit
import Foundation
import Testing
@testable import Glide

struct PointingTests {
    @Test func onlyWordsThatPointAtSomethingCount() {
        for said in ["(spoken) click this", "what's here?", "close that one", "move these to the bin", "yeh kya hai", "yahan click karo",
                     "is wale ko band karo", "यह क्या है"] {
            #expect(Pointing.mentionsPlace(said), "\(said)")
        }
        for said in ["(spoken) open Chrome", "check whether it rains", "thistle and hereford", "is it raining"] {
            #expect(!Pointing.mentionsPlace(said), "\(said)")
        }
    }

    // A second display to the right of a 1512x982 laptop, frames 1024 px on the long side.
    private let bounds = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
    private let frame = CGSize(width: 1024, height: 576)

    @Test func aPointBecomesFramePixelsOrTheThousandScale() {
        let p = CGPoint(x: 1512 + 1280, y: 720)
        #expect(Pointing.framePoint(p, bounds: bounds, frame: frame, normalized: false) == CGPoint(x: 512, y: 288))
        #expect(Pointing.framePoint(p, bounds: bounds, frame: frame, normalized: true) == CGPoint(x: 500, y: 500))
    }

    @Test func aPointOnAnotherDisplayIsNotMapped() {
        #expect(Pointing.framePoint(CGPoint(x: 700, y: 400), bounds: bounds, frame: frame, normalized: false) == nil)
        #expect(Pointing.frameRect(CGRect(x: 100, y: 100, width: 50, height: 50), bounds: bounds, frame: frame, normalized: true) == nil)
    }

    @Test func aMarkedAreaIsClippedToTheDisplayAndScaled() {
        let r = Pointing.frameRect(CGRect(x: 1400, y: 0, width: 752, height: 360), bounds: bounds, frame: frame, normalized: false)
        #expect(r == CGRect(x: 0, y: 0, width: 256, height: 144))
    }

    @Test func cocoaRectsBecomeTopLeftScreenPoints() {
        // A display above the main one: Cocoa y grows upward from the main display's bottom.
        let above = NSRect(x: 0, y: 982, width: 1920, height: 1080)
        let r = AreaPicker.globalRect(NSRect(x: 100, y: 980, width: 200, height: 50), screenFrame: above, primaryHeight: 982)
        #expect(r == CGRect(x: 100, y: -1030, width: 200, height: 50))
    }

    @Test func theRingKeepsTheFrameSize() throws {
        let image = try #require(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)?.makeImage())
        let frame = try jpeg(CIImage(cgImage: image))
        let ringed = try #require(Pointing.ring(on: frame, at: CGPoint(x: 100, y: 50)))
        #expect(Pointing.pixelSize(of: ringed) == CGSize(width: 400, height: 200))
        #expect(ringed != frame)
    }
}

struct AttachmentTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("glide-pictures-\(UUID().uuidString)")
    }

    private func picture(_ width: Int, _ height: Int) throws -> CGImage {
        try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)?.makeImage())
    }

    @Test func aLargePictureIsShrunkAndSavedPrivately() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = try #require(NSBitmapImageRep(cgImage: try picture(4000, 2000)).representation(using: .png, properties: [:]))
        let name = try Attachments.store(.data(png), in: dir)
        #expect(Attachments.isOwn(name))
        let saved = try #require(Attachments.url(name, in: dir))
        #expect(Pointing.pixelSize(of: try Data(contentsOf: saved)) == CGSize(width: 1568, height: 784))
        let folderMode = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        let fileMode = try FileManager.default.attributesOfItem(atPath: saved.path)[.posixPermissions] as? Int
        #expect(folderMode == 0o700)
        #expect(fileMode == 0o600)
        Attachments.removeAll(except: [], in: dir)
        #expect(!FileManager.default.fileExists(atPath: saved.path))
    }

    @Test func tooLargeOrNotAPictureIsRefusedBeforeDecoding() {
        #expect(throws: GlideError.self) { try Attachments.downscaled(.data(Data(count: Attachments.maxDataBytes + 1))) }
        #expect(throws: GlideError.self) { try Attachments.downscaled(.data(Data("not a picture".utf8))) }
        #expect(throws: GlideError.self) { try Attachments.downscaled(.file(URL(fileURLWithPath: NSTemporaryDirectory()))) }
    }

    @Test func onlyNamesGlideMadeAreOpened() {
        #expect(Attachments.url("../chat.json", in: folder()) == nil)
        #expect(Attachments.url("/etc/passwd", in: folder()) == nil)
        #expect(Attachments.url(UUID().uuidString + ".jpg", in: folder()) != nil)
    }

    @MainActor @Test func aMessageCarriesAtMostFourPictures() async {
        let draft = ChatDraft()
        draft.add(Array(repeating: .data(Data("x".utf8)), count: 5))
        #expect(draft.preparing == Attachments.limit)
        #expect(!draft.isEmpty)
        #expect(draft.room == 0)
        #expect(draft.problem?.contains("up to 4") == true)
        for _ in 0..<100 where draft.preparing > 0 { try? await Task.sleep(nanoseconds: 20_000_000) }
        #expect(draft.preparing == 0)
        #expect(draft.pictures.isEmpty)
        #expect(draft.isEmpty)
        draft.text = "half a message"
        #expect(!draft.isEmpty)
        #expect(draft.problem == "Glide can't read that file. Add a picture, a PDF or a text file.")
    }

    @Test func aPDFAndATextFileAreKeptAsTheyAreAndOthersRefused() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func file(_ name: String, _ data: Data) throws -> Attachments.Source {
            let url = dir.appendingPathComponent(name)
            try data.write(to: url)
            return .file(url)
        }
        let page = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 100)
        let context = try #require(CGDataConsumer(data: page).flatMap { CGContext(consumer: $0, mediaBox: &bounds, nil) })
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 20, y: 50)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "tax total 4200")), context)
        context.endPDFPage()
        context.closePDF()
        let pdf = page as Data
        let kept = try Attachments.store(try file("tax.pdf", pdf), in: dir)
        #expect(kept.hasSuffix(".pdf") && Attachments.isOwn(kept))
        let text = try Attachments.store(try file("notes.rs", Data("fn main() {}".utf8)), in: dir)
        #expect(text.hasSuffix(".txt"))

        let block = Attachments.block(Attachment(file: kept, name: "tax.pdf"), pdf)
        #expect(block["type"] as? String == "document")
        // Codex and Antigravity take no PDF, so they get its words.
        for sent in [ACP.prompt([block], images: false), Codex.input([block])] {
            #expect((sent.first?["text"] as? String)?.contains("4200") == true)
        }
        #expect(throws: GlideError.self) { try Attachments.store(try file("a.docx", Data([0x50, 0x4B, 3, 4, 0, 0])), in: dir) }
        #expect(throws: GlideError.self) { try Attachments.store(try file("big.txt", Data(repeating: 97, count: Attachments.maxTextBytes + 1)), in: dir) }
    }
}

struct ACPImageTests {
    private let content: [[String: Any]] = [
        ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": "AAAA"]],
        ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": "BBBB"]],
        ["type": "text", "text": "what is this"],
    ]

    @Test func theCapabilityIsReadAndMissingMeansNo() {
        let yes: [String: Any] = ["agentCapabilities": ["promptCapabilities": ["image": true]]]
        let no: [String: Any] = ["agentCapabilities": ["promptCapabilities": ["image": false]]]
        #expect(ACP.takesImages(yes))
        #expect(!ACP.takesImages(no))
        #expect(!ACP.takesImages(["agentCapabilities": [String: Any]()]))
        #expect(!ACP.takesImages(nil))
    }

    @Test func withoutTheCapabilityPicturesAreLeftOutAndTheModelIsTold() {
        let kept = ACP.prompt(content)
        #expect(kept.filter { $0["type"] as? String == "image" }.count == 2)
        let dropped = ACP.prompt(content, images: false)
        #expect(dropped.allSatisfy { $0["type"] as? String == "text" })
        #expect((dropped.last?["text"] as? String)?.contains("left out 2 pictures") == true)
    }
}

struct MarkAreaShortcutTests {
    @Test func markAreaTakesTheNextIdAndAFreeStandardKey() {
        #expect(GlideAction.markArea.hotKeyID == 23)
        #expect(GlideAction.skipSpeech.hotKeyID == 22)
        let d = UserDefaults(suiteName: "glide.mark.\(UUID().uuidString)")!
        let standard = Shortcuts.shortcut(for: .markArea, d)
        #expect(standard?.label == "⌃⌥M")
        for other in GlideAction.allCases where other != .markArea {
            #expect(other.standard.map { $0.code == standard?.code && $0.modifiers == standard?.modifiers } != true)
        }
    }

    @Test func theStandardKeyStepsAsideForOneTheUserAlreadyChose() throws {
        let d = UserDefaults(suiteName: "glide.mark.\(UUID().uuidString)")!
        let m = try #require(GlideAction.markArea.standard)
        Shortcuts.set(m, for: .newChat, d)
        #expect(Shortcuts.shortcut(for: .markArea, d) == nil)
        #expect(Shortcuts.shortcut(for: .newChat, d)?.label == m.label)
    }
}
