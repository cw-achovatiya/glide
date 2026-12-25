import Foundation
import Testing
@testable import Glide

struct ConnectionViewTests {
    @Test func aTypedKeyDoesNotGoAlongToAnotherServer() {
        var drafts = ConnectionDrafts(address: ServerPreset.openRouter.address, model: "a", serverKey: .init(typed: "sk-or", replacing: true))
        drafts.choose(.ollama)
        #expect(drafts.address == ServerPreset.ollama.address && drafts.model.isEmpty)
        #expect(drafts.serverKey == .init())
    }

    @Test func theScreenSaysWhoGetsTheRequests() {
        func who(_ connection: Connection, _ address: String = "", account: String? = nil) -> String {
            connection.recipient(customAddress: address, account: account)
        }
        #expect(who(.claudeCode).contains("Anthropic"))
        #expect(who(.codex).contains("OpenAI"))
        #expect(who(.antigravity).contains("Google"))
        #expect(who(.terminalSetup, account: "Amazon Bedrock").contains("Amazon"))
        #expect(who(.custom, "https://openrouter.ai/api").contains("openrouter.ai"))
        #expect(who(.custom, "http://localhost:11434").contains("a server on this Mac"))
        #expect(!who(.custom, "https://localhost.example.com").contains("on this Mac"))
        #expect(who(.custom).contains("the server you enter"))
    }

    @Test func aSavedKeyIsReplacedOnlyAfterReplace() {
        var key = ConnectionDrafts.Key()
        #expect(key.value(saved: true) == nil)
        #expect(key.value(saved: false) == "")
        key.replacing = true
        key.typed = " sk-new \n"
        #expect(key.value(saved: true) == "sk-new")
    }

    @Test func testAndSaveNeedsTheFieldsItsConnectionUses() {
        var drafts = ConnectionDrafts()
        #expect(!drafts.canTest(.apiKey, saved: false))
        #expect(!drafts.canTest(.bedrock, saved: false))
        #expect(drafts.canTest(.bedrock, saved: true))
        #expect(!drafts.canTest(.custom, saved: true))
        drafts.bedrock.signIn = .profile
        #expect(!drafts.canTest(.bedrock, saved: true))
        drafts.bedrock.profile = "work"
        #expect(drafts.canTest(.bedrock, saved: false))
        drafts.address = "http://localhost:11434"
        #expect(drafts.canTest(.custom, saved: false))
    }
}

struct AppNotesTests {
    private let notes = ["com.apple.mail": AppNotes.Note(name: "Mail", text: "Sign with Best, Sam.")]

    @Test func aNoteIsSentOnlyForItsOwnApp() throws {
        let line = try #require(AppNotes.line(for: "com.apple.mail", in: notes, neverTouch: [:]))
        #expect(line.contains("Sign with Best, Sam.") && line.contains("never give permission"))
        #expect(AppNotes.line(for: "com.apple.mail.helper", in: notes, neverTouch: [:]) == nil)
        #expect(AppNotes.line(for: nil, in: notes, neverTouch: [:]) == nil)
    }

    @Test func noNoteForAnAppGlideMustNeverTouch() {
        #expect(AppNotes.line(for: "com.apple.mail", in: notes, neverTouch: ["com.apple.mail": "Mail"]) == nil)
    }

    @Test func aLongNoteFromAnEditedFileIsCut() throws {
        let long = ["a.b": AppNotes.Note(name: "A", text: String(repeating: "é", count: 5_000))]
        #expect(try #require(AppNotes.line(for: "a.b", in: long, neverTouch: [:])).filter { $0 == "é" }.count == AppNotes.longest)
    }

    @Test func notesComeBackAndOnlyTheUserCanReadThem() throws {
        let folder = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("app-notes.json")
        #expect(AppNotes.load(from: file).isEmpty)
        #expect(AppNotes.save(notes, to: file))
        #expect(AppNotes.load(from: file) == notes)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        try Data("not json".utf8).write(to: file)
        #expect(AppNotes.load(from: file).isEmpty)
    }
}
