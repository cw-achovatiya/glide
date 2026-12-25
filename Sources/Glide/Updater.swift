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

/// Why a check or an install ended without a new version, in the words the user reads.
enum UpdateFailure: Equatable {
    case noAnswer, notChecked, noRoom, notReplaced

    init(_ error: Error) {
        let ns = error as NSError
        let causes = [ns] + ns.underlyingErrors.map { $0 as NSError }
        let full = causes.contains {
            ($0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC)) || ($0.domain == NSCocoaErrorDomain && $0.code == NSFileWriteOutOfSpaceError)
                || ($0.domain == NSURLErrorDomain && $0.code == NSURLErrorCannotCreateFile)
        }
        self = full ? .noRoom : error is UpdateRejection ? .notChecked : .noAnswer
    }

    var message: String {
        switch self {
        case .noAnswer: return "Couldn't reach GitHub, where new versions come from. Check your internet connection, then try again."
        case .notChecked: return "The new version didn't pass Glide's safety check, so it was not installed. Try again tomorrow."
        case .noRoom: return "There isn't enough free space on this Mac for the new version. Free up 1 GB, then try again."
        case .notReplaced: return "Couldn't put the new version in place, so Glide stays on this one. Check that this Mac has free space, then try again."
        }
    }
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

    static func isVersion(_ text: String) -> Bool { numbers(text) != nil }

    /// A new first number may change how Glide works, so it is installed only once the user agrees.
    static func isMajorJump(_ candidate: String, from installed: String) -> Bool {
        guard let a = numbers(candidate)?.first, let b = numbers(installed)?.first else { return true }
        return a > b
    }

    /// At most one automatic check per 6 hours; `jitter` keeps every copy from asking GitHub at the same moment.
    static func isDue(last: Date?, now: Date, jitter: TimeInterval) -> Bool {
        guard let last, last <= now else { return true }
        return now.timeIntervalSince(last) >= 6 * 3600 + jitter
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

    /// `newer: false` is only for going back to the copy an update replaced.
    static func check(app: URL, version: String, installed: InstalledGlide, newer: Bool = true) throws {
        let values = try? app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true, values?.isSymbolicLink == false,
              let data = UpdateFiles.readSmall(app.appendingPathComponent("Contents/Info.plist").path, limit: 1 << 20),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw UpdateRejection.contents }
        guard info["CFBundleIdentifier"] as? String == installed.identifier else { throw UpdateRejection.identifier }
        guard info["GlideSource"] == nil else { throw UpdateRejection.developerBuild }
        guard info["CFBundleShortVersionString"] as? String == version else { throw UpdateRejection.version }
        guard !newer || isNewer(version, than: installed.version) else { throw UpdateRejection.notNewer }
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

/// Rules a policy file sets for updates. The Mac-wide file in /Library wins over the user's own.
struct UpdatePolicy: Equatable, Sendable {
    var autoUpdate = true
    var pin: String?
    var file: String?
    /// The file is there but unusable. It was put there to restrict updates, so nothing installs, not even by hand.
    var broken = false

    static let paths = ["/Library/Application Support/Glide/policy.json",
                        NSHomeDirectory() + "/Library/Application Support/Glide/policy.json"]

    /// Anything at a policy path other than nothing at all decides, including a symlink or a file that cannot be read.
    static func read(paths: [String] = paths) -> UpdatePolicy {
        for path in paths {
            var info = stat()
            if lstat(path, &info) != 0, errno == ENOENT { continue }
            guard let data = UpdateFiles.readSmall(path, limit: 64 * 1024), var policy = parse(data) else {
                return UpdatePolicy(autoUpdate: false, pin: nil, file: path, broken: true)
            }
            policy.file = path
            return policy
        }
        return UpdatePolicy()
    }

    /// Only the two known keys, with their exact JSON types, so a typo or `"autoUpdate": 0` fails closed.
    static func parse(_ data: Data) -> UpdatePolicy? {
        struct File: Decodable {
            let autoUpdate: Bool?
            let pin: String?
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys).isSubset(of: ["autoUpdate", "pin"]),
              let file = try? JSONDecoder().decode(File.self, from: data)
        else { return nil }
        if let pin = file.pin, !UpdateCheck.isVersion(pin) { return nil }
        return UpdatePolicy(autoUpdate: file.autoUpdate ?? true, pin: file.pin)
    }

    func allows(_ version: String) -> Bool {
        guard !broken else { return false }
        guard let pin else { return true }
        return !UpdateCheck.isNewer(pin, than: version) && !UpdateCheck.isNewer(version, than: pin)
    }

    /// Checked again right before the swap, since the policy may have changed after the download.
    func permits(_ version: String, manual: Bool) -> Bool {
        allows(version) && (manual || autoUpdate)
    }
}

/// Written before a swap. The new copy deletes it after running 60 seconds or quitting normally,
/// so finding it on a later launch of that version means the version did not start properly.
struct PendingUpdate: Codable, Equatable {
    let from: String
    let to: String
    var launches: Int
}

enum LaunchCheck: Equatable {
    case none, watch(PendingUpdate), rollBack(PendingUpdate)
}

/// The update marker and the one previous copy, in ~/Library/Application Support/Glide.
enum UpdateFiles {
    static let support = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Glide")

    /// Only ever back to an older version than the one running, so a changed marker cannot pick another one.
    static func launchCheck(_ pending: PendingUpdate?, running: String) -> LaunchCheck {
        guard let pending, pending.to == running, UpdateCheck.isNewer(running, than: pending.from) else { return .none }
        return pending.launches <= 1 ? .watch(pending) : .rollBack(pending)
    }

    /// Reads a regular file of at most `limit` bytes. A symlink, a pipe or anything bigger gives nil, without waiting.
    static func readSmall(_ path: String, limit: Int) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= limit else { return nil }
        var data = Data(count: limit + 1)
        let count = data.withUnsafeMutableBytes { read(fd, $0.baseAddress, limit + 1) }
        guard count >= 0, count <= limit else { return nil }
        return data.prefix(count)
    }

    /// Runs first thing at launch, so a version that crashes before the updater starts is still counted.
    /// One small local file, read and written once before the app runs.
    static func countLaunch(running: String, in support: URL = support) {
        guard var pending = readPending(in: support), pending.to == running else { return }
        pending.launches += 1
        writePending(pending, in: support)
    }

    static func readPending(in support: URL = support) -> PendingUpdate? {
        guard let data = readSmall(support.appendingPathComponent("update-pending").path, limit: 4096) else { return nil }
        return try? JSONDecoder().decode(PendingUpdate.self, from: data)
    }

    /// False when the marker could not be written or removed; an update without its marker is not installed.
    @discardableResult
    static func writePending(_ pending: PendingUpdate?, in support: URL = support) -> Bool {
        let fm = FileManager.default
        let file = support.appendingPathComponent("update-pending")
        guard let pending else {
            do {
                try fm.removeItem(at: file)
            } catch CocoaError.fileNoSuchFile {
            } catch {
                return false
            }
            return true
        }
        guard let data = try? JSONEncoder().encode(pending) else { return false }
        do {
            try fm.createDirectory(at: support, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func previous(_ version: String, in support: URL = support) -> URL? {
        guard UpdateCheck.isVersion(version) else { return nil }
        return support.appendingPathComponent("previous/Glide-\(version).app")
    }

    /// Keeps the copy an update replaced as the only previous version. The new copy goes in beside the old one first,
    /// so a failed move still leaves the earlier backup. A copy newer than the running one is a release that was
    /// rolled back, so it goes.
    static func keepPrevious(_ old: URL, running: String, identifier: String, in support: URL = support,
                             move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) {
        let fm = FileManager.default
        guard (try? old.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map({ $0.isDirectory == true && $0.isSymbolicLink != true }) == true
        else {
            try? fm.removeItem(at: old)
            return
        }
        defer { try? fm.removeItem(at: old) }
        guard let data = readSmall(old.appendingPathComponent("Contents/Info.plist").path, limit: 1 << 20),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == identifier,
              let version = info["CFBundleShortVersionString"] as? String,
              UpdateCheck.isNewer(running, than: version), let target = previous(version, in: support)
        else { return }
        let folder = support.appendingPathComponent("previous"), staging = support.appendingPathComponent("previous.staging")
        try? fm.removeItem(at: staging)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try move(old, staging.appendingPathComponent(target.lastPathComponent))
        } catch {
            try? fm.removeItem(at: staging)
            return
        }
        try? fm.removeItem(at: folder)
        try? fm.moveItem(at: staging, to: folder)
    }
}

/// ~/Library/Logs/Glide/update.log: what each check and install did, never a token. Trimmed to 1 MB.
enum UpdateLog {
    static let file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/Glide/update.log")
    static let limit = 1 << 20
    private static let queue = DispatchQueue(label: "glide.update-log", qos: .utility)

    static func write(_ line: String) { queue.async { append(line, to: file) } }

    static func append(_ line: String, to file: URL, limit: Int = limit) {
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let entry = String(line.replacingOccurrences(of: "\n", with: " ").prefix(1000))
        let text = Data((ISO8601DateFormatter().string(from: Date()) + " " + entry + "\n").utf8)
        if let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int, size + text.count > limit,
           let reader = try? FileHandle(forReadingFrom: file) {
            let keep = limit / 2
            try? reader.seek(toOffset: UInt64(max(0, size - keep)))
            let tail = (try? reader.read(upToCount: keep)) ?? Data()
            try? reader.close()
            let start = tail.firstIndex(of: UInt8(ascii: "\n")).map { tail.index(after: $0) } ?? tail.startIndex
            try? Data(tail[start...]).write(to: file, options: .atomic)
        }
        guard let handle = try? FileHandle(forWritingTo: file) else {
            try? text.write(to: file)
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: text)
    }
}

/// Releases live in the public repository. The API is asked first, anonymously; a token is optional and only raises its
/// rate limit. When the API is rate limited, the files come from the release page's fixed download links instead.
enum ReleaseFeed {
    static let releases = URL(string: "https://api.github.com/repos/cw-achovatiya/glide/releases?per_page=1")
    static let latest = URL(string: "https://api.github.com/repos/cw-achovatiya/glide/releases/latest")
    static let sums = "SHA256SUMS.txt", signature = "SHA256SUMS.txt.sig"

    /// The latest release's file by name, without the API. Names are checked before they get here, so none holds a "/".
    static func download(_ name: String) -> URL? {
        URL(string: "https://github.com/cw-achovatiya/glide/releases/latest/download/\(name)")
    }

    /// GitHub serves release files from the first two and redirects downloads to the last two.
    static let hosts: Set<String> = ["api.github.com", "github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]

    enum Access: Equatable {
        case ok, denied, limited, failed
    }

    static func isAPI(_ url: URL?) -> Bool {
        isAllowed(url) && url?.host == "api.github.com"
    }

    static func isAllowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.port == nil, url.user == nil, let host = url.host else { return false }
        return hosts.contains(host)
    }

    /// Only hosts on the list get a request, and a token goes only to the API host.
    static func request(_ url: URL, token: GitHubToken?, accept: String) -> URLRequest? {
        guard isAllowed(url), token == nil || isAPI(url) else { return nil }
        var request = URLRequest(url: url)
        if let token { request.setValue("Bearer \(token.value)", forHTTPHeaderField: "Authorization") }
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if isAPI(url) { request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version") }
        return request
    }

    /// A download answers with a redirect to a storage host, which must be on the list and never sees the token.
    static func redirected(_ request: URLRequest) -> URLRequest? {
        guard isAllowed(request.url) else { return nil }
        guard !isAPI(request.url) else { return request }
        var stripped = request
        stripped.setValue(nil, forHTTPHeaderField: "Authorization")
        return stripped
    }

    /// 404 is what GitHub answers for a repository it does not show, or a bad token's 401.
    static func access(_ response: URLResponse) -> Access {
        guard let http = response as? HTTPURLResponse, isAllowed(http.url) else { return .failed }
        switch http.statusCode {
        case 200: return .ok
        case 401, 404: return .denied
        case 429: return .limited
        case 403:
            let limited = http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" || http.value(forHTTPHeaderField: "Retry-After") != nil
            return limited ? .limited : .denied
        default: return .failed
        }
    }

    /// The release's files by name, each with its download link. Links off the host list are dropped.
    static func assets(in json: Data) -> [String: URL]? {
        struct Release: Decodable {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: URL
            }
            let assets: [Asset]
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: json) else { return nil }
        let files = release.assets.filter { isAllowed($0.browser_download_url) }.map { ($0.name, $0.browser_download_url) }
        return Dictionary(files, uniquingKeysWith: { first, _ in first })
    }

    /// The release's title and text, shown as plain text only, cut to 4,000 characters.
    static func notes(in json: Data) -> String? {
        struct Release: Decodable {
            let name: String?
            let body: String?
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: json) else { return nil }
        let text = [release.name, release.body].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        return text.isEmpty ? nil : String(text.prefix(4000))
    }
}

/// Reads one response in chunks, at most `limit` bytes, into memory or onto disk, so a broken or hostile server cannot
/// fill memory or the disk. Each read has its own session, whose delegate also strips the token from every redirect
/// that leaves the API host and stops any redirect off the host list. Callbacks run on the session's serial queue.
final class CappedRead: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private let handle: FileHandle?
    private var data = Data()
    private var total = 0
    private var failure: Error?
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?

    private init(limit: Int, handle: FileHandle?) {
        self.limit = limit
        self.handle = handle
    }

    static func run(_ request: URLRequest, configuration: URLSessionConfiguration, limit: Int, to file: URL? = nil) async throws
        -> (Data, URLResponse) {
        var handle: FileHandle?
        if let file {
            guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw URLError(.cannotCreateFile)
            }
            handle = try FileHandle(forWritingTo: file)
        }
        defer { try? handle?.close() }
        let reader = CappedRead(limit: limit, handle: handle)
        let session = URLSession(configuration: configuration, delegate: reader, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            reader.continuation = continuation
            session.dataTask(with: request).resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard response.expectedContentLength <= Int64(limit) else {
            failure = URLError(.dataLengthExceedsMaximum)
            return completionHandler(.cancel)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard failure == nil else { return }
        total += chunk.count
        guard total <= limit else {
            failure = URLError(.dataLengthExceedsMaximum)
            return dataTask.cancel()
        }
        guard let handle else { return data.append(chunk) }
        do {
            try handle.write(contentsOf: chunk)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(ReleaseFeed.redirected(request))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let waiting = continuation
        continuation = nil
        if let failure = failure ?? error {
            waiting?.resume(throwing: failure)
        } else if let response = task.response {
            waiting?.resume(returning: (data, response))
        } else {
            waiting?.resume(throwing: URLError(.badServerResponse))
        }
    }
}

/// Keeps Glide current without the user doing anything: checks at most once every 6 hours while Glide is idle, and
/// swaps in a verified release only while Glide is idle, then reopens. The replaced copy is kept, and put back if the
/// new one does not start properly. Off without an update key, for developer builds, and when Glide runs from a place
/// it cannot replace itself in. Checks need no GitHub account.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case waiting, checking, upToDate, ready(String), confirm(String), failed
    }

    @Published private(set) var state = State.waiting
    /// What to say while `state` is `failed`.
    @Published private(set) var failure = UpdateFailure.noAnswer
    @Published private(set) var policy = UpdatePolicy()
    @Published private(set) var lastChecked: Date?
    /// What the running version's release said, kept from the update that installed it.
    let releaseNotes: String?
    let isOn: Bool
    private let key: Curve25519.Signing.PublicKey?
    private let location: URL
    private let running: String
    /// `now`: the user pressed Install, so it does not wait until they are away.
    private var staged: (app: URL, folder: URL, version: String, manual: Bool, now: Bool)?
    private var prepared = false
    private var busy = false
    private var watching = false
    private var isIdle: () -> Bool = { false }
    private var isFree: () -> Bool = { false }
    private var checkTimer: Timer?
    private var installTimer: Timer?
    private var healthTimer: Timer?
    private var quitObserver: NSObjectProtocol?
    private let jitter = TimeInterval.random(in: 0...1800)
    private let defaults = UserDefaults.standard

    init(info: [String: Any] = Bundle.main.infoDictionary ?? [:], location: URL = Bundle.main.bundleURL) {
        self.location = location
        running = info["CFBundleShortVersionString"] as? String ?? ""
        key = Self.key(info: info, location: location)
        isOn = key != nil
        let notes = UserDefaults.standard.dictionary(forKey: "updateReleaseNotes")
        let text = notes?["version"] as? String == running ? notes?["text"] as? String : nil
        releaseNotes = text?.isEmpty == false ? text : nil
        lastChecked = UserDefaults.standard.object(forKey: "updateLastChecked") as? Date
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

    /// `isFree`: no task, question, dictation or chat draft would be lost, even if the user is looking at Glide.
    func start(isIdle: @escaping () -> Bool, isFree: (() -> Bool)? = nil) {
        guard isOn else { return }
        self.isIdle = isIdle
        self.isFree = isFree ?? isIdle
        let parent = location.deletingLastPathComponent(), running = running
        let identifier = Bundle.main.bundleIdentifier ?? "dev.glide.app"
        busy = true
        Task.detached(priority: .utility) {
            Self.removeLeftovers(beside: parent, running: running, identifier: identifier)
            let policy = UpdatePolicy.read()
            let launch = UpdateFiles.launchCheck(UpdateFiles.readPending(), running: running)
            if launch == .none { UpdateFiles.writePending(nil) }
            await MainActor.run {
                self.policy = policy
                self.busy = false
                switch launch {
                case .none: self.checkIfDue()
                case .watch: self.watchLaunch()
                case let .rollBack(pending): self.rollBack(pending)
                }
            }
        }
        checkTimer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        installTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.installIfIdle() }
        }
    }

    /// Looks for a new version, or installs the one that is ready.
    func check() { check(manual: true) }

    private func checkIfDue() {
        let last = defaults.object(forKey: "updateLastAutomaticCheck") as? Date
        guard Prefs.autoUpdate, policy.autoUpdate, !busy, !watching, staged == nil, isIdle(),
              UpdateCheck.isDue(last: last, now: Date(), jitter: jitter)
        else { return }
        defaults.set(Date(), forKey: "updateLastAutomaticCheck")
        check(manual: false)
    }

    private func check(manual: Bool) {
        guard isOn, let key, !busy else { return }
        if var staged {
            guard manual else { return }
            staged.manual = true
            staged.now = true
            self.staged = staged
            state = .ready(staged.version)
            return installIfIdle()
        }
        busy = true
        state = .checking
        let skip = manual ? nil : defaults.string(forKey: "updateSkipVersion")
        Task.detached(priority: .utility) {
            let policy = UpdatePolicy.read()
            let outcome: Outcome
            if let installed = InstalledGlide.current() {
                outcome = await Self.fetch(key: key, installed: installed, policy: policy, skip: skip)
            } else {
                outcome = .failed(.notReplaced)
            }
            await MainActor.run {
                self.policy = policy
                self.finish(outcome, manual: manual)
            }
        }
    }

    enum Outcome: Equatable {
        case upToDate, ready(app: URL, folder: URL, version: String, notes: String?), failed(UpdateFailure)
    }

    private func finish(_ outcome: Outcome, manual: Bool) {
        busy = false
        lastChecked = Date()
        defaults.set(lastChecked, forKey: "updateLastChecked")
        switch outcome {
        case .upToDate:
            state = .upToDate
            UpdateLog.write("Checked: \(running) is the newest version.")
        case let .failed(why):
            failure = why
            state = .failed
            UpdateLog.write("Checked: \(why.message)")
        case let .ready(app, folder, version, notes):
            staged = (app, folder, version, manual, false)
            defaults.set(["version": version, "text": notes ?? ""], forKey: "updateReleaseNotes")
            let waits = !manual && UpdateCheck.isMajorJump(version, from: running)
            state = waits ? .confirm(version) : .ready(version)
            UpdateLog.write("Version \(version) downloaded and verified\(waits ? "; waiting for the user to agree to a major update" : "").")
            installIfIdle()
        }
    }

    /// The new copy counts as started once it has run 60 seconds, or quit normally before that.
    private func watchLaunch() {
        watching = true
        healthTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.launchWentWell() }
        }
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.launchWentWell() }
        }
    }

    /// Removing one small local file; on quit there is no time to hand it to another thread.
    private func launchWentWell() {
        guard watching else { return }
        watching = false
        UpdateFiles.writePending(nil)
        UpdateLog.write("Version \(running) started properly.")
    }

    /// The version an update installed did not start properly last time: put the replaced copy back and skip it.
    /// The marker stays until the older copy runs, which clears it, so a failed attempt is tried again next launch.
    private func rollBack(_ pending: PendingUpdate) {
        busy = true
        let parent = location.deletingLastPathComponent()
        defaults.set(pending.to, forKey: "updateSkipVersion")
        Task.detached(priority: .utility) {
            let ok = Self.copyPrevious(pending.from, parent: parent)
            UpdateLog.write(ok ? "Version \(pending.to) did not start properly; going back to \(pending.from)."
                : "Version \(pending.to) did not start properly, and no usable copy of \(pending.from) was kept.")
            await MainActor.run {
                self.busy = false
                ok ? self.swap() : self.checkIfDue()
            }
        }
    }

    nonisolated private static func copyPrevious(_ version: String, parent: URL) -> Bool {
        let fm = FileManager.default
        let new = parent.appendingPathComponent("Glide.app.new")
        try? fm.removeItem(at: new)
        guard let installed = InstalledGlide.current(), let previous = UpdateFiles.previous(version),
              UpdateCheck.run("/usr/bin/ditto", [previous.path, new.path], within: 300),
              (try? UpdateCheck.check(app: new, version: version, installed: installed, newer: false)) != nil
        else {
            try? fm.removeItem(at: new)
            return false
        }
        return true
    }

    /// Downloads are capped so a broken or hostile server cannot fill memory or the disk.
    nonisolated static let smallLimit = 64 * 1024, apiLimit = 1 << 20, zipLimit = 400 * 1024 * 1024

    /// `tokens` is only asked when the anonymous check is refused or rate limited, so `gh` does not run on every check.
    /// A release the policy does not allow, or the one `skip` names, counts as up to date and is not downloaded.
    nonisolated static func fetch(key: Curve25519.Signing.PublicKey, installed: InstalledGlide,
                                  policy: UpdatePolicy = UpdatePolicy(), skip: String? = nil,
                                  configuration: URLSessionConfiguration = configuration,
                                  tokens: () -> [GitHubToken] = { GitHubToken.candidates(gh: GitHubToken.fromGH, saved: { GitHubToken.saved }) })
        async -> Outcome {
        let session = configuration
        let link: (String) -> URL?
        var notes: String?
        switch await latestRelease(session, tokens: tokens) {
        case let .found(assets, text):
            link = { assets[$0] }
            notes = text
        case .limited: link = ReleaseFeed.download
        case .noRelease: return .upToDate
        case .denied, .failed: return .failed(.noAnswer)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glide-update-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let sums = try await receive(link(ReleaseFeed.sums), session, limit: smallLimit)
            let signature = try await receive(link(ReleaseFeed.signature), session, limit: smallLimit)
            let release = try UpdateCheck.release(sums: sums, signature: signature, key: key, installedVersion: installed.version)
            guard policy.allows(release.version), release.version != skip else { throw UpdateRejection.notNewer }
            let zip = folder.appendingPathComponent(release.zip)
            _ = try await receive(link(release.zip), session, limit: zipLimit, to: zip)
            let app = try UpdateCheck.verifiedApp(zip: zip, release: release, in: folder, installed: installed)
            try? FileManager.default.removeItem(at: zip)
            return .ready(app: app, folder: folder, version: release.version, notes: notes)
        } catch UpdateRejection.notNewer {
            try? FileManager.default.removeItem(at: folder)
            return .upToDate
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return .failed(UpdateFailure(error))
        }
    }

    nonisolated static var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        // GitHub is very slow on some networks; a download that stalls ends after the 30 seconds above.
        c.timeoutIntervalForResource = 3600
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        return c
    }

    enum Latest: Equatable {
        case found([String: URL], notes: String?), noRelease, denied, limited, failed
    }

    /// Anonymous first, then each token. Rate limited on every try means the fixed download links, not a failure.
    nonisolated static func latestRelease(_ session: URLSessionConfiguration, tokens: () -> [GitHubToken]) async -> Latest {
        let anonymous = await latestAssets(nil, session)
        guard anonymous == .limited || anonymous == .denied else { return anonymous }
        var limited = anonymous == .limited
        for token in tokens() {
            switch await latestAssets(token, session) {
            case .limited: limited = true
            case .denied, .failed: continue
            case let answer: return answer
            }
        }
        return limited ? .limited : .denied
    }

    /// The newest release's files. A repository with no release published yet is up to date, not denied.
    nonisolated private static func latestAssets(_ token: GitHubToken?, _ session: URLSessionConfiguration) async -> Latest {
        guard let latest = ReleaseFeed.latest, let releases = ReleaseFeed.releases,
              let request = ReleaseFeed.request(latest, token: token, accept: "application/vnd.github+json"),
              case let (data, response)? = try? await CappedRead.run(request, configuration: session, limit: apiLimit)
        else { return .failed }
        switch ReleaseFeed.access(response) {
        case .ok:
            guard let assets = ReleaseFeed.assets(in: data) else { return .failed }
            return .found(assets, notes: ReleaseFeed.notes(in: data))
        case .failed: return .failed
        case .limited: return .limited
        case .denied:
            guard (response as? HTTPURLResponse)?.statusCode == 404 else { return .denied }
            guard let probe = ReleaseFeed.request(releases, token: token, accept: "application/vnd.github+json"),
                  case let (_, repoResponse)? = try? await CappedRead.run(probe, configuration: session, limit: apiLimit)
            else { return .failed }
            switch ReleaseFeed.access(repoResponse) {
            case .ok: return .noRelease
            case .denied: return .denied
            case .limited: return .limited
            case .failed: return .failed
            }
        }
    }

    /// Reads at most `limit` bytes, into memory or, with `file`, onto disk. Release files never carry a token.
    @discardableResult
    nonisolated static func receive(_ url: URL?, _ session: URLSessionConfiguration, limit: Int, to file: URL? = nil) async throws -> Data {
        guard let url, let request = ReleaseFeed.request(url, token: nil, accept: "application/octet-stream") else {
            throw URLError(.fileDoesNotExist)
        }
        let (data, response) = try await CappedRead.run(request, configuration: session, limit: limit, to: file)
        try requireOK(response)
        return data
    }

    nonisolated private static func requireOK(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, ReleaseFeed.isAllowed(http.url) else {
            throw URLError(.badServerResponse)
        }
    }

    nonisolated static func removeLeftovers(beside parent: URL, running: String, identifier: String) {
        let fm = FileManager.default
        try? fm.removeItem(at: parent.appendingPathComponent("Glide.app.new"))
        UpdateFiles.keepPrevious(parent.appendingPathComponent("Glide.app.old"), running: running, identifier: identifier)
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

    /// A version still on its 60-second trial never replaces anything: its replaced copy is the only known-good one.
    nonisolated static func mayInstall(manual: Bool, automatic: Bool, idle: Bool, major: Bool, watching: Bool) -> Bool {
        !watching && idle && (automatic || manual) && (manual || !major)
    }

    /// Someone who pressed Install waits only for work that a restart would lose.
    nonisolated static func quietEnough(now: Bool, free: Bool, idle: Bool, userIdle: Bool) -> Bool {
        now ? free : idle && userIdle
    }

    private func installIfIdle() {
        guard let staged, !busy,
              Self.mayInstall(manual: staged.manual, automatic: Prefs.autoUpdate && policy.autoUpdate,
                              idle: Self.quietEnough(now: staged.now, free: isFree(), idle: isIdle(), userIdle: userIdle),
                              major: UpdateCheck.isMajorJump(staged.version, from: running), watching: watching)
        else { return }
        guard prepared else { return prepare(staged.app, version: staged.version, manual: staged.manual) }
        swap()
    }

    /// The slow copy happens beside the app and is checked again there; the swap itself is one atomic exchange.
    private func prepare(_ app: URL, version: String, manual: Bool) {
        busy = true
        let parent = location.deletingLastPathComponent()
        Task.detached(priority: .utility) {
            let ok = Self.copyBeside(app, parent: parent, version: version, manual: manual)
            await MainActor.run {
                self.busy = false
                guard ok else { return self.giveUp() }
                self.prepared = true
                self.installIfIdle()
            }
        }
    }

    /// Also re-reads the policy, which may have changed since the download, and writes the marker the rollback needs.
    nonisolated private static func copyBeside(_ app: URL, parent: URL, version: String, manual: Bool) -> Bool {
        let fm = FileManager.default
        let new = parent.appendingPathComponent("Glide.app.new")
        try? fm.removeItem(at: new)
        try? fm.removeItem(at: parent.appendingPathComponent("Glide.app.old"))
        guard UpdatePolicy.read().permits(version, manual: manual), let installed = InstalledGlide.current(),
              UpdateCheck.run("/usr/bin/ditto", [app.path, new.path], within: 300),
              (try? UpdateCheck.check(app: new, version: version, installed: installed)) != nil,
              UpdateFiles.writePending(PendingUpdate(from: installed.version, to: version, launches: 0))
        else {
            try? fm.removeItem(at: new)
            return false
        }
        return true
    }

    /// Exchanges `new` and `location` in one step, so an app is at `location` at every moment; the replaced copy
    /// ends up at `old`. Falls back to two renames where the volume cannot exchange.
    nonisolated static func exchange(_ new: URL, into location: URL, keeping old: URL) -> Bool {
        if renamex_np(new.path, location.path, UInt32(RENAME_SWAP)) == 0 {
            // The new copy is in place either way; only keeping the replaced one depends on this rename.
            _ = rename(new.path, old.path)
            return true
        }
        let fm = FileManager.default
        guard (try? fm.moveItem(at: location, to: old)) != nil else { return false }
        guard (try? fm.moveItem(at: new, to: location)) != nil else {
            try? fm.moveItem(at: old, to: location)
            return false
        }
        return true
    }

    private func swap() {
        busy = true
        let location = location, running = running
        let parent = location.deletingLastPathComponent()
        let new = parent.appendingPathComponent("Glide.app.new"), old = parent.appendingPathComponent("Glide.app.old")
        Task.detached(priority: .userInitiated) {
            let ok = Self.exchange(new, into: location, keeping: old)
            UpdateLog.write(ok ? "Replaced \(running) with the new copy; reopening." : "Could not replace \(running); staying on it.")
            await MainActor.run {
                self.busy = false
                ok ? self.relaunch() : self.giveUp()
            }
        }
    }

    private func giveUp() {
        if let folder = staged?.folder { Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) } }
        staged = nil
        prepared = false
        failure = .notReplaced
        state = .failed
    }

    /// A helper reopens Glide once this copy has quit; two copies at once would make the new one quit straight away.
    /// The download folder is left for the next launch's cleanup, since this copy quits now.
    private func relaunch() {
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
        guard (try? p.run()) != nil else {
            // Not on the main queue: an alert there would hold up everything else that waits for it.
            return RunLoop.main.perform {
                MainActor.assumeIsolated {
                    let alert = NSAlert()
                    alert.messageText = "Glide couldn't reopen itself"
                    alert.informativeText = "Quit Glide, then open it again from your Applications folder."
                    alert.addButton(withTitle: "Quit Glide")
                    alert.addButton(withTitle: "Not now")
                    if alert.runModal() == .alertFirstButtonReturn { NSApp.terminate(nil) }
                }
            }
        }
        NSApp.terminate(nil)
    }
}
