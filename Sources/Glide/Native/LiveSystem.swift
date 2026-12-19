import AppKit
import CoreGraphics
import Foundation

/// The real Mac behind `NativeExecutor`.
final class LiveSystem: NativeSystem {
    private let desktop: Desktop

    init(desktop: Desktop) { self.desktop = desktop }

    // The desktop's open refuses anything that would run a program and brings the app to the front.
    func open(_ target: String) async throws {
        try await desktop.perform(.open(target, app: nil))
    }

    func openURL(_ url: URL) async -> Bool {
        guard !NeverTouch.blocks(appAt: NSWorkspace.shared.urlForApplication(toOpen: url)) else { return false }
        return await MainActor.run { NSWorkspace.shared.open(url) }
    }

    func frontmostBundleID() async -> String? {
        await MainActor.run { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    }

    func fileExists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    func run(_ tool: String, _ arguments: [String], timeout: Double) async -> String? {
        await Task.detached { () -> String? in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = arguments
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil, let data = Providers.output(of: p, out, within: timeout), p.terminationStatus == 0 else { return nil }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }

    func press(_ combo: String, layoutAware: Bool) async throws {
        if let why = NeverTouch.screenshotRefusal(combo) { throw GlideError(why) }
        let (code, flags) = try Keys.parse(combo, layout: layoutAware ? KeyboardLayout.current : nil)
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func spotlight(_ words: [String], limit: Int, within seconds: Double) async -> [String] {
        await withCheckedContinuation { (done: CheckedContinuation<[String], Never>) in
            // NSMetadataQuery delivers on the run loop it started on.
            DispatchQueue.main.async {
                let query = NSMetadataQuery()
                query.searchScopes = [NSMetadataQueryUserHomeScope]
                query.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: words.map {
                    NSPredicate(format: "%K CONTAINS[cd] %@ OR %K CONTAINS[cd] %@", NSMetadataItemDisplayNameKey, $0, NSMetadataItemFSNameKey, $0)
                })
                query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
                var observer: NSObjectProtocol?
                var finished = false
                let finish = {
                    guard !finished else { return }
                    finished = true
                    query.disableUpdates()
                    query.stop()
                    if let observer { NotificationCenter.default.removeObserver(observer) }
                    var paths: [String] = []
                    for i in 0..<query.resultCount where paths.count < limit {
                        guard let path = (query.result(at: i) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String,
                              !path.contains("/Library/"), !path.contains("/.")
                        else { continue }
                        paths.append(path)
                    }
                    done.resume(returning: paths)
                }
                observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main) { _ in finish() }
                // Whatever has been gathered by then is the answer.
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { finish() }
                if !query.start() { finish() }
            }
        }
    }
}
