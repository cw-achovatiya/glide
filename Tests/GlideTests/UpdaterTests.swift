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
        for other in ["https://evil.example.com/x", "https://githubusercontent.com.evil.com/x", "https://release-assets.githubusercontent.com:444/x"] {
            request.url = URL(string: other)
            #expect(ReleaseFeed.redirected(request) == nil)
        }
        request.url = URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/1")
        #expect(ReleaseFeed.redirected(request)?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func anAnonymousRequestGoesOnlyToListedHosts() throws {
        for allowed in ["https://api.github.com/x", "https://github.com/cw-achovatiya/glide/releases/latest/download/SHA256SUMS.txt"] {
            let url = try #require(URL(string: allowed))
            let request = try #require(ReleaseFeed.request(url, token: nil, accept: "*/*"))
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
        for other in ["http://github.com/x", "https://gist.github.com/x", "https://example.com/x"] {
            #expect(ReleaseFeed.request(try #require(URL(string: other)), token: nil, accept: "*/*") == nil)
        }
    }

    @Test func refusedAccessIsToldApartFromARateLimitAndAPassingFault() throws {
        let url = try #require(URL(string: "https://api.github.com/repos/cw-achovatiya/glide/releases/latest"))
        func access(_ status: Int, _ headers: [String: String] = [:], _ at: URL? = nil) -> ReleaseFeed.Access {
            ReleaseFeed.access(HTTPURLResponse(url: at ?? url, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
        #expect(access(200) == .ok)
        #expect(access(401) == .denied)
        #expect(access(404) == .denied)
        #expect(access(403) == .denied)
        #expect(access(403, ["X-RateLimit-Remaining": "0"]) == .limited)
        #expect(access(403, ["Retry-After": "60"]) == .limited)
        #expect(access(429) == .limited)
        #expect(access(500) == .failed)
        #expect(access(200, [:], URL(string: "http://api.github.com/x")) == .failed)
    }

    @Test func releaseFilesAreReadByNameAndOffListLinksAreDropped() {
        let json = Data(#"""
        {"tag_name":"v2.0.6","assets":[
          {"name":"SHA256SUMS.txt","url":"https://api.github.com/repos/o/r/releases/assets/7","browser_download_url":"https://github.com/o/r/releases/download/v2.0.6/SHA256SUMS.txt"},
          {"name":"SHA256SUMS.txt.sig","url":"https://api.github.com/repos/o/r/releases/assets/8","browser_download_url":"https://evil.example.com/SHA256SUMS.txt.sig"}]}
        """#.utf8)
        let assets = ReleaseFeed.assets(in: json)
        #expect(assets?["SHA256SUMS.txt"]?.absoluteString == "https://github.com/o/r/releases/download/v2.0.6/SHA256SUMS.txt")
        #expect(assets?["SHA256SUMS.txt.sig"] == nil)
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

    @Test func aPolicyFileDecidesAndABrokenOneTurnsAutomaticUpdatesOff() throws {
        let r = try FakeRelease()
        let system = r.folder.appendingPathComponent("system.json").path, user = r.folder.appendingPathComponent("user.json").path
        #expect(UpdatePolicy.read(paths: [system, user]) == UpdatePolicy())
        try Data(#"{"pin":"2.0.6"}"#.utf8).write(to: URL(fileURLWithPath: user))
        #expect(UpdatePolicy.read(paths: [system, user]) == UpdatePolicy(autoUpdate: true, pin: "2.0.6", file: user))
        try Data(#"{"autoUpdate":false}"#.utf8).write(to: URL(fileURLWithPath: system))
        #expect(UpdatePolicy.read(paths: [system, user]) == UpdatePolicy(autoUpdate: false, pin: nil, file: system))
        try Data(#"{"pin":null}"#.utf8).write(to: URL(fileURLWithPath: system))
        #expect(UpdatePolicy.read(paths: [system, user]) == UpdatePolicy(autoUpdate: true, pin: nil, file: system))
        let closed = UpdatePolicy(autoUpdate: false, pin: nil, file: system, broken: true)
        for broken in ["{", #"{"pin":"../2"}"#, #"{"autoUpdate":"no"}"#, #"{"autoUpdate":0}"#, #"{"autoupdate":false}"#, "[]"] {
            try Data(broken.utf8).write(to: URL(fileURLWithPath: system))
            #expect(UpdatePolicy.read(paths: [system, user]) == closed, "\(broken)")
        }
        try FileManager.default.removeItem(atPath: system)
        try FileManager.default.createSymbolicLink(atPath: system, withDestinationPath: r.folder.appendingPathComponent("missing").path)
        #expect(UpdatePolicy.read(paths: [system, user]) == closed)
        #expect(!closed.allows("2.0.6") && !closed.permits("2.0.6", manual: true))
        #expect(UpdatePolicy(pin: "2.0.6").allows("2.0.6") && UpdatePolicy(pin: "2.0.6").allows("2.00.6") && !UpdatePolicy(pin: "2.0.6").allows("2.0.7"))
        #expect(UpdatePolicy().allows("9.0"))
        #expect(UpdatePolicy(autoUpdate: false).permits("2.0.6", manual: true) && !UpdatePolicy(autoUpdate: false).permits("2.0.6", manual: false))
    }

    @Test func smallFilesAreReadOnlyWhenRegularAndShort() throws {
        let r = try FakeRelease()
        let file = r.folder.appendingPathComponent("small"), link = r.folder.appendingPathComponent("link")
        let pipe = r.folder.appendingPathComponent("pipe")
        try Data("12345".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(mkfifo(pipe.path, 0o600) == 0)
        #expect(UpdateFiles.readSmall(file.path, limit: 5) == Data("12345".utf8))
        #expect(UpdateFiles.readSmall(file.path, limit: 4) == nil)
        #expect(UpdateFiles.readSmall(link.path, limit: 5) == nil)
        #expect(UpdateFiles.readSmall(pipe.path, limit: 5) == nil)
        #expect(UpdateFiles.readSmall(r.folder.appendingPathComponent("none").path, limit: 5) == nil)
    }

    @Test func aMarkerThatCannotBeWrittenIsReported() throws {
        let r = try FakeRelease()
        let notAFolder = r.folder.appendingPathComponent("file")
        try Data("x".utf8).write(to: notAFolder)
        #expect(!UpdateFiles.writePending(PendingUpdate(from: "2.0.5", to: "2.0.6", launches: 0), in: notAFolder))
        #expect(UpdateFiles.writePending(nil, in: r.folder))
        #expect(UpdateFiles.writePending(PendingUpdate(from: "2.0.5", to: "2.0.6", launches: 0), in: r.folder))
    }

    @Test func aVersionOnTrialOrANewMajorOneIsNotInstalledOnItsOwn() {
        #expect(Updater.mayInstall(manual: false, automatic: true, idle: true, major: false, watching: false))
        #expect(!Updater.mayInstall(manual: true, automatic: true, idle: true, major: false, watching: true))
        #expect(!Updater.mayInstall(manual: false, automatic: true, idle: true, major: true, watching: false))
        #expect(Updater.mayInstall(manual: true, automatic: false, idle: true, major: true, watching: false))
        #expect(!Updater.mayInstall(manual: false, automatic: false, idle: true, major: false, watching: false))
        #expect(!Updater.mayInstall(manual: true, automatic: true, idle: false, major: false, watching: false))
    }

    @Test func theExchangeLeavesTheNewCopyInPlaceAndKeepsTheOld() throws {
        let r = try FakeRelease()
        let location = r.folder.appendingPathComponent("Glide.app"), new = r.folder.appendingPathComponent("Glide.app.new")
        let old = r.folder.appendingPathComponent("Glide.app.old")
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: location.appendingPathComponent("v"))
        try Data("new".utf8).write(to: new.appendingPathComponent("v"))
        #expect(Updater.exchange(new, into: location, keeping: old))
        #expect(try Data(contentsOf: location.appendingPathComponent("v")) == Data("new".utf8))
        #expect(try Data(contentsOf: old.appendingPathComponent("v")) == Data("old".utf8))
        #expect(!FileManager.default.fileExists(atPath: new.path))
        #expect(!Updater.exchange(new, into: location, keeping: old))
        #expect(try Data(contentsOf: location.appendingPathComponent("v")) == Data("new".utf8))
    }

    @Test func automaticChecksWaitSixHoursPlusJitter() {
        let now = Date()
        #expect(UpdateCheck.isDue(last: nil, now: now, jitter: 600))
        #expect(!UpdateCheck.isDue(last: now.addingTimeInterval(-6 * 3600), now: now, jitter: 600))
        #expect(UpdateCheck.isDue(last: now.addingTimeInterval(-6 * 3600 - 600), now: now, jitter: 600))
        #expect(UpdateCheck.isDue(last: now.addingTimeInterval(3600), now: now, jitter: 0))
    }

    @Test func aNewFirstNumberNeedsTheUsersOK() {
        #expect(UpdateCheck.isMajorJump("3.0.1", from: "2.9.400"))
        #expect(!UpdateCheck.isMajorJump("2.1.0", from: "2.0.9"))
        #expect(UpdateCheck.isMajorJump("3.0", from: "(dev build)"))
    }

    @Test func aVersionThatDidNotStartIsRolledBackOnItsNextLaunch() {
        let first = PendingUpdate(from: "2.0.5", to: "2.0.6", launches: 1)
        var again = first
        again.launches = 2
        #expect(UpdateFiles.launchCheck(nil, running: "2.0.6") == .none)
        #expect(UpdateFiles.launchCheck(first, running: "2.0.6") == .watch(first))
        #expect(UpdateFiles.launchCheck(again, running: "2.0.6") == .rollBack(again))
        #expect(UpdateFiles.launchCheck(again, running: "2.0.5") == .none)
        #expect(UpdateFiles.launchCheck(PendingUpdate(from: "../x", to: "2.0.6", launches: 2), running: "2.0.6") == .none)
        for from in ["2.0.6", "2.0.7"] {
            #expect(UpdateFiles.launchCheck(PendingUpdate(from: from, to: "2.0.6", launches: 2), running: "2.0.6") == .none)
        }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("glide-pending-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        UpdateFiles.writePending(PendingUpdate(from: "2.0.5", to: "2.0.6", launches: 0), in: support)
        UpdateFiles.countLaunch(running: "2.0.5", in: support)
        UpdateFiles.countLaunch(running: "2.0.6", in: support)
        #expect(UpdateFiles.readPending(in: support) == first)
        UpdateFiles.countLaunch(running: "2.0.6", in: support)
        #expect(UpdateFiles.launchCheck(UpdateFiles.readPending(in: support), running: "2.0.6") == .rollBack(again))
        UpdateFiles.writePending(nil, in: support)
        #expect(UpdateFiles.readPending(in: support) == nil)
    }

    @Test func onlyOnePreviousCopyIsKeptAndARolledBackOneGoes() throws {
        let r = try FakeRelease()
        let support = r.folder.appendingPathComponent("support"), parent = r.folder.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let old = parent.appendingPathComponent("Glide.app.old")
        for version in ["2.0.4", "2.0.5"] {
            try FileManager.default.copyItem(at: try r.app(version: version), to: old)
            UpdateFiles.keepPrevious(old, running: "2.0.6", identifier: "dev.glide.test", in: support)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: support.appendingPathComponent("previous").path) == ["Glide-2.0.5.app"])
        #expect(!FileManager.default.fileExists(atPath: old.path))
        let kept = try #require(UpdateFiles.previous("2.0.5", in: support))
        #expect(UpdateFiles.previous("../2", in: support) == nil)
        #expect((try? UpdateCheck.check(app: kept, version: "2.0.5", installed: r.installed, newer: false)) != nil)
        #expect(rejection { try UpdateCheck.check(app: kept, version: "2.0.5", installed: r.installed) } == .notNewer)
        try FileManager.default.copyItem(at: try r.app(version: "2.0.7"), to: old)
        UpdateFiles.keepPrevious(old, running: "2.0.6", identifier: "dev.glide.test", in: support)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func aFailedMoveKeepsTheEarlierBackup() throws {
        let r = try FakeRelease()
        let support = r.folder.appendingPathComponent("support"), old = r.folder.appendingPathComponent("Glide.app.old")
        try FileManager.default.copyItem(at: try r.app(version: "2.0.4"), to: old)
        UpdateFiles.keepPrevious(old, running: "2.0.6", identifier: "dev.glide.test", in: support)
        try FileManager.default.copyItem(at: try r.app(version: "2.0.5"), to: old)
        UpdateFiles.keepPrevious(old, running: "2.0.6", identifier: "dev.glide.test", in: support) { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: support.appendingPathComponent("previous").path) == ["Glide-2.0.4.app"])
        #expect(!FileManager.default.fileExists(atPath: support.appendingPathComponent("previous.staging").path))
    }

    @Test func theUpdateLogStaysUnderItsLimit() throws {
        let r = try FakeRelease()
        let log = r.folder.appendingPathComponent("logs/update.log")
        for i in 0..<300 { UpdateLog.append("line \(i) " + String(repeating: "x", count: 40), to: log, limit: 4096) }
        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text.utf8.count <= 4096)
        #expect(text.hasSuffix("line 299 " + String(repeating: "x", count: 40) + "\n"))
        #expect(text.split(separator: "\n").allSatisfy { $0.contains("line ") })
    }

    @Test func pressingInstallWaitsForWorkInProgressButNotForTheUserToLeave() {
        #expect(Updater.quietEnough(now: true, free: true, idle: false, userIdle: false))
        #expect(!Updater.quietEnough(now: true, free: false, idle: true, userIdle: true))
        #expect(!Updater.quietEnough(now: false, free: true, idle: true, userIdle: false))
        #expect(!Updater.quietEnough(now: false, free: true, idle: false, userIdle: true))
    }

    @Test func aVerySlowDownloadHasTimeToFinish() {
        let zip = 16.5 * 1024 * 1024, slow = 8.0 * 1024
        #expect(Updater.configuration.timeoutIntervalForResource > zip / slow)
    }

    @Test func aFailedUpdateSaysWhy() {
        #expect(UpdateFailure(UpdateRejection.checksum) == .notChecked)
        #expect(UpdateFailure(URLError(.notConnectedToInternet)) == .noAnswer)
        #expect(UpdateFailure(POSIXError(.ENOSPC)) == .noRoom)
        #expect(UpdateFailure(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                                      userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])) == .noRoom)
    }

    /// Uninstalling must take every key with it, so the installer's list has to know them all.
    @Test func removingGlidesDataRemovesEveryKey() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("scripts/install.sh"), encoding: .utf8)
        var services = Connection.allCases.compactMap(\.keychainService)
        #expect(services.count == 3)
        let sources = root.appendingPathComponent("Sources/Glide")
        // The others are written out where they are used.
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            services += text.matches(of: #/service: (?:String = )?"([^"]+)"/#).map { String($0.1) }
        }
        #expect(services.contains("Glide saved tasks key") && services.contains("Glide GitHub access"))
        for service in services { #expect(script.contains("\"\(service)\""), "\(service) would stay in the Keychain") }
    }

    @Test func releaseNotesArePlainTextCutShort() {
        let long = String(repeating: "a", count: 5000)
        #expect(ReleaseFeed.notes(in: Data(#"{"name":"Glide 2.0.6","body":"\#(long)"}"#.utf8))?.count == 4000)
        #expect(ReleaseFeed.notes(in: Data(#"{"name":" ","body":null}"#.utf8)) == nil)
    }

    @MainActor @Test func withoutAKeyUpdatesAreOffAndNothingIsChecked() {
        let updater = Updater(info: [:], location: FileManager.default.temporaryDirectory.appendingPathComponent("Glide.app"))
        #expect(!updater.isOn)
        updater.check()
        #expect(updater.state == .waiting)
    }
}

/// Answers requests from a table, so the updater's whole download path runs without the network.
final class FakeGitHub: URLProtocol {
    struct Answer {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [String: Answer] = [:]
    nonisolated(unsafe) private static var log: [URLRequest] = []

    static func reset(_ table: [String: Answer]) {
        lock.withLock { answers = table; log = [] }
    }

    static var seen: [URLRequest] { lock.withLock { log } }

    static var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeGitHub.self]
        c.timeoutIntervalForRequest = 10
        c.timeoutIntervalForResource = 30
        return c
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let answer = Self.lock.withLock { () -> Answer? in
            Self.log.append(request)
            return Self.answers[url.absoluteString]
        } ?? Answer(status: 404)
        guard let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers) else { return }
        if answer.status == 302, let location = answer.headers["Location"].flatMap(URL.init(string:)) {
            var next = request
            next.url = location
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized)
struct UpdaterDownloadTests {
    static let api = "https://api.github.com/repos/cw-achovatiya/glide/releases/latest"
    static let probe = "https://api.github.com/repos/cw-achovatiya/glide/releases?per_page=1"
    static let page = "https://github.com/cw-achovatiya/glide/releases/download/v2.0.6/"
    static let latestPage = "https://github.com/cw-achovatiya/glide/releases/latest/download/"
    static let storage = "https://release-assets.githubusercontent.com/asset/"

    /// A signed release for 2.0.6 as GitHub serves it: each file at `base`, redirected to the storage host.
    private static func files(_ r: FakeRelease, base: String, version: String = "2.0.6",
                              signer: Curve25519.Signing.PrivateKey? = nil) throws -> (table: [String: FakeGitHub.Answer], zip: String) {
        let (zip, name) = try r.zip(try r.app(version: version), version: version)
        let sums = r.sums(hash: try UpdateCheck.sha256(of: zip), name: name)
        var table: [String: FakeGitHub.Answer] = [:]
        for (file, body) in [("SHA256SUMS.txt", sums), ("SHA256SUMS.txt.sig", try r.sign(sums, with: signer)), (name, try Data(contentsOf: zip))] {
            table[base + file] = .init(status: 302, headers: ["Location": storage + file])
            table[storage + file] = .init(body: body)
        }
        return (table, name)
    }

    private static func releaseJSON(_ names: [String]) -> Data {
        let assets = names.map { #"{"name":"\#($0)","url":"https://api.github.com/repos/cw-achovatiya/glide/releases/assets/1","browser_download_url":"\#(page + $0)"}"# }
        return Data(#"{"tag_name":"v2.0.6","assets":[\#(assets.joined(separator: ","))]}"#.utf8)
    }

    private static func fetch(_ r: FakeRelease, policy: UpdatePolicy = UpdatePolicy(), skip: String? = nil,
                              tokens: @escaping () -> [GitHubToken] = { [] }) async -> Updater.Outcome {
        await Updater.fetch(key: r.key.publicKey, installed: r.installed, policy: policy, skip: skip,
                            configuration: FakeGitHub.configuration, tokens: tokens)
    }

    @Test func aPinnedOrSkippedVersionIsNotDownloaded() async throws {
        let r = try FakeRelease()
        var (table, zip) = try Self.files(r, base: Self.page)
        table[Self.api] = .init(body: Self.releaseJSON(["SHA256SUMS.txt", "SHA256SUMS.txt.sig", zip]))
        for (policy, skip) in [(UpdatePolicy(pin: "2.0.7"), nil), (UpdatePolicy(), "2.0.6")] {
            FakeGitHub.reset(table)
            #expect(await Self.fetch(r, policy: policy, skip: skip) == .upToDate)
            #expect(!FakeGitHub.seen.contains { $0.url?.lastPathComponent == zip })
        }
        FakeGitHub.reset(table)
        #expect(Self.version(await Self.fetch(r, policy: UpdatePolicy(pin: "2.0.6"))) == "2.0.6")
    }

    @Test func theReleaseNotesComeWithTheDownload() async throws {
        let r = try FakeRelease()
        var (table, zip) = try Self.files(r, base: Self.page)
        var json = try #require(try JSONSerialization.jsonObject(with: Self.releaseJSON(["SHA256SUMS.txt", "SHA256SUMS.txt.sig", zip])) as? [String: Any])
        json["name"] = "Glide 2.0.6"
        json["body"] = "Faster pill."
        table[Self.api] = .init(body: try JSONSerialization.data(withJSONObject: json))
        FakeGitHub.reset(table)
        let outcome = await Self.fetch(r)
        guard case let .ready(_, folder, _, notes) = outcome else { Issue.record("not ready: \(outcome)"); return }
        try? FileManager.default.removeItem(at: folder)
        #expect(notes == "Glide 2.0.6\n\nFaster pill.")
    }

    private static func version(_ outcome: Updater.Outcome) -> String? {
        guard case let .ready(_, folder, version, _) = outcome else { return nil }
        try? FileManager.default.removeItem(at: folder)
        return version
    }

    private static var noTokenLeft: Bool {
        FakeGitHub.seen.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil || $0.url?.host == "api.github.com" }
    }

    @Test func aPublicReleaseInstallsWithoutAnyToken() async throws {
        let r = try FakeRelease()
        var (table, zip) = try Self.files(r, base: Self.page)
        table[Self.api] = .init(body: Self.releaseJSON(["SHA256SUMS.txt", "SHA256SUMS.txt.sig", zip]))
        FakeGitHub.reset(table)
        var asked = false
        let outcome = await Self.fetch(r, tokens: { asked = true; return [] })
        #expect(Self.version(outcome) == "2.0.6")
        #expect(!asked)
        #expect(FakeGitHub.seen.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        #expect(FakeGitHub.seen.contains { $0.url?.host == "release-assets.githubusercontent.com" })
    }

    @Test func aRateLimitedAPIFallsBackToTheDownloadLinks() async throws {
        let r = try FakeRelease()
        var (table, _) = try Self.files(r, base: Self.latestPage)
        table[Self.api] = .init(status: 403, headers: ["X-RateLimit-Remaining": "0"])
        FakeGitHub.reset(table)
        let token = try #require(GitHubToken("ghp_limitedtoo"))
        #expect(Self.version(await Self.fetch(r, tokens: { [token] })) == "2.0.6")
        #expect(FakeGitHub.seen.filter { $0.url?.absoluteString == Self.api }.count == 2)
        #expect(Self.noTokenLeft)
    }

    @Test func aReleaseNotYetPublishedIsUpToDate() async throws {
        let r = try FakeRelease()
        FakeGitHub.reset([Self.api: .init(status: 404), Self.probe: .init(body: Data("[]".utf8))])
        #expect(await Self.fetch(r) == .upToDate)
    }

    @Test func aSignatureFromAnotherKeyStopsBeforeTheZipIsFetched() async throws {
        let r = try FakeRelease()
        var (table, zip) = try Self.files(r, base: Self.page, signer: Curve25519.Signing.PrivateKey())
        table[Self.api] = .init(body: Self.releaseJSON(["SHA256SUMS.txt", "SHA256SUMS.txt.sig", zip]))
        FakeGitHub.reset(table)
        #expect(await Self.fetch(r) == .failed(.notChecked))
        #expect(!FakeGitHub.seen.contains { $0.url?.lastPathComponent == zip })
    }

    @Test func theSameVersionIsNotDownloaded() async throws {
        let r = try FakeRelease()
        var (table, zip) = try Self.files(r, base: Self.page, version: r.installed.version)
        table[Self.api] = .init(body: Self.releaseJSON(["SHA256SUMS.txt", "SHA256SUMS.txt.sig", zip]))
        FakeGitHub.reset(table)
        #expect(await Self.fetch(r) == .upToDate)
        #expect(!FakeGitHub.seen.contains { $0.url?.lastPathComponent == zip })
    }

    @Test func aRedirectOffTheHostListIsNotFollowed() async throws {
        let r = try FakeRelease()
        var (table, zip) = try Self.files(r, base: Self.page)
        table[Self.api] = .init(body: Self.releaseJSON(["SHA256SUMS.txt", "SHA256SUMS.txt.sig", zip]))
        table[Self.page + "SHA256SUMS.txt"] = .init(status: 302, headers: ["Location": "https://evil.example.com/SHA256SUMS.txt"])
        table["https://evil.example.com/SHA256SUMS.txt"] = table[Self.storage + "SHA256SUMS.txt"]
        FakeGitHub.reset(table)
        #expect(await Self.fetch(r) == .failed(.noAnswer))
        #expect(!FakeGitHub.seen.contains { $0.url?.host == "evil.example.com" })
    }

    @Test func aDownloadStopsAtItsLimitInMemoryAndOnDisk() async throws {
        let r = try FakeRelease()
        let url = try #require(URL(string: Self.storage + "big"))
        FakeGitHub.reset([url.absoluteString: .init(body: Data(count: 3 << 20))])
        let session = FakeGitHub.configuration
        let file = r.folder.appendingPathComponent("big.zip")
        for target in [nil, file] {
            await #expect(throws: URLError.self) { try await Updater.receive(url, session, limit: 1 << 20, to: target) }
        }
        #expect(try await Updater.receive(url, session, limit: 3 << 20).count == 3 << 20)
        try await Updater.receive(url, session, limit: 3 << 20, to: file)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int == 3 << 20)
    }
}
