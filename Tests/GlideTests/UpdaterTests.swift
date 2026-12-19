import CryptoKit
import Foundation
import Testing
@testable import Glide

/// Builds a real ad-hoc signed app and its signed checksum list, the way a release has them.
private final class FakeRelease {
    let folder: URL
    let key = Curve25519.Signing.PrivateKey()
    let installed = InstalledGlide(identifier: "dev.glide.test", version: "2.0.5", requirement: #"identifier "dev.glide.test""#)

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("glide-updater-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func app(version: String = "2.0.6", identifier: String = "dev.glide.test", requirement: String? = nil,
             extra: [String: String] = [:], name: String = "Glide.app") throws -> URL {
        let source = folder.appendingPathComponent("build-\(UUID().uuidString)")
        let app = source.appendingPathComponent(name)
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: macOS.appendingPathComponent("Glide").path)
        var info: [String: String] = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Glide", "CFBundlePackageType": "APPL",
                                      "CFBundleShortVersionString": version]
        info.merge(extra) { $1 }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let designated = requirement ?? #"identifier "\#(identifier)""#
        try #require(UpdateCheck.run("/usr/bin/codesign", ["--force", "--sign", "-", "-r=designated => \(designated)", app.path], within: 60))
        return app
    }

    func zip(_ app: URL, version: String = "2.0.6", alsoAdd: URL? = nil) throws -> (URL, String) {
        let name = "Glide-\(version)-macos-universal.zip"
        let zip = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: zip)
        let parent = app.deletingLastPathComponent()
        if let alsoAdd { try FileManager.default.copyItem(at: alsoAdd, to: parent.appendingPathComponent(alsoAdd.lastPathComponent)) }
        try #require(UpdateCheck.run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", parent.path, zip.path], within: 60))
        return (zip, name)
    }

    func sums(hash: String, name: String) -> Data { Data("\(hash)  \(name)\nffff  Glide-x.dmg\n".utf8) }

    func sign(_ data: Data, with signer: Curve25519.Signing.PrivateKey? = nil) throws -> Data {
        Data(try (signer ?? key).signature(for: data).base64EncodedString().utf8)
    }

    func verify(_ zip: URL, sums: Data, signature: Data) throws -> URL {
        let release = try UpdateCheck.release(sums: sums, signature: signature, key: key.publicKey, installedVersion: installed.version)
        let work = folder.appendingPathComponent("work-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        return try UpdateCheck.verifiedApp(zip: zip, release: release, in: work, installed: installed)
    }

    /// The whole path for one app: zip it, list it, sign the list, check it.
    func verify(app: URL, zipVersion: String = "2.0.6") throws -> URL {
        let (zip, name) = try self.zip(app, version: zipVersion)
        let sums = sums(hash: try UpdateCheck.sha256(of: zip), name: name)
        return try verify(zip, sums: sums, signature: try sign(sums))
    }
}

private func rejection(_ body: () throws -> Any) -> UpdateRejection? {
    do {
        _ = try body()
        return nil
    } catch {
        return error as? UpdateRejection
    }
}

struct UpdaterTests {
    @Test func aSignedNewerReleaseIsAccepted() throws {
        let r = try FakeRelease()
        let app = try r.verify(app: try r.app())
        #expect(app.lastPathComponent == "Glide.app")
    }

    @Test func aMissingSignatureIsRefused() throws {
        let r = try FakeRelease()
        let (zip, name) = try r.zip(try r.app())
        let sums = r.sums(hash: try UpdateCheck.sha256(of: zip), name: name)
        #expect(rejection { try r.verify(zip, sums: sums, signature: Data()) } == .unsigned)
        #expect(rejection { try r.verify(zip, sums: sums, signature: Data("not base64!".utf8)) } == .unsigned)
    }

    @Test func aSignatureFromAnotherKeyIsRefused() throws {
        let r = try FakeRelease()
        let (zip, name) = try r.zip(try r.app())
        let sums = r.sums(hash: try UpdateCheck.sha256(of: zip), name: name)
        #expect(rejection { try r.verify(zip, sums: sums, signature: try r.sign(sums, with: Curve25519.Signing.PrivateKey())) } == .badSignature)
    }

    @Test func aListChangedAfterSigningIsRefused() throws {
        let r = try FakeRelease()
        let (zip, name) = try r.zip(try r.app())
        let sums = r.sums(hash: try UpdateCheck.sha256(of: zip), name: name)
        let signature = try r.sign(sums)
        #expect(rejection { try r.verify(zip, sums: sums + Data("extra\n".utf8), signature: signature) } == .badSignature)
    }

    @Test func aZipThatDoesNotMatchItsChecksumIsRefused() throws {
        let r = try FakeRelease()
        let (zip, name) = try r.zip(try r.app())
        let sums = r.sums(hash: String(repeating: "0", count: 64), name: name)
        #expect(rejection { try r.verify(zip, sums: sums, signature: try r.sign(sums)) } == .checksum)
    }

    @Test func anotherBundleIdentifierIsRefused() throws {
        let r = try FakeRelease()
        #expect(rejection { try r.verify(app: try r.app(identifier: "com.example.other", requirement: #"identifier "dev.glide.test""#)) } == .identifier)
    }

    @Test func aBrokenSignatureIsRefused() throws {
        let r = try FakeRelease()
        let app = try r.app()
        let handle = try FileHandle(forWritingTo: app.appendingPathComponent("Contents/MacOS/Glide"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("tampered".utf8))
        try handle.close()
        #expect(rejection { try r.verify(app: app) } == .codesign)
    }

    @Test func aChangedCodeRequirementIsRefused() throws {
        let r = try FakeRelease()
        let app = try r.app(requirement: #"identifier "dev.glide.test" and anchor apple"#)
        #expect(rejection { try r.verify(app: app) } == .codesign)
    }

    @Test(arguments: ["2.0.5", "2.0.4", "1.99.99"])
    func aVersionThatIsNotNewerIsRefused(version: String) throws {
        let r = try FakeRelease()
        #expect(rejection { try r.verify(app: try r.app(version: version), zipVersion: version) } == .notNewer)
    }

    @Test func anAppOlderThanItsZipNameIsRefused() throws {
        let r = try FakeRelease()
        #expect(rejection { try r.verify(app: try r.app(version: "2.0.4"), zipVersion: "2.0.6") } == .version)
    }

    @Test func aDeveloperBuildIsRefused() throws {
        let r = try FakeRelease()
        #expect(rejection { try r.verify(app: try r.app(extra: ["GlideSource": "/tmp/glide"])) } == .developerBuild)
    }

    @Test func aZipHoldingMoreThanTheAppIsRefused() throws {
        let r = try FakeRelease()
        let app = try r.app()
        let stray = r.folder.appendingPathComponent("stray.txt")
        try Data("x".utf8).write(to: stray)
        let (zip, name) = try r.zip(app, alsoAdd: stray)
        let sums = r.sums(hash: try UpdateCheck.sha256(of: zip), name: name)
        #expect(rejection { try r.verify(zip, sums: sums, signature: try r.sign(sums)) } == .contents)
    }

    @Test(arguments: ["../Glide-2.0.6-macos-universal.zip", "Glide-2.0.6-macos-universal.dmg", "Other-2.0.6-macos-universal.zip",
                      "Glide-2.0.x-macos-universal.zip", "Glide-2.0.6-macos-sparc.zip", "Glide-2..6-macos-universal.zip"])
    func anUnexpectedNameIsRefused(name: String) throws {
        let r = try FakeRelease()
        let sums = r.sums(hash: String(repeating: "a", count: 64), name: name)
        #expect(rejection { try UpdateCheck.release(sums: sums, signature: try r.sign(sums), key: r.key.publicKey, installedVersion: "2.0.5") } == .badName)
    }

    @Test func anUppercaseOrShortHashIsRefused() throws {
        let r = try FakeRelease()
        for hash in [String(repeating: "A", count: 64), String(repeating: "a", count: 63)] {
            let sums = r.sums(hash: hash, name: "Glide-2.0.6-macos-universal.zip")
            #expect(rejection { try UpdateCheck.release(sums: sums, signature: try r.sign(sums), key: r.key.publicKey, installedVersion: "2.0.5") } == .badName)
        }
    }

    @Test func aReleaseForAnotherProcessorIsRefused() throws {
        let r = try FakeRelease()
        let sums = r.sums(hash: String(repeating: "a", count: 64), name: "Glide-2.0.6-macos-x86_64.zip")
        #expect(rejection {
            try UpdateCheck.release(sums: sums, signature: try r.sign(sums), key: r.key.publicKey, installedVersion: "2.0.5", processors: ["universal", "arm64"])
        } == .wrongProcessor)
    }

    @Test func versionsCompareByNumber() {
        #expect(UpdateCheck.isNewer("2.0.10", than: "2.0.9"))
        #expect(UpdateCheck.isNewer("2.1", than: "2.0.99"))
        #expect(!UpdateCheck.isNewer("2.0.9", than: "2.0.10"))
        #expect(!UpdateCheck.isNewer("2.0", than: "2.0.0"))
        #expect(!UpdateCheck.isNewer("2.0.x", than: "1.0"))
        #expect(!UpdateCheck.isNewer("3.0", than: "(dev build)"))
    }

    @Test func theGhSignInComesBeforeThePastedTokenAndJunkIsSkipped() {
        #expect(GitHubToken.candidates(gh: { "gho_fromgh\n" }, saved: { "ghp_pasted" }).map(\.value) == ["gho_fromgh", "ghp_pasted"])
        #expect(GitHubToken.candidates(gh: { nil }, saved: { " ghp_pasted " }).map(\.value) == ["ghp_pasted"])
        #expect(GitHubToken.candidates(gh: { "ghp_same" }, saved: { "ghp_same" }).map(\.value) == ["ghp_same"])
        #expect(GitHubToken.candidates(gh: { "bad token\r\nX-Evil: 1" }, saved: { "" }).isEmpty)
        #expect(GitHubToken.candidates(gh: { nil }, saved: { "" }).isEmpty)
    }

    @Test func aTokenNeverPrints() throws {
        let token = try #require(GitHubToken("ghp_secretvalue123"))
        var dumped = ""
        dump(token, to: &dumped)
        for text in ["\(token)", String(reflecting: token), dumped, "\([token])"] {
            #expect(!text.contains("secretvalue"))
        }
    }

    @Test func theTokenGoesOnlyToTheAPIOverHTTPS() throws {
        let token = try #require(GitHubToken("ghp_x"))
        let api = try #require(URL(string: "https://api.github.com/repos/cw-achovatiya/glide/releases/assets/1"))
        #expect(ReleaseFeed.request(api, token: token, accept: "application/octet-stream")?.value(forHTTPHeaderField: "Authorization") == "Bearer ghp_x")
        for other in ["http://api.github.com/x", "https://api.github.com.evil.com/x", "https://github.com/x", "https://api.github.com:8443/x",
                      "https://user@api.github.com/x"] {
            #expect(ReleaseFeed.request(try #require(URL(string: other)), token: token, accept: "*/*") == nil)
        }
    }

    @Test func aRedirectOffTheAPILosesTheToken() throws {
        let token = try #require(GitHubToken("ghp_x"))
        let api = try #require(URL(string: "https://api.github.com/repos/cw-achovatiya/glide/releases/assets/1"))
        var request = try #require(ReleaseFeed.request(api, token: token, accept: "application/octet-stream"))
        request.url = URL(string: "https://objects.githubusercontent.com/release-asset?sig=abc")
        let cdn = try #require(ReleaseFeed.redirected(request))
        #expect(cdn.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(cdn.value(forHTTPHeaderField: "Accept") == "application/octet-stream")
        request.url = URL(string: "http://objects.githubusercontent.com/release-asset")
        #expect(ReleaseFeed.redirected(request) == nil)
        request.url = api
        #expect(ReleaseFeed.redirected(request)?.value(forHTTPHeaderField: "Authorization") == "Bearer ghp_x")
    }

    @Test func refusedAccessIsToldApartFromAPassingFault() throws {
        let url = try #require(URL(string: "https://api.github.com/repos/cw-achovatiya/glide/releases/latest"))
        func access(_ status: Int, _ headers: [String: String] = [:], _ at: URL? = nil) -> ReleaseFeed.Access {
            ReleaseFeed.access(HTTPURLResponse(url: at ?? url, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
        #expect(access(200) == .ok)
        #expect(access(401) == .denied)
        #expect(access(404) == .denied)
        #expect(access(403) == .denied)
        #expect(access(403, ["X-RateLimit-Remaining": "0"]) == .failed)
        #expect(access(403, ["Retry-After": "60"]) == .failed)
        #expect(access(500) == .failed)
        #expect(access(200, [:], URL(string: "http://api.github.com/x")) == .failed)
    }

    @Test func releaseFilesAreReadByName() {
        let json = Data(#"{"tag_name":"v2.0.6","assets":[{"name":"SHA256SUMS.txt","url":"https://api.github.com/repos/o/r/releases/assets/7","size":3}]}"#.utf8)
        #expect(ReleaseFeed.assets(in: json)?["SHA256SUMS.txt"]?.absoluteString == "https://api.github.com/repos/o/r/releases/assets/7")
        #expect(ReleaseFeed.assets(in: Data("{\"message\":\"Not Found\"}".utf8)) == nil)
    }

    @Test func theUpdaterIsOffUnlessAReleaseCopyHasAKeyAndCanReplaceItself() throws {
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let writable = FileManager.default.temporaryDirectory.appendingPathComponent("Glide.app")
        #expect(Updater.key(info: ["GlideUpdateKey": key], location: writable) != nil)
        #expect(Updater.key(info: [:], location: writable) == nil)
        #expect(Updater.key(info: ["GlideUpdateKey": "short"], location: writable) == nil)
        #expect(Updater.key(info: ["GlideUpdateKey": key, "GlideSource": "/src"], location: writable) == nil)
        #expect(Updater.key(info: ["GlideUpdateKey": key], location: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/Glide.app")) == nil)
        #expect(Updater.key(info: ["GlideUpdateKey": key], location: URL(fileURLWithPath: "/System/Glide.app")) == nil)
    }
}
