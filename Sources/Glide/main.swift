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
            let w = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 760, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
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
        let log = ChatLog()
        log.asked("(spoken) open Chrome and search for the weather in Surat")
        log.step("Opening Chrome")
        log.step("Typing the search")
        log.ended(.replied("It's 27° and clear in Surat right now."))
        log.asked("reply to the last email saying I'll join at four")
        log.step("Opening the message")
        let job = ChatLog()
        job.asked("Find 25 leads for our product on LinkedIn and skip anyone already in leads.csv in my Downloads")
        job.step("I read leads.csv: 42 people to skip. Starting with the search for HR heads in Surat.", said: true)
        job.step("Scrolling")
        job.step("12 of 25 found, 4 skipped as already in your list.", said: true)
        job.step("Opening the next page")
        let talking = ChatVoice()
        talking.on = true
        talking.listening = true
        talking.partial = "Only look at companies in Gujarat"
        let long = String(repeating: "**What I need from you**\n1. **Who should I look for?** Give me the job titles, industry and country.\n\n", count: 10)
        let views: [(String, NSSize, AnyView)] = [
            ("pill-dictating", NSSize(width: 92, height: 34), AnyView({ () -> PillView in let m = PillModel(); m.mode = .dictating; m.text = ""; m.busy = false; m.running = true; return PillView(model: m) }())),
            ("pill-dictating-busy", NSSize(width: 92, height: 34), AnyView({ () -> PillView in let m = PillModel(); m.mode = .dictating; m.text = ""; m.busy = true; m.running = true; return PillView(model: m) }())),
            ("pill-dictating-locked", NSSize(width: 270, height: 34), AnyView({ () -> PillView in let m = PillModel(); m.mode = .dictating; m.text = "Press right ⌥ to finish"; m.busy = false; m.running = true; return PillView(model: m) }())),
            ("pill-working", NSSize(width: 500, height: 52), AnyView({ () -> PillView in let m = PillModel(); m.mode = .working; m.text = "Opening the message"; m.running = true; return PillView(model: m) }())),
            ("pill-paused", NSSize(width: 500, height: 52), AnyView({ () -> PillView in let m = PillModel(); m.mode = .paused; m.text = "Paused. Esc again to stop"; m.running = true; return PillView(model: m) }())),
            ("pill-speaking", NSSize(width: 500, height: 52), AnyView({ () -> PillView in let m = PillModel(); m.mode = .speaking; m.text = "You have two meetings this afternoon, the first one starts at three."; m.running = true; return PillView(model: m) }())),

            ("chat-complex", NSSize(width: 380, height: 560), AnyView(ChatView(log: job, send: { _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-voice", NSSize(width: 380, height: 560), AnyView(ChatView(log: job, send: { _ in true }, newConversation: {}, voice: talking))),
            ("card", NSSize(width: 380, height: 552), AnyView(CardView(text: long, textHeight: 520, overflows: true, onClose: {}))),
            ("menu", NSSize(width: 320, height: 360), AnyView(MenuPanel(model: MenuModel(), store: .shared))),
            ("menu-blocked", NSSize(width: 320, height: 450), AnyView(MenuPanel(model: MenuModel(), store: .shared, missing: { Array(Permission.all.suffix(3)) }))),
            ("chat", NSSize(width: 400, height: 560), AnyView(ChatView(log: log, send: { _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-empty", NSSize(width: 400, height: 560), AnyView(ChatView(log: ChatLog(), send: { _ in true }, newConversation: {}, voice: ChatVoice()))),
        ]
        for (name, size, view) in views {
            let host = NSHostingView(rootView: view.frame(maxHeight: .infinity, alignment: .top).background(Color(red: 0.13, green: 0.13, blue: 0.14)).environment(\.colorScheme, .dark))
            let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: .darkAqua)
            w.contentView = host
            w.setContentSize(size)
            w.orderBack(nil)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(arguments[i + 1])/\(name).png"))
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
} else if arguments.contains("--eval-elements") {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
        exit(await runElementsEval() ? 0 : 1)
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
    // Two copies would both listen, both answer and fight over the same files.
    if let id = Bundle.main.bundleIdentifier,
       let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != getpid() }) {
        _ = other.activate()
        exit(0)
    }
    Prefs.pinDefaultsOfExistingInstall()
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
