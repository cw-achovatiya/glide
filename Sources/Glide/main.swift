import AppKit
import SwiftUI

// A write to a claude process that just exited must fail, not kill Glide.
signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
let arguments = CommandLine.arguments

if let i = arguments.firstIndex(of: "--shot") {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
        for tab in SettingsTab.allCases {
            let m = SettingsModel()
            m.tab = tab
            let host = NSHostingView(rootView: SettingsView(model: m).background(Color(red: 0.13, green: 0.13, blue: 0.14)).environment(\.colorScheme, .dark))
            let w = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 700, height: 470), styleMask: [.borderless], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = .windowBackgroundColor
            w.contentView = host
            w.orderBack(nil)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(arguments[i + 1])/settings-\(tab.rawValue).png"))
            }
            w.orderOut(nil)
        }
        exit(0)
    }
    app.run()
} else if arguments.contains("--eval-windows") {
    Task { @MainActor in
        exit(await runWindowEval() ? 0 : 1)
    }
    app.run()
} else if arguments.contains("--eval-guards") {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
        exit(await runGuardEval() ? 0 : 1)
    }
    app.run()
} else if arguments.contains("--eval-memory") {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
        exit(await runMemoryEval() ? 0 : 1)
    }
    app.run()
} else if arguments.contains("--eval-gate") {
    app.setActivationPolicy(.prohibited)
    Task {
        exit(await runGateEval(provider: arguments.last.flatMap(Provider.init)) ? 0 : 1)
    }
    app.run()
} else if let i = arguments.firstIndex(of: "--eval") {
    app.setActivationPolicy(.prohibited)
    let rest = Array(arguments[(i + 1)...])
    Task { @MainActor in
        let ok = await runEval(model: rest.first ?? "opus", filter: rest.count > 1 ? rest[1] : nil)
        exit(ok ? 0 : 1)
    }
    app.run()
} else if let i = arguments.firstIndex(of: "--eval-speech"), arguments.count > i + 1 {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
        exit(await runSpeechEval(folder: URL(fileURLWithPath: arguments[i + 1])) ? 0 : 1)
    }
    app.run()
} else if let i = arguments.firstIndex(of: "--hear"), arguments.count > i + 1 {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
        do { print("heard: \(try await Voice().hear(URL(fileURLWithPath: arguments[i + 1])))") }
        catch { print("error: \(error.localizedDescription)") }
        exit(0)
    }
    app.run()
} else if let i = arguments.firstIndex(of: "--hear-stream"), arguments.count > i + 1 {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
        let listener = Listener()
        listener.onUtterance = { print("utterance: \($0)") }
        do { try await listener.hear(URL(fileURLWithPath: arguments[i + 1])) }
        catch { print("error: \(error.localizedDescription)") }
        exit(0)
    }
    app.run()
} else {
    Prefs.pinDefaultsOfExistingInstall()
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
