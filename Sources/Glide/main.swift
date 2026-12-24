import AppKit
import SwiftUI

// A write to a claude process that just exited must fail, not kill Glide.
signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
let arguments = CommandLine.arguments

if let i = arguments.firstIndex(of: "--shot") {
    guard i + 1 < arguments.count else {
        FileHandle.standardError.write(Data("usage: Glide --shot <folder>\n".utf8))
        exit(2)
    }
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
        log.asked("(spoken) open Chrome and search for the weather in Springfield")
        log.step("Opening Chrome")
        log.step("Typing the search")
        log.ended(.replied("It's 27° and clear in Springfield right now."))
        log.asked("reply to the last email saying I'll join at four")
        log.step("Opening the message")
        let job = ChatLog()
        job.asked("Find 25 leads for our product on LinkedIn and skip anyone already in leads.csv in my Downloads")
        job.step("I read leads.csv: 42 people to skip. Starting with the search for HR heads in Springfield.", said: true)
        job.step("Scrolling")
        job.step("12 of 25 found, 4 skipped as already in your list.", said: true)
        job.step("Opening the next page")
        let switched = ChatLog()
        switched.asked("(spoken) open Chrome and search for the weather in Springfield")
        switched.step("Opening Chrome")
        switched.ended(.replied("It's 27° and clear in Springfield right now."))
        switched.notice("Now using Opus. It starts fresh, with a short summary of this chat.")
        let talking = ChatVoice()
        talking.on = true
        talking.listening = true
        talking.partial = "Only look at companies in Oregon"
        let failures = ChatLog()
        for (asked, why) in [("Open my email", FriendlyError.signedOut),
                             ("Summarise this page", FriendlyError.message(for: "You've hit your limit · resets 3pm (America/Chicago)")),
                             ("Find a flight to Goa", FriendlyError.offline),
                             ("Reply to Sam", "Glide closed before this finished.")] {
            failures.asked(asked)
            failures.ended(.failed(why))
        }
        let active = ChatLog()
        active.asked("Clean up my Downloads folder and tell me what you moved")
        active.toolStarted(id: "t1", what: "Looking", command: nil)
        active.toolEnded(id: "t1", failed: false, output: nil)
        active.toolStarted(id: "t2", what: "Running a command", command: "ls ~/Downloads | wc -l")
        active.toolEnded(id: "t2", failed: false, output: "214")
        active.toolStarted(id: "t3", what: "Opening Finder", command: nil)
        active.toolEnded(id: "t3", failed: true, output: nil)
        active.step("Finder did not open, so I will sort the files with a command instead.", said: true)
        active.toolStarted(id: "t4", what: "Running a command", command: "mkdir -p ~/Downloads/Images && mv ~/Downloads/*.png ~/Downloads/Images/")
        active.streamed(thinking: "There are 214 items. Images are the biggest group, so move those first and leave anything opened this week.",
                        text: "Moving 38 images into a new Images folder")
        let thoughtsOpen = ChatLog()
        thoughtsOpen.asked("Summarise the page I'm on")
        thoughtsOpen.toolStarted(id: "t1", what: "Looking", command: nil)
        thoughtsOpen.streamed(thinking: "The page is a pricing table with three plans. The user probably wants the differences, not a copy of the page.", text: "")
        thoughtsOpen.retrying(Activity.retryLine(["attempt": 2, "max_retries": 10, "retry_delay_ms": 4200, "error": "overloaded"]))
        let waiting = ChatLog()
        waiting.asked("Summarise the page I'm on")
        let streaming = ChatLog()
        streaming.asked("Summarise the page I'm on")
        streaming.toolStarted(id: "t1", what: "Looking", command: nil)
        streaming.toolEnded(id: "t1", failed: false, output: nil)
        streaming.streamed(thinking: "", text: "The page is a pricing table with **three plans**. Starter is free, `Pro` costs 12 a month and")
        let stopping = ChatLog()
        stopping.asked("Find 25 leads on LinkedIn")
        stopping.toolStarted(id: "t1", what: "Opening linkedin.com", command: nil)
        stopping.toolEnded(id: "t1", failed: false, output: nil)
        stopping.toolStarted(id: "t2", what: "Scrolling", command: nil)
        stopping.stopRequested()
        for working in [log, active, thoughtsOpen, stopping, waiting, streaming] { working.stoppable = true }
        let stopped = ChatLog()
        stopped.asked("Find 25 leads on LinkedIn")
        stopped.toolStarted(id: "t1", what: "Opening linkedin.com", command: nil)
        stopped.toolEnded(id: "t1", failed: false, output: nil)
        stopped.toolStarted(id: "t2", what: "Scrolling", command: nil)
        stopped.ended(.replied("Stopped."))
        // Made-up pictures for the attachment shots, deleted again before exit.
        func sample(_ hue: Double, _ w: Int, _ h: Int) -> CGImage? {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
            ctx?.setFillColor(NSColor(hue: hue, saturation: 0.35, brightness: 0.95, alpha: 1).cgColor)
            ctx?.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx?.setFillColor(NSColor(hue: hue, saturation: 0.7, brightness: 0.6, alpha: 1).cgColor)
            ctx?.fill(CGRect(x: w / 8, y: h / 3, width: w / 2, height: h / 4))
            return ctx?.makeImage()
        }
        let made = [0.58, 0.08, 0.33, 0.8].compactMap { sample($0, 1200, 800) }.compactMap { try? Attachments.store(.image($0), in: Attachments.folder) }
        let pictured = ChatLog()
        pictured.asked("What does this error mean?", attachments: made.prefix(1).map { Attachment(file: $0) })
        pictured.ended(.replied("It says the build could not find the file `config.json`. Check that it is in the project folder."))
        pictured.asked("(spoken) click this button", attachments: made.dropFirst().prefix(2).map { Attachment(file: $0, region: CGRect(x: 10, y: 10, width: 200, height: 80)) })
        let oneDraft = ChatDraft()
        let fullDraft = ChatDraft()
        if let image = sample(0.58, 900, 600) { oneDraft.add([.image(image)], region: CGRect(x: 0, y: 0, width: 300, height: 200)) }
        for hue in [0.58, 0.08, 0.33, 0.8, 0.5] { if let image = sample(hue, 900, 600) { fullDraft.add([.image(image)]) } }
        @MainActor func planned(_ steps: [String], done: Int, blocked: String? = nil, goal: String, working: Bool) -> ChatLog {
            let chat = ChatLog()
            chat.asked(goal)
            var plan = TaskPlan(goal: goal, steps: steps.map { TaskPlan.Step(text: $0) }, since: Date())
            for i in 0..<done { plan.steps[i].state = .done }
            if let blocked { plan.steps[done].state = .blocked; plan.steps[done].note = blocked }
            chat.plan = plan
            chat.step("Opening linkedin.com")
            chat.step("12 of 25 found, 4 skipped as already in your list.", said: true)
            if working { chat.stoppable = true } else { chat.ended(.replied("Step \(done + 1) needs you: \(blocked ?? ""). How should I go on?")) }
            return chat
        }
        let planSteps = ["Read leads.csv in Downloads", "Open LinkedIn search", "Search HR heads in Springfield", "Collect 25 new names",
                         "Skip people already in the list", "Save the list as a CSV", "Check the count", "Tell the user where it is"]
        let planRunning = planned(planSteps, done: 2, goal: "Find 25 HR leads in Springfield on LinkedIn", working: true)
        let planBlocked = planned(planSteps, done: 3, blocked: "LinkedIn asks you to sign in", goal: "Find 25 HR leads in Springfield on LinkedIn", working: false)
        let planLong = planned((1...40).map { "Reply to message \($0) in the support inbox with the saved answer that fits it best" }, done: 31,
                               goal: "Answer every open message in the support inbox with the saved answers, and flag the ones that need a person", working: true)
        let noTurns = ChatLog()
        @MainActor func guide(_ step: GuideStep, _ claude: ClaudeStatus = .checking, log: ChatLog? = nil, practice: String = "") -> AnyView {
            let log = log ?? noTurns
            let m = GuideModel(step: step)
            m.watchesClaude = false
            m.claude = claude
            m.practice = practice
            return AnyView(GuideView(model: m, log: log))
        }
        let tried = ChatLog()
        tried.asked("(spoken) Open Calculator")
        tried.ended(.replied("Done"))
        let guideSize = NSSize(width: 560, height: 460)
        let guideShots: [(String, NSSize, AnyView)] = [
            ("guide-1-welcome", guideSize, guide(.welcome)),
            ("guide-2-access", guideSize, guide(.access)),
            ("guide-3-claude-checking", guideSize, guide(.claude, .checking)),
            ("guide-3-claude-signed-out", guideSize, guide(.claude, .signedOut)),
            ("guide-3-claude-missing", guideSize, guide(.claude, .missing)),
            ("guide-3-claude-outdated", guideSize, guide(.claude, .outdated)),
            ("guide-3-claude-unknown", guideSize, guide(.claude, .unknown)),
            ("guide-3-claude-ready", guideSize, guide(.claude, .ready)),
            ("guide-4-first-task", guideSize, guide(.firstTask)),
            ("guide-4-first-task-done", guideSize, guide(.firstTask, log: tried)),
            ("guide-5-voice-typing", guideSize, guide(.voiceTyping)),
            ("guide-5-voice-typing-practiced", guideSize, guide(.voiceTyping, practice: "Hello from my voice")),
            ("guide-6-finish", guideSize, guide(.finish)),
        ]
        let savedFile = FileManager.default.temporaryDirectory.appendingPathComponent("glide-shot-saved-\(UUID().uuidString).json")
        let saved = SavedTasks(url: savedFile, key: .temporary())
        _ = saved.save(name: "Morning check", request: "Open my calendar and tell me today's meetings, then read the newest email subject")
        _ = saved.save(name: "Weekly leads", request: "Find 25 HR heads in Springfield on LinkedIn and skip anyone already in leads.csv in my Downloads, then save the new ones to a new CSV next to it")
        let untouchable = ["com.apple.Notes": "Notes", "com.apple.MobileSMS": "Messages", "com.example.longname": "A banking app with a very long name that must be cut short"]
        func form<V: View>(_ v: V) -> AnyView { AnyView(Form { v }.formStyle(.grouped).toggleStyle(ThemedSwitch())) }
        let long = String(repeating: "**What I need from you**\n1. **Who should I look for?** Give me the job titles, industry and country.\n\n", count: 10)
        struct Hosted: NSViewRepresentable {
            let view: NSView
            func makeNSView(context: Context) -> NSView { view }
            func updateNSView(_ view: NSView, context: Context) {}
        }
        final class Presser: NSObject { @objc func yes() {}; @objc func no() {} }
        let presser = Presser()
        @MainActor func confirmShot(_ summary: String, fraction: Double = 1) -> (NSSize, AnyView) {
            let (view, size) = ScreenUI.confirmContent(summary, target: presser, allow: #selector(Presser.yes), deny: #selector(Presser.no))
            return (size, AnyView(Hosted(view: view).frame(width: size.width, height: size.height)))
        }
        let confirmShort = confirmShot("Send this? (“Send”)")
        let confirmLong = confirmShot("Type this into an app that can run it? “" + String(repeating: "git status && ls -la ~/Downloads | head -20; ", count: 12) + "”")
        let views: [(String, NSSize, AnyView)] = [
            ("confirm-short", confirmShort.0, confirmShort.1),
            ("confirm-long", confirmLong.0, confirmLong.1),
            ("pill-waiting-answer", NSSize(width: 500, height: 52), AnyView({ () -> PillView in let m = PillModel(); m.mode = .working; m.text = "Waiting for your answer"; m.running = true; return PillView(model: m) }())),
            ("pill-working-longest", NSSize(width: 500, height: 52), AnyView({ () -> PillView in let m = PillModel(); m.mode = .working; m.text = "Step 3 of 8: Searching HR heads in Springfield for the new list"; m.running = true; return PillView(model: m) }())),
            ("menu-ultra", NSSize(width: 320, height: 428), AnyView(MenuPanel(model: MenuModel(), missing: { [] }, setupLeft: { nil }, ultraFree: { true }))),
            ("menu-update-ready", NSSize(width: 320, height: 478), AnyView(MenuPanel(model: MenuModel(), missing: { [] }, setupLeft: { nil }, updateState: { .ready("0.9.1") }, ultraFree: { true }))),
            ("pill-resting-handsfree", PillModel.restingSize, AnyView({ () -> PillView in let m = PillModel(); m.mode = .resting; m.handsFree = true; m.running = true; return PillView(model: m) }())),
            ("pill-resting-off", PillModel.restingSize, AnyView({ () -> PillView in let m = PillModel(); m.mode = .resting; m.offCapsule = true; return PillView(model: m) }())),
            ("pill-dictating", NSSize(width: 92, height: 34), AnyView({ () -> PillView in let m = PillModel(); m.mode = .dictating; m.text = ""; m.busy = false; m.running = true; return PillView(model: m) }())),
            ("pill-dictating-busy", NSSize(width: 92, height: 34), AnyView({ () -> PillView in let m = PillModel(); m.mode = .dictating; m.text = ""; m.busy = true; m.running = true; return PillView(model: m) }())),
            ("pill-dictating-locked", NSSize(width: 270, height: 34), AnyView({ () -> PillView in let m = PillModel(); m.mode = .dictating; m.text = "Press right ⌥ to finish"; m.busy = false; m.running = true; return PillView(model: m) }())),
            ("pill-working", NSSize(width: 500, height: 52), AnyView({ () -> PillView in let m = PillModel(); m.mode = .working; m.text = "Opening the message"; m.running = true; return PillView(model: m) }())),
            ("pill-working-done", NSSize(width: 500, height: 52), AnyView({ () -> PillView in let m = PillModel(); m.mode = .working; m.text = "Opening the message"; m.running = true; m.finishing = true; return PillView(model: m) }())),
            ("pill-paused",NSSize(width: 500, height: 52), AnyView({ () -> PillView in let m = PillModel(); m.mode = .paused; m.text = "Paused. Esc again to stop"; m.running = true; return PillView(model: m) }())),
            ("pill-speaking", NSSize(width: 500, height: 52), AnyView({ () -> PillView in let m = PillModel(); m.mode = .speaking; m.text = "You have two meetings this afternoon, the first one starts at three."; m.running = true; return PillView(model: m) }())),

            ("chat-long", NSSize(width: 380, height: 560), AnyView(ChatView(log: job, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-model-changed", NSSize(width: 380, height: 560), AnyView(ChatView(log: switched, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-voice", NSSize(width: 380, height: 560), AnyView(ChatView(log: job, send: { _, _ in true }, newConversation: {}, voice: talking))),
            ("card", NSSize(width: 380, height: 552), AnyView(CardView(text: long, textHeight: 520, overflows: true, onClose: {}))),
            ("menu", NSSize(width: 320, height: 428), AnyView(MenuPanel(model: MenuModel(), missing: { [] }, setupLeft: { nil }))),
            ("menu-saved", NSSize(width: 320, height: 428), AnyView(MenuPanel(model: MenuModel(), missing: { [] }, setupLeft: { nil }, saved: { saved.all }))),
            ("menu-dont-interrupt", NSSize(width: 320, height: 470), AnyView(MenuPanel(model: { let m = MenuModel(); m.doNotInterrupt = { true }; m.status = { "Working on: Find 25 HR leads in Springfield on LinkedIn" }; return m }(), missing: { [] }, setupLeft: { nil }, saved: { saved.all }))),
            ("menu-saved-empty", NSSize(width: 320, height: 428), AnyView(MenuPanel(model: MenuModel(), missing: { [] }, setupLeft: { nil }, saved: { [] }))),
            ("settings-saved-tasks", NSSize(width: 560, height: 420), form(SavedTasksSection(store: saved))),
            ("task-editor-new", TaskEditor.size, AnyView(TaskEditor(store: saved).toggleStyle(ThemedSwitch()))),
            ("task-editor-small", NSSize(width: 520, height: 496), AnyView(TaskEditor(store: saved, height: 496).toggleStyle(ThemedSwitch()))),
            ("task-editor-steps", NSSize(width: 520, height: 1700),AnyView(TaskEditor(store: saved, original: SavedTask(name: "Start my day with a very long name that goes on and on", steps: [
                TaskStep(kind: .command, text: "docker compose up -d && git -C ~/Projects/interview-frontend pull --ff-only", folder: "~/Projects/Interview-backend"),
                TaskStep(kind: .command, text: "npm run dev", folder: "~/Projects/interview-frontend", keepRunning: true),
                TaskStep(kind: .open, text: "~/Projects/interview-frontend"),
                TaskStep(kind: .ask, text: String(repeating: "Read my newest emails and tell me what needs a reply today. ", count: 40), asksFirst: true),
            ]), height: 1700).toggleStyle(ThemedSwitch()))),
            ("settings-saved-tasks-empty", NSSize(width: 560, height: 300), form(SavedTasksSection(store: SavedTasks(url: savedFile.appendingPathExtension("none"))))),
            ("settings-never-touch", NSSize(width: 560, height: 360), form(NeverTouchSection(apps: untouchable, save: { _ in }))),
            ("settings-words", NSSize(width: 560, height: 260), form(PersonalWordsSection(text: .constant("Priya\nSpringfield\ntheek hai\nAcme")))),
            ("settings-never-touch-empty", NSSize(width: 560, height: 240), form(NeverTouchSection(apps: [:], save: { _ in }))),
            ("menu-finish-setup", NSSize(width: 320, height: 478), AnyView(MenuPanel(model: MenuModel(), setupLeft: { 3 }))),
            ("menu-blocked", NSSize(width: 320, height: 538), AnyView(MenuPanel(model: MenuModel(), missing: { Permission.all.filter(\.required) }, setupLeft: { nil }))),
            ("menu-off", NSSize(width: 320, height: 428), AnyView(MenuPanel(model: MenuModel(), power: { Power(assistant: true, dictation: true, main: false) }, missing: { [] }, setupLeft: { nil }))),
            ("chat", NSSize(width: 400, height: 560), AnyView(ChatView(log: log, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-empty", NSSize(width: 400, height: 560), AnyView(ChatView(log: ChatLog(), send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-errors", NSSize(width: 400, height: 640), AnyView(ChatView(log: failures, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-activity", NSSize(width: 400, height: 560), AnyView(ChatView(log: active, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-activity-narrow", NSSize(width: 340, height: 560), AnyView(ChatView(log: active, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-retrying", NSSize(width: 400, height: 420), AnyView(ChatView(log: thoughtsOpen, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-thinking", NSSize(width: 400, height: 420), AnyView(ChatView(log: waiting, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-streaming", NSSize(width: 400, height: 420), AnyView(ChatView(log: streaming, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-stopping", NSSize(width: 400, height: 420), AnyView(ChatView(log: stopping, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-stopping-voice", NSSize(width: 400, height: 420), AnyView(ChatView(log: stopping, send: { _, _ in true }, newConversation: {}, voice: { let v = ChatVoice(); v.on = true; return v }()))),
            ("chat-stopped", NSSize(width: 400, height: 420), AnyView(ChatView(log: stopped, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-pictures", NSSize(width: 400, height: 560), AnyView(ChatView(log: pictured, send: { _, _ in true }, newConversation: {}, voice: ChatVoice(), draft: oneDraft))),
            ("chat-pictures-full-narrow", NSSize(width: 340, height: 560), AnyView(ChatView(log: pictured, send: { _, _ in true }, newConversation: {}, voice: ChatVoice(), draft: fullDraft))),
            ("chat-pictures-voice", NSSize(width: 400, height: 560), AnyView(ChatView(log: pictured, send: { _, _ in true }, newConversation: {}, voice: talking, draft: oneDraft))),
            ("chat-plan", NSSize(width: 400, height: 560), AnyView(ChatView(log: planRunning, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-plan-blocked", NSSize(width: 400, height: 560), AnyView(ChatView(log: planBlocked, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("chat-plan-long-narrow", NSSize(width: 340, height: 560), AnyView(ChatView(log: planLong, send: { _, _ in true }, newConversation: {}, voice: ChatVoice()))),
            ("pill-working-plan", NSSize(width: 500, height: 52), AnyView({ () -> PillView in let m = PillModel(); m.mode = .working; m.text = "Step 3 of 8: Searching HR heads in Springfield"; m.running = true; return PillView(model: m) }())),
        ] + guideShots
        // One chat as it grows, the frames of the demo GIF in the README.
        let demo: [(ChatLog) -> Void] = [
            { _ in },
            { $0.asked("(spoken) open Chrome and search for the weather in Springfield") },
            { $0.step("Opening Chrome") },
            { $0.step("Typing the search") },
            { $0.ended(.replied("It's 27° and clear in Springfield right now.")) },
        ]
        let frames = demo.indices.map { frame -> (String, NSSize, AnyView) in
            let chat = ChatLog()
            demo[...frame].forEach { $0(chat) }
            return ("demo-\(frame)", NSSize(width: 400, height: 420), AnyView(ChatView(log: chat, send: { _, _ in true }, newConversation: {}, voice: ChatVoice())))
        }
        for (name, size, view) in views + frames {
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
        for (name, box) in [("mark-area", nil), ("mark-area-box", NSRect(x: 240, y: 160, width: 300, height: 140))] as [(String, NSRect?)] {
            let backdrop = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 560))
            backdrop.wantsLayer = true
            backdrop.layer?.backgroundColor = NSColor(calibratedWhite: 0.92, alpha: 1).cgColor
            if let picture = sample(0.58, 900, 560) { backdrop.layer?.contents = picture }
            let area = AreaView(frame: backdrop.bounds)
            area.box = box
            backdrop.addSubview(area)
            if let rep = backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds) {
                backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(arguments[i + 1])/\(name).png"))
            }
        }
        Attachments.remove(made + oneDraft.pictures.map(\.file) + fullDraft.pictures.map(\.file))
        try? FileManager.default.removeItem(at: savedFile)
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
    UpdateFiles.countLaunch(running: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
    Prefs.pinDefaultsOfExistingInstall()
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
