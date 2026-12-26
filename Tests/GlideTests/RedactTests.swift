import Foundation
import Testing
@testable import Glide

/// Every key here is made up.
struct RedactTests {
    @Test(arguments: [
        ("error: invalid x-api-key sk-ant-api03-abcDEF123456_ghiJKL-789", "error: invalid x-api-key [key]"),
        ("using AIzaSyA1234567890abcdefghijklmnopqrstu now", "using [key] now"),
        ("AKIAABCDEFGHIJKLMNOP rejected", "[key] rejected"),
        ("ghp_abcdefghijklmnopqrstuvwxyz0123456789", "[key]"), ("github_pat_11ABCDEFG0abcdefghijkl_mnop", "[key]"),
        ("jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.abcDEF123 end", "jwt [key] end"),
        ("Authorization: Bearer abc.def.ghi", "Authorization: Bearer [key]"), ("sent bearer 0a1b2c3d4e5f6a7b", "sent bearer [key]"),
        (#"{"access_token":"abcdefgh","user":"me"}"#, #"{"access_token":"[key]","user":"me"}"#),
        ("GET https://a.example/x?api_key=abcd1234&page=2", "GET https://a.example/x?api_key=[key]&page=2"),
        ("ANTHROPIC_API_KEY=abcdefgh", "ANTHROPIC_API_KEY=[key]"), ("my password is hunter2", "my password is [key]"),
        ("Password: hunter22", "Password: [key]"), ("git clone https://me:pa55@git.example/x.git", "git clone https://[key]@git.example/x.git"),
        ("PGPASSWORD=correcthorse", "PGPASSWORD=[key]"), (#"userPassword: "abcdefgh""#, #"userPassword: "[key]""#),
        (#"password="correct horse battery" ok"#, #"password="[key]" ok"#), ("mysql --password hunter2 -h db", "mysql --password [key] -h db"),
        (#"mysql --password "correct horse battery""#, #"mysql --password "[key]""#), ("docker login --password 'hunter22secret'", "docker login --password '[key]'"),
        ("sk_live_abcdefghij0123456789", "[key]"), ("ya29.a0AfH6SMBabcdefghij0123456789", "[key]"),
        ("glpat-abcdefghij0123456789", "[key]"), ("npm_abcdefghij0123456789abcdefghij012345", "[key]"),
        ("-----BEGIN RSA PRIVATE KEY-----\nMIIEow\nabc\n-----END RSA PRIVATE KEY-----", "[key]"),
    ])
    func secretsAreTakenOut(text: String, clean: String) {
        #expect(Redact.clean(text) == clean)
        #expect(Redact.clean(clean) == clean)
    }

    @Test(arguments: [
        "Send Priya the notes and say the key is under the mat.", "The password is incorrect. Token: expired.", "max_tokens=4096, 12 tokens used", "npm_package_devDependencies_typescript failed",
        "Open https://example.com:8080/a@b?page=2", "The bearer of good news", "Ask for a task-based skill review at 10:30", "",
    ])
    func ordinaryTextIsUnchanged(text: String) {
        #expect(Redact.clean(text) == text)
    }

    @Test func whatGlideTypedIsLeftOutButShortWordsStay() {
        #expect(Redact.clean("Signed in with correct horse, ok", typed: ["correct horse", "horse", "ok"]) == "Signed in with [typed 13 characters], ok")
    }

    @Test func theJournalKeepsNoSecret() throws {
        let mark = UUID().uuidString, journal = Journal()
        journal.request("\(mark) sign in, my password is hunter2")
        journal.toolUse(id: "1", name: "mcp__glide__act", input: ["actions": [["do": "type", "text": "correct horse"]]])
        journal.toolError(id: "1", content: "could not type correct horse")
        journal.toolError(id: "1", content: "step 1: after typing, the field holds \"12 Elm \"Rose\" Street\", which is not what was typed.")
        journal.toolError(id: "1", content: "text field \"To\" holds \"Elm Street\", not \"Rose\"")
        journal.end("ok", "I typed correct horse")
        let all = try String(contentsOf: Journal.home.appendingPathComponent("journal.jsonl"), encoding: .utf8)
        let line = try #require(all.split(separator: "\n").first { $0.contains(mark) })
        #expect(!line.contains("hunter2"))
        #expect(!line.contains("correct horse"))
        #expect(!line.contains("Elm") && !line.contains("Rose") && !line.contains("Street"))
        #expect(line.contains("the field holds something else"))
    }

    @Test func aLongLogLineIsCleanedQuickly() {
        for text in [String(repeating: "a-", count: 20_000), String(repeating: "eyJabcde.", count: 5_000), String(repeating: "token ", count: 8_000)] {
            let start = Date()
            _ = Redact.clean(text)
            #expect(Date().timeIntervalSince(start) < 3, "\(text.prefix(10))")
        }
    }
}
