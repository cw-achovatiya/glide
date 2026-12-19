import AppKit
import CryptoKit
import Foundation
import Security

/// A release as the first line of SHA256SUMS.txt names it, after the list's signature checked out.
struct UpdateRelease: Equatable {
    let zip: String
    let sha256: String
    let version: String
}

enum UpdateRejection: Error, Equatable {
    case unsigned, badSignature, badName, wrongProcessor, notNewer, checksum, unpack, contents, identifier, version, developerBuild, codesign
}

/// The running copy. An update must carry the same identifier and code requirement, or macOS drops Glide's permissions.
struct InstalledGlide: Sendable {
    let identifier: String
    let version: String
    let requirement: String

    static func current() -> InstalledGlide? {
        guard let identifier = Bundle.main.bundleIdentifier,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        else { return nil }
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me else { return nil }
        var staticMe: SecStaticCode?
        guard SecCodeCopyStaticCode(me, [], &staticMe) == errSecSuccess, let staticMe,
              let requirement = UpdateCheck.designatedRequirement(of: staticMe)
        else { return nil }
        return InstalledGlide(identifier: identifier, version: version, requirement: requirement)
    }
}

/// Every rule an update must pass. The app is only ad-hoc signed, so the Ed25519 signature over the checksum list
/// is what proves a release is ours; everything else follows from that list.
enum UpdateCheck {
    static let processors: Set<String> = {
        #if arch(arm64)
        return ["universal", "arm64"]
        #else
        return ["universal", "x86_64"]
        #endif
    }()

    static func publicKey(base64: String) -> Curve25519.Signing.PublicKey? {
        guard let raw = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    static func release(sums: Data, signature: Data, key: Curve25519.Signing.PublicKey, installedVersion: String,
                        processors: Set<String> = processors) throws -> UpdateRelease {
        let encoded = String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !encoded.isEmpty, let raw = Data(base64Encoded: encoded) else { throw UpdateRejection.unsigned }
        guard key.isValidSignature(raw, for: sums) else { throw UpdateRejection.badSignature }
        guard let list = String(data: sums, encoding: .utf8),
              let line = list.split(separator: "\n", omittingEmptySubsequences: false).first
        else { throw UpdateRejection.badName }
        let fields = line.split(separator: " ")
        guard fields.count == 2, isSHA256(fields[0]), let (version, processor) = parse(zip: String(fields[1]))
        else { throw UpdateRejection.badName }
        guard processors.contains(processor) else { throw UpdateRejection.wrongProcessor }
        guard isNewer(version, than: installedVersion) else { throw UpdateRejection.notNewer }
        return UpdateRelease(zip: String(fields[1]), sha256: String(fields[0]), version: version)
    }

    /// `Glide-2.0.312-macos-universal.zip` gives ("2.0.312", "universal"). The name becomes a path, so nothing else passes.
    static func parse(zip name: String) -> (version: String, processor: String)? {
        guard name.hasPrefix("Glide-"), name.hasSuffix(".zip"), !name.contains("/") else { return nil }
        let middle = name.dropFirst("Glide-".count).dropLast(".zip".count)
        guard let split = middle.range(of: "-macos-") else { return nil }
        let version = String(middle[..<split.lowerBound]), processor = String(middle[split.upperBound...])
        guard numbers(version) != nil, ["universal", "arm64", "x86_64"].contains(processor) else { return nil }
        return (version, processor)
    }

    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        guard let a = numbers(candidate), let b = numbers(installed) else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func numbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 4 else { return nil }
        let values = parts.compactMap { part -> Int? in
            guard (1...9).contains(part.count), part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(part)
        }
        return values.count == parts.count ? values : nil
    }

    private static func isSHA256(_ text: Substring) -> Bool {
        text.count == 64 && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Unpacks the checked zip into `folder` and returns the app inside, once it passes every rule.
    static func verifiedApp(zip: URL, release: UpdateRelease, in folder: URL, installed: InstalledGlide) throws -> URL {
        guard (try? sha256(of: zip)) == release.sha256 else { throw UpdateRejection.checksum }
        let unpacked = folder.appendingPathComponent("unpacked")
        try? FileManager.default.removeItem(at: unpacked)
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path], within: 180) else { throw UpdateRejection.unpack }
        guard (try? FileManager.default.contentsOfDirectory(atPath: unpacked.path)) == ["Glide.app"] else { throw UpdateRejection.contents }
        let app = unpacked.appendingPathComponent("Glide.app")
        try check(app: app, version: release.version, installed: installed)
        return app
    }

    static func check(app: URL, version: String, installed: InstalledGlide) throws {
        let values = try? app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true, values?.isSymbolicLink == false,
              let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw UpdateRejection.contents }
        guard info["CFBundleIdentifier"] as? String == installed.identifier else { throw UpdateRejection.identifier }
        guard info["GlideSource"] == nil else { throw UpdateRejection.developerBuild }
        guard info["CFBundleShortVersionString"] as? String == version else { throw UpdateRejection.version }
        guard isNewer(version, than: installed.version) else { throw UpdateRejection.notNewer }
        guard signatureHolds(app: app, requirement: installed.requirement) else { throw UpdateRejection.codesign }
    }

    /// The seal must be intact and the designated requirement unchanged, the one macOS ties permissions to.
    static func signatureHolds(app: URL, requirement: String) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        var wanted: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &wanted) == errSecSuccess, let wanted else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, wanted) == errSecSuccess else { return false }
        return designatedRequirement(of: code) == requirement
    }

    static func designatedRequirement(of code: SecStaticCode) -> String? {
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess else { return nil }
        return text as String?
    }

    /// Waits on the exit, not on a pipe: another child started at the same moment can inherit a pipe and hold it open.
    /// Never call it on the main thread.
    static func run(_ tool: String, _ arguments: [String], within seconds: Double) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        guard (try? p.run()) != nil else { return false }
        guard exited.wait(timeout: .now() + seconds) == .success else {
            kill(p.processIdentifier, SIGKILL)
            return false
        }
        return p.terminationStatus == 0
    }
}

/// A GitHub token. It prints as a placeholder, so it cannot reach a log, report or error by accident.
struct GitHubToken: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let value: String

    /// Only token characters pass, so nothing else can ride into an HTTP header.
    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...255).contains(trimmed.count), trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
        else { return nil }
        value = trimmed
    }

    var description: String { "GitHubToken(hidden)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    /// The token pasted in Settings, kept in the Keychain.
    static var saved: String {
        get { Keychain.read(service: "Glide GitHub access") }
        set { Keychain.write(newValue, service: "Glide GitHub access") }
    }

    /// The gh tool's sign-in first, then the pasted token.
    static func candidates(gh: () -> String?, saved: () -> String) -> [GitHubToken] {
        var tokens: [GitHubToken] = []
        for text in [gh(), saved()] {
            guard let text, let token = GitHubToken(text), !tokens.contains(where: { $0.value == token.value }) else { continue }
            tokens.append(token)
        }
        return tokens
    }

    /// `gh auth token`, or nil when gh is missing, signed out or slow. Never call it on the main thread.
    static func fromGH() -> String? {
        guard let gh = Providers.find("gh") else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: gh)
        p.arguments = ["auth", "token", "--hostname", "github.com"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil, let data = Providers.output(of: p, out, within: 10), p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Releases live in the private repository, read through the GitHub API as someone with access.
enum ReleaseFeed {
    /// Needs the same read permission as the releases themselves, so a token that only sees the repository fails here too.
    static let releases = URL(string: "https://api.github.com/repos/cw-achovatiya/glide/releases?per_page=1")
    static let latest = URL(string: "https://api.github.com/repos/cw-achovatiya/glide/releases/latest")

    enum Access: Equatable {
        case ok, denied, failed
    }

    static func isAPI(_ url: URL?) -> Bool {
        url?.scheme == "https" && url?.host == "api.github.com" && url?.port == nil && url?.user == nil
    }

    /// The token goes only to the API host over https; anything else gets no request at all.
    static func request(_ url: URL, token: GitHubToken, accept: String) -> URLRequest? {
        guard isAPI(url) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token.value)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    /// An asset answers with a redirect to a storage host, which must never see the token.
    static func redirected(_ request: URLRequest) -> URLRequest? {
        guard request.url?.scheme == "https" else { return nil }
        guard !isAPI(request.url) else { return request }
        var stripped = request
        stripped.setValue(nil, forHTTPHeaderField: "Authorization")
        return stripped
    }

    /// 404 is what GitHub answers a private repository to someone without access.
    static func access(_ response: URLResponse) -> Access {
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else { return .failed }
        switch http.statusCode {
        case 200: return .ok
        case 401, 404: return .denied
        case 403:
            let limited = http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" || http.value(forHTTPHeaderField: "Retry-After") != nil
            return limited ? .failed : .denied
        default: return .failed
        }
    }

    /// The release's files by name, each with its API address.
    static func assets(in json: Data) -> [String: URL]? {
        struct Release: Decodable {
            struct Asset: Decodable {
                let name: String
                let url: URL
            }
            let assets: [Asset]
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: json) else { return nil }
        return Dictionary(release.assets.map { ($0.name, $0.url) }, uniquingKeysWith: { first, _ in first })
    }
}

/// Strips the token from every redirect that leaves the API host.
final class TokenGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(ReleaseFeed.redirected(request))
    }
}

/// Keeps Glide current without the user doing anything: checks at launch and every 6 hours, and swaps in a
/// verified release only while Glide is idle, then reopens. Off without an update key, for developer builds, and
/// when Glide runs from a place it cannot replace itself in. Checks need a GitHub account with access to the repository.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case waiting, checking, upToDate, ready(String), failed, needsAccess, denied
    }

    @Published private(set) var state = State.waiting
    let isOn: Bool
    private let key: Curve25519.Signing.PublicKey?
    private let location: URL
    private var staged: (app: URL, folder: URL, version: String, manual: Bool)?
    private var prepared = false
    private var busy = false
    private var isIdle: () -> Bool = { false }
    private var checkTimer: Timer?
    private var installTimer: Timer?

    init(info: [String: Any] = Bundle.main.infoDictionary ?? [:], location: URL = Bundle.main.bundleURL) {
        self.location = location
        key = Self.key(info: info, location: location)
        isOn = key != nil
    }

    nonisolated static func key(info: [String: Any], location: URL, fileManager: FileManager = .default) -> Curve25519.Signing.PublicKey? {
        guard info["GlideSource"] == nil,
              let text = info["GlideUpdateKey"] as? String,
              let key = UpdateCheck.publicKey(base64: text),
              !location.path.contains("/AppTranslocation/"),
              fileManager.isWritableFile(atPath: location.deletingLastPathComponent().path)
        else { return nil }
        return key
    }

    func start(isIdle: @escaping () -> Bool) {
        guard isOn else { return }
        self.isIdle = isIdle
        let parent = location.deletingLastPathComponent()
        busy = true
        Task.detached(priority: .utility) {
            Self.removeLeftovers(beside: parent)
            await MainActor.run {
                self.busy = false
                if Prefs.autoUpdate { self.check(manual: false) }
            }
        }
        checkTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Prefs.autoUpdate else { return }
                self.check(manual: false)
            }
        }
        installTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.installIfIdle() }
        }
    }

    func check() { check(manual: true) }

    private func check(manual: Bool) {
        guard isOn, let key, !busy else { return }
        if var staged {
            staged.manual = staged.manual || manual
            self.staged = staged
            return
        }
        busy = true
        state = .checking
        Task.detached(priority: .utility) {
            let outcome = await Self.fetch(key: key)
            await MainActor.run { self.finish(outcome, manual: manual) }
        }
    }

    private enum Outcome {
        case upToDate, ready(app: URL, folder: URL, version: String), failed, needsAccess, denied
    }

    private func finish(_ outcome: Outcome, manual: Bool) {
        busy = false
        switch outcome {
        case .upToDate: state = .upToDate
        case .failed: state = .failed
        case .needsAccess: state = .needsAccess
        case .denied: state = .denied
        case let .ready(app, folder, version):
            staged = (app, folder, version, manual)
            state = .ready(version)
            installIfIdle()
        }
    }

    nonisolated private static func fetch(key: Curve25519.Signing.PublicKey) async -> Outcome {
        guard let installed = InstalledGlide.current() else { return .failed }
        let tokens = GitHubToken.candidates(gh: GitHubToken.fromGH, saved: { GitHubToken.saved })
        guard !tokens.isEmpty else { return .needsAccess }
        let session = URLSession(configuration: configuration, delegate: TokenGuard(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var found: (token: GitHubToken, assets: [String: URL])?
        for token in tokens {
            switch await latestAssets(token, session) {
            case let .found(assets): found = (token, assets)
            case .noRelease: return .upToDate
            case .denied: continue
            case .failed: return .failed
            }
            break
        }
        guard let found else { return .denied }
        let token = found.token, assets = found.assets
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glide-update-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let sums = try await small(assets["SHA256SUMS.txt"], token, session)
            let signature = try await small(assets["SHA256SUMS.txt.sig"], token, session)
            let release = try UpdateCheck.release(sums: sums, signature: signature, key: key, installedVersion: installed.version)
            guard let address = assets[release.zip],
                  let request = ReleaseFeed.request(address, token: token, accept: "application/octet-stream")
            else { throw URLError(.fileDoesNotExist) }
            let (download, response) = try await session.download(for: request)
            let zip = folder.appendingPathComponent(release.zip)
            try FileManager.default.moveItem(at: download, to: zip)
            try requireOK(response)
            let app = try UpdateCheck.verifiedApp(zip: zip, release: release, in: folder, installed: installed)
            try? FileManager.default.removeItem(at: zip)
            return .ready(app: app, folder: folder, version: release.version)
        } catch UpdateRejection.notNewer {
            try? FileManager.default.removeItem(at: folder)
            return .upToDate
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return .failed
        }
    }

    nonisolated private static var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 900
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        return c
    }

    private enum Latest {
        case found([String: URL]), noRelease, denied, failed
    }

    /// The newest release's files. Releases the token can read but none published yet is up to date, not denied.
    nonisolated private static func latestAssets(_ token: GitHubToken, _ session: URLSession) async -> Latest {
        guard let latest = ReleaseFeed.latest, let releases = ReleaseFeed.releases,
              let request = ReleaseFeed.request(latest, token: token, accept: "application/vnd.github+json"),
              case let (data, response)? = try? await session.data(for: request)
        else { return .failed }
        switch ReleaseFeed.access(response) {
        case .ok:
            guard data.count <= 1 << 20, let assets = ReleaseFeed.assets(in: data) else { return .failed }
            return .found(assets)
        case .failed: return .failed
        case .denied:
            guard (response as? HTTPURLResponse)?.statusCode == 404 else { return .denied }
            guard let probe = ReleaseFeed.request(releases, token: token, accept: "application/vnd.github+json"),
                  case let (_, repoResponse)? = try? await session.data(for: probe)
            else { return .failed }
            switch ReleaseFeed.access(repoResponse) {
            case .ok: return .noRelease
            case .denied: return .denied
            case .failed: return .failed
            }
        }
    }

    nonisolated private static func small(_ url: URL?, _ token: GitHubToken, _ session: URLSession) async throws -> Data {
        guard let url, let request = ReleaseFeed.request(url, token: token, accept: "application/octet-stream") else {
            throw URLError(.fileDoesNotExist)
        }
        let (data, response) = try await session.data(for: request)
        try requireOK(response)
        guard data.count <= 64 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        return data
    }

    nonisolated private static func requireOK(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https" else {
            throw URLError(.badServerResponse)
        }
    }

    nonisolated static func removeLeftovers(beside parent: URL) {
        let fm = FileManager.default
        for name in ["Glide.app.new", "Glide.app.old"] { try? fm.removeItem(at: parent.appendingPathComponent(name)) }
        let temp = fm.temporaryDirectory
        for name in (try? fm.contentsOfDirectory(atPath: temp.path)) ?? [] where name.hasPrefix("glide-update-") {
            try? fm.removeItem(at: temp.appendingPathComponent(name))
        }
    }

    private var userIdle: Bool {
        let idle = [CGEventType.keyDown, .leftMouseDown, .scrollWheel, .mouseMoved]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
        return idle >= 120
    }

    private func installIfIdle() {
        guard let staged, !busy, Prefs.autoUpdate || staged.manual, isIdle(), userIdle else { return }
        guard prepared else { return prepare(staged.app, version: staged.version) }
        swap()
    }

    /// The slow copy happens beside the app and is checked again there; the swap itself is two renames.
    private func prepare(_ app: URL, version: String) {
        busy = true
        let parent = location.deletingLastPathComponent()
        Task.detached(priority: .utility) {
            let ok = Self.copyBeside(app, parent: parent, version: version)
            await MainActor.run {
                self.busy = false
                guard ok else { return self.giveUp() }
                self.prepared = true
                self.installIfIdle()
            }
        }
    }

    nonisolated private static func copyBeside(_ app: URL, parent: URL, version: String) -> Bool {
        let fm = FileManager.default
        let new = parent.appendingPathComponent("Glide.app.new")
        try? fm.removeItem(at: new)
        try? fm.removeItem(at: parent.appendingPathComponent("Glide.app.old"))
        guard let installed = InstalledGlide.current(),
              UpdateCheck.run("/usr/bin/ditto", [app.path, new.path], within: 300),
              (try? UpdateCheck.check(app: new, version: version, installed: installed)) != nil
        else {
            try? fm.removeItem(at: new)
            return false
        }
        return true
    }

    private func swap() {
        let fm = FileManager.default
        let parent = location.deletingLastPathComponent()
        let new = parent.appendingPathComponent("Glide.app.new"), old = parent.appendingPathComponent("Glide.app.old")
        do {
            try fm.moveItem(at: location, to: old)
        } catch {
            return giveUp()
        }
        do {
            try fm.moveItem(at: new, to: location)
        } catch {
            try? fm.moveItem(at: old, to: location)
            return giveUp()
        }
        relaunch()
    }

    private func giveUp() {
        if let staged { try? FileManager.default.removeItem(at: staged.folder) }
        staged = nil
        prepared = false
        state = .failed
    }

    /// A helper reopens Glide once this copy has quit; two copies at once would make the new one quit straight away.
    private func relaunch() {
        if let staged { try? FileManager.default.removeItem(at: staged.folder) }
        staged = nil
        prepared = false
        Self.reopen(location)
    }

    /// Quits, and has a helper open `app` once this copy is gone.
    static func reopen(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "for _ in $(seq 300); do kill -0 \"$1\" 2>/dev/null || break; sleep 0.1; done; /usr/bin/open \"$2\"",
                       "sh", String(getpid()), app.path]
        guard (try? p.run()) != nil else { return }
        NSApp.terminate(nil)
    }
}
