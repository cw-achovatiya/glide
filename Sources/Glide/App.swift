import AppKit
import Carbon.HIToolbox
import SwiftUI
import UserNotifications

struct Shortcut {
    let code: UInt32
    let modifiers: UInt32
    let label: String

    init(code: UInt32, modifiers: UInt32, label: String) {
        self.code = code
        self.modifiers = modifiers
        self.label = label
    }

    var event: (CGKeyCode, CGEventFlags) {
        var flags: CGEventFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        return (CGKeyCode(code), flags)
    }

    /// Nil for a combination that would swallow ordinary typing.
    init?(event: NSEvent) {
        let functionKeys: [Int: String] = [
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        let special: [Int: String] = [kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete"]
        let flags = event.modifierFlags
        var mask = 0
        var symbols = ""
        if flags.contains(.control) { mask |= controlKey; symbols += "⌃" }
        if flags.contains(.option) { mask |= optionKey; symbols += "⌥" }
        if flags.contains(.shift) { mask |= shiftKey; symbols += "⇧" }
        if flags.contains(.command) { mask |= cmdKey; symbols += "⌘" }
        let code = Int(event.keyCode)
        guard functionKeys[code] != nil || mask & (controlKey | optionKey | cmdKey) != 0 else { return nil }
        let key = functionKeys[code] ?? special[code] ?? event.charactersIgnoringModifiers?.uppercased() ?? ""
        guard !key.isEmpty else { return nil }
        self.init(code: UInt32(code), modifiers: UInt32(mask), label: symbols + key)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let desktop = MacDesktop()
    private var ui: ScreenUI!
    private var server: MCPServer!
    private var agent: Agent!
    private var voice: Voice!
    private var statusItem: NSStatusItem!
    private let menuModel = MenuModel()
    private var popover: NSPopover?
    private var chat: ChatWindow?
    private var settings: SettingsWindow?
    private var guide: GuideWindow?
    private var hotKey: EventHotKeyRef?
    private var actionKeys: [GlideAction: EventHotKeyRef] = [:]
    private var pauseTimer: Timer?
    private var holdTimer: Timer?
    private var releaseTimer: Timer?
    private var stopTimer: Timer?
    private var releasedByWatchdog = false
    private var listening = false {
        didSet {
            guard !listening else { return }
            MainActor.assumeIsolated {
                chatVoice?.listening = false
                chatVoice?.partial = ""
            }
        }
    }
    private var chatVoice: ChatVoice?
    private var working = false {
        didSet {
            if working != oldValue, statusItem != nil, listener != nil { MainActor.assumeIsolated { updateIcon() } }
            MainActor.assumeIsolated { ChatLog.shared.stoppable = working }
            // Every end of a task, stopped, failed, finished or a new chat, comes through here.
            MainActor.assumeIsolated {
                updateAwake()
                if oldValue, !working { calm.on = false }
            }
            // Tells the self-improver not to restart Glide in the middle of a task.
            let marker = Journal.home.appendingPathComponent("busy")
            if working {
                FileManager.default.createFile(atPath: marker.path, contents: nil)
            } else {
                try? FileManager.default.removeItem(at: marker)
            }
        }
    }
    private let awake = KeepAwake()
    private var calm = DoNotInterrupt() {
        didSet {
            guard calm != oldValue, statusItem != nil, listener != nil else { return }
            MainActor.assumeIsolated {
                updateIcon()
                menuModel.tick += 1
            }
        }
    }
    private var improver: Process?
    private var improveTimer: Timer?
    private var idleTimer: Timer?
    private var lastEscape = Date.distantPast
    private var keyMonitor: Any?
    private var listener: Listener!
    private var typing: Dictate!
    private var handsFreeAfterDictation: DispatchWorkItem?
    private var loadingTaskKey = false
    private var scriptTask: Task<Void, Never>?
    /// Set while a saved task's Ask step is with the model.
    private var askStep: CheckedContinuation<TaskRunner.Answer, Never>?
    private var stepsAskedModel = false
    private let gate = Gate(recordsUsage: true)
    private struct Heard: Equatable {
        let text: String
        let working: Bool
    }
    private let earlyVerdict = Ahead<Heard, Verdict>()
    private var pointer: GlidePointer!
    private var safety: SafetyGate!
    private var takeover: Takeover!
    private let hold = Hold()
    private var yieldTimer: Timer?
    private let patience = Patience()
    private var patienceTimer: Timer?
    private let planner = Planner(file: Planner.defaultFile)
    private var accessibilityTimer: Timer?
    private var wasTrusted = AXIsProcessTrusted()
    /// Action keys another app already holds, shown in Settings.
    private var takenKeys = Set<GlideAction>()
    /// The "Ask key is taken" message was shown; again only after Glide is switched off and on.
    private var askKeyWarned = false
    private var lastStep: String?
    /// Set when a task is stopped for taking too long; shown instead of "Stopped."
    private var stuckMessage: String?
    private var currentTask: String?
    private var taskBegan = Date()
    private var requests = TaskQueue()
    private var cancelledByUser = false
    private var stopping = false
    /// Asked while a stop was still landing; runs as its own task once it has.
    private var afterStop: (text: String, pictures: [Attachment])?
    /// Where the pointer was when the user began speaking a request; nil over Glide's own windows.
    private var requestPointer: CGPoint?
    private let areaPicker = AreaPicker()
    /// The start of a request that broke off, waiting for the rest of it.
    private var unfinished: String?
    /// Steps of the request being spoken that already ran; reset on each push-to-talk.
    private var early = EarlyActions()
    private var earlyRound = 0
    /// Early steps run one after another, in the order they were said.
    private var earlyChain: Task<Void, Never>?
    /// Looks at an unchanged partial again once it has settled.
    private var earlyTimer: Timer?
    private var dictating = false
    /// Dictated text is typed one utterance after another, in the order it was said.
    private var dictation: Task<Void, Never>?

    @MainActor private func startDictation() {
        dictating = true
        idleTimer?.invalidate()
        dictation = Task { @MainActor in
            do {
                try await desktop.followPointer()
                // Taking a frame is also what makes the app in front the target for keys.
                _ = try await desktop.frame()
                ui.showCard("Dictation is on. I'll type what you say.\nSay \"send it\" to press Return, or \"stop dictation\".")
            } catch {
                endDictation(error.localizedDescription)
            }
        }
    }

    @MainActor private func endDictation(_ message: String) {
        dictating = false
        ui.showCard(message)
        stopStreamWhenIdle()
    }

    @MainActor private func dictate(_ text: String) {
        let command = Dictation.command(text, dictating: true)
        if command == .end { return endDictation("Dictation is off.") }
        let before = dictation
        dictation = Task { @MainActor in
            await before?.value
            guard dictating else { return }
            do {
                if command == .send {
                    try await desktop.perform(.key("return", times: 1))
                    endDictation("Sent.")
                } else {
                    try await desktop.perform(.type(text + " "))
                }
            } catch {
                endDictation("Dictation stopped: \(error.localizedDescription)")
            }
        }
    }

    /// Glide waits and the bar says so. A pause the user asked for lasts until Resume; one caused by them using the
    /// Mac ends by itself once they have been idle a few seconds.
    @MainActor private func yieldToUser(auto: Bool) {
        // A task's own commands can't be paused.
        guard working, scriptTask == nil || askStep != nil else { return }
        let first = hold.take()
        if !auto { yieldTimer?.invalidate(); yieldTimer = nil }
        guard first else { return }
        patience.pause()
        NSSound(named: "Tink")?.play()
        ui.showPaused(auto ? "Paused while you use your Mac" : "Paused. Esc again to stop")
        guard auto else { return }
        yieldTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                let idle = [CGEventType.keyDown, .leftMouseDown, .scrollWheel, .mouseMoved]
                    .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
                guard idle >= 3 || !self.working else { return }
                timer.invalidate()
                self.resumeAfterYield()
            }
        }
    }

    @MainActor private func resumeAfterYield() {
        yieldTimer?.invalidate()
        yieldTimer = nil
        guard hold.on else { return }
        hold.release()
        patience.resume()
        if working { ui.resumeWorking(lastStep ?? "On it") } else { ui.hide() }
    }

    /// A plan left open when Glide last closed is offered once, never resumed by itself. Resuming is a new
    /// request, so it comes with a fresh frame and is checked against the screen before any step.
    @MainActor private func offerResume() async {
        guard let plan = planner.snapshot, let label = plan.label, Power.saved.assistantActive(), !working else { return }
        let goal = TaskPlan.clip(plan.goal, 80)
        // A card closed by another request also answers no, so no keeps the plan; "continue" or New chat decide later.
        guard await ui.confirm(ConfirmText.clean("Resume “\(goal)” (\(label.lowercased()))? Glide checks the screen first.")), !working else { return }
        run(plan.resumeRequest, allowInstant: false)
    }

    /// From the menu, its shortcut or by voice. Turning it off by hand says so; the end of a task turns it off quietly.
    @MainActor private func setDoNotInterrupt(_ on: Bool) {
        calm.on = on
        if on {
            ui.flash(working ? "Don't interrupt is on until this task ends. Esc still pauses."
                             : "Don't interrupt is on for your next task. Esc still pauses.", seconds: 4)
        } else {
            ui.flash("Glide can be interrupted again", seconds: 3)
        }
    }

    @MainActor private func updateAwake() {
        awake.set(KeepAwake.wanted(working: working, asking: ui?.confirming ?? false, paused: hold.on))
    }

    @MainActor private func giveUpIfStuck() {
        // A task's own steps have their own time limits.
        guard working, scriptTask == nil || askStep != nil, stuckMessage == nil, patience.shouldGiveUp else { return }
        let doing = lastStep.map { " The last thing I tried was: \($0.prefix(1).lowercased() + $0.dropFirst())." } ?? ""
        stuckMessage = "I got stuck on that, so I stopped.\(doing) How should I go on?"
        stopTask(by: "stuck")
    }

    @MainActor private func setHandsFree(_ on: Bool) {
        // Asking for hands-free means wanting the assistant too.
        let turnedOnAssistant = on && !Power.saved.assistantActive()
        if turnedOnAssistant {
            var next = Power.saved
            next.assistant = true
            next.main = true
            next.pausedUntil = nil
            setPower(next, announce: false)
        }
        if on {
            // While the microphone is in use for something else, listening starts when that ends.
            let micBusy = listening || typing.busy || (Speaker.shared.speaking && listener.hearsItself)
            do { if !micBusy { try listener.start() } } catch {
                Prefs.handsFree = false
                ui.flash(error.localizedDescription, seconds: 6)
                settings?.model.tick += 1
                return
            }
            gate.warm()
        } else {
            listener.stop()
            gate.shutdown()
            dictating = false
            unfinished = nil
        }
        Prefs.handsFree = on
        ui.handsFree = on
        updateIcon()
        menuModel.tick += 1
        // At launch this would replace the message saying the shortcut could not be registered.
        if !on || hotKey != nil {
            ui.flash(turnedOnAssistant ? "Assistant and hands-free are on" : on ? "Hands-free is on. Just talk." : "Hands-free is off", seconds: 2.5)
        }
        settings?.model.tick += 1
    }

    @MainActor private func resumeHandsFree(retrying: Bool = true) {
        guard Prefs.handsFree, Power.saved.assistantActive(), !listening, !typing.busy,
              !(Speaker.shared.speaking && listener.hearsItself) else { return }
        do {
            try listener.start()
            gate.rearm()
        } catch {
            VoiceLog.add("hands-free: could not start listening: \(error.localizedDescription)")
            guard retrying else { return ui.flash(error.localizedDescription, seconds: 6) }
            // A microphone that just appeared or woke up is often not ready at once.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { self?.resumeHandsFree(retrying: false) }
            }
        }
    }

    @MainActor func setPower(_ power: Power, announce: Bool = true) {
        let was = Power.saved
        Power.saved = power
        applyPower()
        settings?.model.tick += 1
        menuModel.tick += 1
        guard announce else { return }
        let message: String
        switch (power.assistantActive(), power.dictationActive()) {
        case _ where power.paused(): message = "Glide is paused for an hour. \(Shortcuts.turnOnHint)"
        case (false, false): message = "Glide is off. \(Shortcuts.turnOnHint)"
        case (true, true): message = "Glide is on"
        case (true, false): message = was.dictationActive() ? "Voice typing is off" : "Glide is on, voice typing is off"
        case (false, true): message = was.assistantActive() ? "Assistant is off. Voice typing still works" : "Voice typing is on"
        }
        ui.flash(message, seconds: 2.5)
    }

    /// Makes the shortcut, the microphone and the menu bar icon match the switches.
    @MainActor private func applyPower() {
        let power = Power.saved
        pauseTimer?.invalidate()
        if let until = power.pausedUntil, power.paused() {
            let timer = Timer(fire: until, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyPower() }
            }
            RunLoop.main.add(timer, forMode: .common)
            pauseTimer = timer
        }
        if typing.enabled != power.dictationActive() { typing.setEnabled(power.dictationActive()) }
        if power.assistantActive() {
            if hotKey == nil, !register(shortcut), !askKeyWarned {
                askKeyWarned = true
                ui.flash("\(shortcut.label) is already used by another app. Change it in Settings > General.", seconds: 8)
            }
            resumeHandsFree()
            if listener.running { gate.warm() }
        } else {
            holdTimer?.invalidate()
            holdTimer = nil
            if listening {
                listening = false
                voice.cancel()
            }
            if working { stopTask(by: "switched off") }
            requests.clear()
            unregister()
            askKeyWarned = false
            listener.stop()
            gate.shutdown()
            dictating = false
            unfinished = nil
        }
        ui.handsFree = Prefs.handsFree && power.assistantActive()
        if !power.assistantActive() { ui.dropOffCapsule() }
        updateIcon()
    }

    @MainActor private func updateIcon() {
        let power = Power.saved
        let on = power.assistantActive() || power.dictationActive()
        let symbol = calm.on && on ? "moon.circle.fill" : working ? "ellipsis.circle.fill" :(listener.running ? "paperplane.circle.fill" : (on ? "paperplane.fill" : "paperplane"))
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: on ? "Glide" : "Glide, off")
        statusItem.button?.appearsDisabled = !on
    }

    /// Starts the "is this for Glide?" check and the screen capture during the end-of-speech wait.
    /// Nothing is acted on until the full wait has passed with the same words.
    @MainActor private func paused(_ text: String) {
        guard !dictating else { return }
        let text = unfinished.map { $0 + " " + text } ?? text
        let busy = working
        // Text that heard() answers by itself never reaches the model, so a guess for it would be wasted.
        let handledHere = (ui.confirming && ConfirmReply(text) != nil)
            || (!busy && (Dictation.command(text, dictating: false) == .start || Instant.match(text)?.needsNoCheck == true))
            || stopsTalking(text)
            || DoNotInterrupt.command(text) != nil || calm.heard(text, working: busy) != .usual
        if !handledHere {
            earlyVerdict.start(Heard(text: text, working: busy)) { [gate] in
                await gate.judge(text, working: busy, remember: false)
            }
        }
        if !busy {
            stopStreamWhenIdle()
            Task { try? await desktop.followPointer() }
        }
    }

    /// If the rest of a WAIT never comes, the agent gets what there is and can ask about it. While the user is
    /// still talking the rest may be on its way, so the timer starts again instead of giving up.
    @MainActor private func waitForRest(of text: String, after seconds: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.unfinished == text else { return }
                switch WaitingRest.next(talking: SpeechActivity.shared.isTalking(), usual: self.calm.heard(text, working: self.working) == .usual) {
                case .giveUp: return
                case .waitAgain: self.waitForRest(of: text, after: 2)
                case .act:
                    self.unfinished = nil
                    self.run("(heard hands-free) " + text)
                }
            }
        }
    }

    /// A bare "stop", "enough" or the like while Glide is talking, or just after the user cut it off.
    @MainActor private func stopsTalking(_ text: String) -> Bool {
        let words = EchoFilter.words(text).joined(separator: " ")
        let stops: Set<String> = ["stop", "stop it", "enough", "ok ok", "okay okay", "quiet", "shut up", "chup", "bas"]
        return stops.contains(words) && listener.glideSpokeRecently(within: 3)
    }

    @MainActor private func heard(_ utterance: String) {
        let delivered = listener.takeDelivered()
        // The saved audio goes once what was said has been acted on; anything else keeps it in the backup a while.
        let audio = listener.takeDeliveredAudio()
        let acted = { [listener] in if let audio { listener?.backup.markSucceeded(audio) } }
        if dictating {
            acted()
            return dictate(utterance)
        }
        // Cutting Glide off only ends its voice: no AI check, and a running task carries on.
        if stopsTalking(utterance) {
            acted()
            return Speaker.shared.stop()
        }
        let said = utterance.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        if working, hold.on, ["continue", "resume", "go on", "carry on", "keep going", "go ahead"].contains(said) {
            acted()
            return resumeAfterYield()
        }
        if let on = DoNotInterrupt.command(utterance) {
            acted()
            return setDoNotInterrupt(on)
        }
        switch calm.heard(utterance, working: working) {
        case .stop:
            acted()
            return stopTask(by: "voice")
        case .turnOff:
            acted()
            return setDoNotInterrupt(false)
        // An answer to Glide's own question still reaches it.
        case .ignore where !(ui.confirming && ConfirmReply(utterance) != nil):
            unfinished = nil
            VoiceLog.add("hands-free: ignored \(utterance.count) characters, don't interrupt is on")
            return
        default: break
        }
        if working, !hold.on, ["pause", "pause it", "hold on", "wait a second", "wait a sec"].contains(said) {
            acted()
            return yieldToUser(auto: false)
        }
        // A bare yes or no means nothing to the gate, which would drop it.
        if ui.confirming, ConfirmReply(utterance) != nil {
            acted()
            return run("(heard hands-free) " + utterance)
        }
        if !working, Dictation.command(utterance, dictating: false) == .start {
            acted()
            return startDictation()
        }
        let text = unfinished.map { $0 + " " + utterance } ?? utterance
        unfinished = nil
        if !working, Instant.match(text)?.needsNoCheck == true {
            acted()
            Speaker.shared.stop()
            run("(heard hands-free) " + text)
            return
        }
        let early = earlyVerdict.take(Heard(text: text, working: working))
        let decideBegan = ContinuousClock.now
        Task { @MainActor in
            let verdict: Verdict
            if let early {
                verdict = await early.value
                gate.remember(text, verdict)
            } else {
                verdict = await gate.judge(text, working: working)
            }
            VoiceLog.add("hands-free: heard \(text.count) characters, decided \(verdict.rawValue)")
            let decidedAt = ContinuousClock.now
            let logTiming = { (started: Duration?) in
                guard let delivered else { return }
                VoiceLog.add(SpeechTiming.handsFree(delivered, decided: decideBegan.duration(to: decidedAt), verdict: verdict.rawValue,
                                                    early: early != nil, started: started))
            }
            if verdict != .act { logTiming(nil) }
            // Not `listener.running`: the microphone also closes for a moment while Glide speaks.
            guard Prefs.handsFree, Power.saved.assistantActive(), !typing.busy else { return }
            // Don't interrupt may have come on while this was being judged.
            guard calm.heard(text, working: working) == .usual else { return }
            if [.act, .next, .status, .stop, .exit].contains(verdict) { acted() }
            switch verdict {
            case .ignore: listener.gateIgnored()
            case .act:
                // A new request ends what Glide was still saying about the last one.
                Speaker.shared.stop()
                run("(heard hands-free) " + text)
                logTiming(decidedAt.duration(to: .now))
            case .wait:
                unfinished = text
                ui.flash("Go on…", seconds: 6)
                waitForRest(of: text, after: 9)
            case .next:
                // The task may have ended while this was being judged.
                guard working else { return run("(heard hands-free) " + text) }
                requests.add("(heard hands-free) " + text)
                ui.showCard("Got it. I'll do this next: \(spokenText(text))")
            case .status:
                guard working, let task = currentTask else { return run("(heard hands-free) " + text) }
                ui.showCard(statusReply(task: task, step: lastStep, seconds: Int(Date().timeIntervalSince(taskBegan)), queued: requests.count))
            case .stop:
                if working { stopTask(by: "voice") } else { requests.clear() }
            case .exit: setHandsFree(false)
            }
        }
    }

    private func improve(_ arguments: [String]) {
        guard improver?.isRunning != true,
              let source = Bundle.main.object(forInfoDictionaryKey: "GlideSource") as? String
        else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [source + "/improve.py"] + arguments + (Prefs.selfImproveCode ? [] : ["--no-code"])
        let log = Journal.home.appendingPathComponent("improve.log")
        FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        if let out = try? FileHandle(forWritingTo: log) {
            p.standardOutput = out
            p.standardError = out
        }
        do {
            try p.run()
            improver = p
            UserDefaults.standard.set(Self.today, forKey: "improvedOn")
        } catch {
            NSSound.beep()
        }
    }

    private static var today: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private func improveIfDue() {
        guard Prefs.selfImprove, !working, UserDefaults.standard.string(forKey: "improvedOn") != Self.today else { return }
        let journal = Journal.home.appendingPathComponent("journal.jsonl")
        guard FileManager.default.fileExists(atPath: journal.path) else { return }
        improve([])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { setUp() }
        Watchdog { Diagnostics.save("freeze") }.start()
        loadTaskKey()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard Diagnostics.troubleSinceLastLaunch() else { return }
            DispatchQueue.main.async {
                self?.ui.flash("Glide had a problem last time. Open the menu and choose Report a problem", seconds: 8)
            }
        }
    }

    @MainActor private func setUp() {
        ui = ScreenUI(desktop: desktop)
        // Old saved audio is removed now, not when the next recording starts.
        _ = AudioBackup.shared
        voice = Voice()
        SpeechModelStore.shared.warm()
        pointer = GlidePointer()
        desktop.pointer = pointer
        listener = Listener()
        gate.onTrouble = { [weak self] why in
            MainActor.assumeIsolated {
                guard let self, self.listener.running else { return }
                self.ui.flash(why, seconds: 8)
            }
        }
        listener.onUtterance = { [weak self] text in self?.heard(text) }
        listener.onSpeechStart = { [weak self] in self?.requestPointer = Pointing.capture() }
        listener.onPause = { [weak self] text in self?.paused(text) }
        // Hands-free stays on as the user set it, so listening resumes when the microphone is back.
        listener.onFailure = { [weak self] why in
            self?.updateIcon()
            self?.ui.flash(why, seconds: 6)
        }
        listener.onEchoTrouble = { [weak self] in
            guard let self else { return }
            if Speaker.shared.speaking { self.listener.hold() }
            self.ui.flash("Glide is hearing itself. Try headphones, or turn hands-free off.", seconds: 8)
        }
        listener.onMissed = { [weak self] _ in self?.ui.flash("I didn't catch that. Please say it again.", seconds: 4) }
        typing = Dictate(ui: ui)
        typing.canBegin = { [weak self] in self?.listening == false }
        typing.isWorking = { [weak self] in self?.working == true }
        // Dictated words must never be heard as a request.
        typing.onOpen = { [weak self] in self?.listener.stop(keepingPending: true) }
        typing.onBegin = { [weak self] in
            Speaker.shared.stop()
            self?.unfinished = nil
        }
        // The microphone stays open while Glide talks so the user can cut in, unless Glide keeps hearing itself.
        Speaker.shared.onChange = { [weak self] speaking in
            guard let self else { return }
            self.listener.glideSpeaking(speaking)
            if !speaking { self.resumeHandsFree() } else if self.listener.hearsItself { self.listener.hold() }
        }
        // A moment later, so typing several Option characters or pressing ⌥Space doesn't restart the microphone each time.
        typing.onEnd = { [weak self] in
            self?.handsFreeAfterDictation?.cancel()
            let resume = DispatchWorkItem { MainActor.assumeIsolated { self?.resumeHandsFree() } }
            self?.handsFreeAfterDictation = resume
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: resume)
        }
        // After sleep the old audio session is often dead even though nothing reported it.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Prefs.handsFree else { return }
                self.listener.stop()
                self.resumeHandsFree()
            }
        }
        AudioRoute.onInputChange { [weak self] in
            MainActor.assumeIsolated { self?.resumeHandsFree() }
        }
        typing.setEnabled(Power.saved.dictationActive())
        desktop.onPointer = { [weak self] acting in
            await MainActor.run {
                self?.ui.setPassThrough(acting)
                self?.chat?.setPassThrough(acting)
                // Glide's own clicks would land on the dim layer instead of the app.
                if acting { self?.areaPicker.close() }
            }
        }
        ui.onSubmit = { [weak self] text in self?.run(text) }
        ui.onStop = { [weak self] in self?.stopTask(by: "stop button") }
        ui.onPause = { [weak self] in self?.yieldToUser(auto: false) }
        ui.onResume = { [weak self] in self?.resumeAfterYield() }
        ui.onSkipSpeech = { Speaker.shared.skip() }
        ui.onStopSpeech = { Speaker.shared.stop() }
        ui.onTurnOffHandsFree = { [weak self] in
            MainActor.assumeIsolated {
                // A pill left showing after the setting went off still hides, and every other switch follows.
                if Prefs.handsFree { self?.setHandsFree(false) } else { self?.ui.handsFree = false }
            }
        }
        ui.onTurnOnHandsFree = { [weak self] in
            MainActor.assumeIsolated { self?.setHandsFree(true) }
        }
        Speaker.shared.onSentence = { [weak self] sentence in self?.ui.showSpeaking(sentence) }
        Speaker.shared.onFinished = { [weak self] in self?.ui.endSpeaking() }
        installMenus()
        installHotKey()
        installEscapeMonitor()
        safety = SafetyGate(probe: { [desktop] in await AXProbe.target(for: $0, on: desktop) })
        takeover = Takeover()
        startTakeover()
        // Key monitors set up before Accessibility was granted see no keys; arm them again once it is.
        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.rearmAfterAccessibilityGrant() }
        }
        desktop.hold = hold
        patienceTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.giveUpIfStuck()
                self?.updateAwake()
            }
        }
        ChatLog.shared.plan = planner.snapshot
        planner.onChange = { plan in
            DispatchQueue.main.async { MainActor.assumeIsolated { ChatLog.shared.plan = plan } }
        }
        server = MCPServer(tools: Tools(desktop: desktop, presenter: ui, gate: safety, patience: patience, hold: hold, planner: planner, liveSystem: true))
        Task { @MainActor in
            do {
                try await server.start()
            } catch {
                ui.flash("Glide could not start: \(error.localizedDescription)", seconds: 10)
                return
            }
            agent = Agent(desktop: desktop, server: server)
            agent.onEvent = { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
            }
            agent.onNotice = { [weak self] text in
                MainActor.assumeIsolated { self?.ui.notice(text, seconds: 4) }
            }
            agent.warm()
            if Prefs.handsFree, Power.saved.assistantActive() { setHandsFree(true) }
            applyPower()
            await offerResume()
        }
        if Guide.opensAtLaunch() {
            showGuide()
        } else if Prefs.guideDone, !Permission.allGranted {
            showSettings(.permissions)
        }
        if CommandLine.arguments.contains("--settings") { showSettings(.general) }
        working = false
        improveTimer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            self?.improveIfDue()
        }
        // Hands-free listening alone does not count as use: it picks up again after the reopen. Recent speech does,
        // since a hands-free request is still being judged or waiting for the rest of the sentence.
        Updater.shared.start(isIdle: { [weak self] in
            guard let self else { return false }
            return !self.working && self.scriptTask == nil && !self.stopping && !self.listening && !self.dictating && !self.typing.busy
                && self.unfinished == nil && !SpeechActivity.shared.heard(within: 60)
                && !self.ui.confirming && !Speaker.shared.speaking && self.chatVoice?.listening != true
                && self.requests.count == 0 && !NSApp.isActive && self.chat?.draft.isEmpty != false
        })
    }

    func applicationWillTerminate(_ notification: Notification) {
        agent?.shutdown()
        gate.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            // The menu bar icon can be hidden behind the notch, so opening Glide again must show a window.
            if Guide.opensAtLaunch() {
                showGuide()
            } else if chat?.isVisible == true || settings?.isVisible == true {
                ui.showInput()
            } else {
                showSettings(.general)
            }
        }
        return false
    }

    @MainActor private func startTakeover() {
        takeover.start(hotKey: { [weak self] in
            MainActor.assumeIsolated { self?.shortcut.event ?? (0, []) }
        }, onTouch: { [weak self] kind in
            // Escape has its own meaning (see installEscapeMonitor).
            guard let self, kind != "escape", self.working, self.safety.interruptible, self.calm.pausesOnTouch(working: self.working) else { return }
            self.yieldToUser(auto: true)
        })
    }

    @MainActor private func rearmAfterAccessibilityGrant() {
        let trusted = AXIsProcessTrusted()
        defer { wasTrusted = trusted }
        guard trusted, !wasTrusted else { return }
        typing.setEnabled(Power.saved.dictationActive())
        installEscapeMonitor()
        startTakeover()
        ui.flash("Accessibility is on. Voice typing and Esc now work.", seconds: 4)
    }

    /// An Ask step is an ordinary agent task; the steps wait here until it ends.
    @MainActor private func askModel(_ words: String, output: String) async -> TaskRunner.Answer {
        guard let agent else { return .failed("Glide is still starting") }
        guard Power.saved.assistantActive() else { return .failed("Glide is off") }
        guard !ui.confirming else { return .failed("Glide was waiting for another answer") }
        return await withCheckedContinuation { done in
            askStep = done
            stepsAskedModel = true
            ChatLog.shared.asked(words)
            startAgent(agent, words, context: TaskRunner.context(output), newTask: true)
        }
    }

    @MainActor private func askEnded(_ answer: TaskRunner.Answer) {
        let done = askStep
        askStep = nil
        done?.resume(returning: answer)
    }

    /// A saved task with steps of its own.
    @MainActor private func runSteps(of task: SavedTask, askedAs request: String) {
        guard !working, scriptTask == nil else { return ui.flash("Finish the current task first", seconds: 4) }
        guard Power.saved.assistantActive() else { return ui.flash("Glide is off. \(Shortcuts.turnOnHint)", seconds: 3) }
        if dictating { endDictation("Dictation is off.") }
        ChatLog.shared.asked(task.name)
        idleTimer?.invalidate()
        cancelledByUser = false
        working = true
        ui.showWorking(task.name)
        let system = nativeSystem()
        let actions = TaskRunner.Actions(
            confirm: { [ui] in await ui.confirm($0) },
            open: { target in
                let result = await NativeExecutor(system: system).run(.open(target: target))
                return result.ok ? nil : result.message
            },
            terminal: { await TaskRunner.openInTerminal($0, in: $1) },
            progress: { [weak self] in self?.ui.showWorking($0) },
            ask: { [weak self] words, output in
                // The mark keeps a task started hands-free from being permitted anything by its words.
                let mark = ["(spoken) ", "(heard hands-free) "].first { request.hasPrefix($0) } ?? ""
                return await self?.askModel(mark + words, output: output) ?? .stopped
            })
        scriptTask = Task { @MainActor in
            let overheard = request.hasPrefix("(heard hands-free)")
            let outcome = await TaskRunner.run(task, askFirst: overheard, unrestricted: Prefs.unrestricted && !overheard, actions: actions)
            stepsEnded(task, outcome)
        }
    }

    @MainActor private func stepsEnded(_ task: SavedTask, _ outcome: TaskRunner.Outcome) {
        scriptTask = nil
        ui.cancelConfirm()
        working = false
        // After a last Ask step the model's reply is on screen and in the chat, and is left there.
        let replied = if case .done = outcome { task.steps.last?.kind == .ask } else { false }
        let message: String
        switch outcome {
        case .done(let line):
            message = line.isEmpty ? "Done: \(task.name)" : "\(task.name): \(line)"
            if !replied {
                ui.hide()
                ui.flash(message, seconds: 4)
            }
        case .failed(let why):
            message = why
            ui.hide()
            ui.showCard(why)
        case .stopped:
            message = "Stopped."
            ui.hide()
            ui.flash(message, seconds: 2)
        }
        // An Ask step's reply closed the chat turn, so how the rest went needs one of its own.
        if stepsAskedModel, !replied { ChatLog.shared.asked(task.name) }
        stepsAskedModel = false
        ChatLog.shared.ended(.replied(message))
        stopStreamWhenIdle()
        if let next = afterStop {
            afterStop = nil
            run(next.text, attachments: next.pictures)
        } else if !cancelledByUser, requests.count > 0 {
            // A beat, so the result can be read first, as after any task.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.working, !self.cancelledByUser, let next = self.requests.next(after: message) else { return }
                    self.run(next)
                }
            }
        }
    }

    /// Off the main thread: the Keychain can wait on a system prompt.
    private func loadTaskKey() {
        guard SavedTasks.shared.locked, !loadingTaskKey else { return }
        loadingTaskKey = true
        DispatchQueue.global(qos: .userInitiated).async {
            let key = TaskKey.keychain()
            DispatchQueue.main.async { [weak self] in
                self?.loadingTaskKey = false
                SavedTasks.shared.unlock(key)
            }
        }
    }

    /// A saved task that was changed outside Glide runs only after the user has read it.
    @MainActor private func askToTrust(_ task: SavedTask) {
        ui.restore(working: working)
        guard !SavedTasks.shared.locked else {
            loadTaskKey()
            return ui.flash("Glide can't reach your Keychain yet. Try the task again in a moment.", seconds: 5)
        }
        // A new card answers an open one with No, and a task in progress would do the same to this one.
        guard !ui.confirming, !working, scriptTask == nil else { return ui.flash("Finish the current task first", seconds: 3) }
        if let problem = task.problem {
            return ui.flash("“\(task.name)” was changed outside Glide and can't run. \(problem)", seconds: 8)
        }
        // All of every step: what the user can't see, they can't allow.
        let card = task.card("“\(task.name)” was changed outside Glide. Allow it?")
        guard card.count <= SavedTask.cardLimit else {
            return ui.flash("“\(task.name)” was changed outside Glide. Check it in Settings: choose Edit.", seconds: 8)
        }
        Task { @MainActor in
            guard await ui.confirm(card) else { return }
            SavedTasks.shared.approve(task)
            ui.flash("Allowed. Run it again", seconds: 3)
        }
    }

    @MainActor private func run(_ text: String, attachments: [Attachment] = [], allowInstant: Bool = true, alreadyInChat: Bool = false) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var allowInstant = allowInstant
        if attachments.isEmpty, !ui.confirming, let on = DoNotInterrupt.command(text) {
            ui.restore(working: working)
            return setDoNotInterrupt(on)
        }
        // A saved task by name: its own words go to the model, fresh, and through the same checks.
        let saved = ui.confirming ? nil : SavedTasks.shared.match(text)
        let savedTask = saved != nil
        if let saved {
            guard SavedTasks.shared.isTrusted(saved) else { return askToTrust(saved) }
            // A task that only asks Glide something is an ordinary request.
            if saved.steps.map(\.kind) != [.ask] { return runSteps(of: saved, askedAs: text) }
            text = SavedTasks.text(for: saved, askedAs: text)
            allowInstant = false
        }
        // Only a spoken request was begun with the pointer where the user meant; it is used once.
        let spoken = text.hasPrefix("(spoken)") || text.hasPrefix("(heard hands-free)")
        let pointedAt = spoken ? requestPointer : nil
        requestPointer = nil
        // Pictures need the model: a shortcut that opens an app would drop them.
        allowInstant = allowInstant && attachments.isEmpty
        guard !text.isEmpty, let agent else {
            ui.restore(working: working)
            return
        }
        guard Power.saved.assistantActive() else {
            ui.restore(working: false)
            ui.flash("Glide is off. \(Shortcuts.turnOnHint)", seconds: 3)
            return
        }
        // The task is paused on the card, so an answer must reach the card or nothing moves.
        if ui.confirming, attachments.isEmpty, let reply = ConfirmReply(spokenText(text)) {
            if reply == .yes, text.hasPrefix("(heard hands-free)") {
                ui.flash("Click Do it, or hold \(shortcut.label) and say yes", seconds: 5)
            } else {
                ui.restore(working: true)
                ui.answer(reply == .yes)
            }
            return
        }
        // Nothing else runs beside a task's own steps: there is no agent task for it to join.
        if scriptTask != nil, askStep == nil {
            if attachments.isEmpty { requests.add(text) } else { afterStop = (text, attachments) }
            return ui.flash("Got it. I'll do this next: \(spokenText(text))", seconds: 4)
        }
        if working, stopping {
            // It would join the task being stopped, and be lost or run with nothing on screen to stop it.
            afterStop = (text, attachments)
            return
        }
        // A task and dictation must not both be typing.
        if dictating { endDictation("Dictation is off.") }
        // A request that fell through from a shortcut is already in the chat.
        if !alreadyInChat, allowInstant || !attachments.isEmpty || savedTask { ChatLog.shared.asked(text, attachments: attachments) }
        // A shortcut is a short command; matching a pasted page against them only stalls the window.
        if allowInstant, !working, text.utf8.count <= 2000 {
            let command = Instant.match(text)
            let action = command == nil ? NativeParser.parse(text) : nil
            RequestStart.begin(text, working: working, action: action, gate: safety)
            if let command {
                switch command {
                case .open(let target), .web(let target): runNative(.open(target: target), otherwise: text)
                default: runInstant(command, otherwise: text)
                }
                return
            }
            if let action {
                runNative(action, otherwise: text)
                return
            }
            if let steps = Routines.shared.steps(for: text) {
                replay(steps, otherwise: text)
                return
            }
        }
        startAgent(agent, text, attachments: attachments, pointer: pointedAt)
    }

    /// Gives `text` to the model. `context` goes with it without being the user's words: the safety gate and
    /// everything else that reads the request see `text` only. While Glide is working, `text` joins that task unless
    /// `newTask` says it is one of its own.
    @MainActor private func startAgent(_ agent: Agent, _ text: String, context: String = "", attachments: [Attachment] = [],
                                       pointer pointedAt: CGPoint? = nil, newTask: Bool = false) {
        let fresh = newTask || !working
        AutoScroller.shared.stop()
        safety.begin(request: text, joining: !fresh)
        patience.start()
        if fresh {
            Routines.shared.begin(text)
            lastStep = nil
            stuckMessage = nil
            cancelledByUser = false
            currentTask = text
            taskBegan = Date()
            gate.workingOn(text)
        }
        idleTimer?.invalidate()
        if fresh { ui.beginTask() }
        working = true
        ui.showWorking("On it")
        // The permissions window activates Glide; keys must go to the user's app, not to us.
        if NSApp.isActive { NSApp.deactivate() }
        // Anything but yes or no closes the card, once the words are there for the agent to read.
        agent.send(text + context, attachments: attachments, pointer: pointedAt, written: ui.confirming ? { [weak self] in self?.ui.cancelConfirm() } : nil)
    }

    @MainActor private func runInstant(_ command: InstantCommand, otherwise text: String) {
        idleTimer?.invalidate()
        if NSApp.isActive { NSApp.deactivate() }
        ui.restore(working: false)
        let began = Date()
        Task { @MainActor in
            do {
                try await Instant.run(command, on: desktop)
                logLocal(lane: "instant", began: began)
                if case .scroll(let dy) = command { ScrollMemoryStore.shared.note(dy) } else { ScrollMemoryStore.shared.clear() }
                ChatLog.shared.ended(.replied("Done"))
                stopStreamWhenIdle()
            } catch {
                run(text, allowInstant: false)
            }
        }
    }

    /// Only finished no-model requests are logged here; one that falls through to the agent is logged by the agent.
    private func logLocal(lane: String, began: Date) {
        let row = MetricsBuilder.local(lane: lane, began: began, now: Date(), ok: true)
        Task.detached(priority: .utility) { MetricsLog.append(row) }
    }

    /// Keys and clicks from a spoken command pass the same gate and confirmation card as the agent's.
    @MainActor private func nativeSystem() -> LiveSystem {
        LiveSystem(desktop: desktop, gate: safety, ask: { [ui] in await ui.confirm(ConfirmText.clean($0)) })
    }

    /// Opens, finds or switches something through the OS in one step. If that fails, the agent takes the request.
    @MainActor private func runNative(_ action: NativeAction, otherwise text: String) {
        idleTimer?.invalidate()
        if NSApp.isActive { NSApp.deactivate() }
        ui.restore(working: false)
        let began = Date()
        Task { @MainActor in
            let result = await NativeExecutor(system: nativeSystem()).run(action)
            guard result.ok else { return run(text, allowInstant: false) }
            logLocal(lane: "native", began: began)
            if result.detail.isEmpty { ui.flash(result.message, seconds: 2.5) } else { ui.showCard(result.text) }
            ChatLog.shared.ended(.replied(result.text))
            stopStreamWhenIdle()
        }
    }

    // MARK: Early steps while push-to-talk is held

    @MainActor private var earlyAllowed: Bool {
        Prefs.earlyActions && Power.saved.assistantActive() && !working && !stopping && !dictating && !ui.confirming && !hold.on
    }

    @MainActor private func heardPartial(_ partial: String) {
        earlyTimer?.invalidate()
        guard earlyAllowed else { return }
        runEarly(early.hear(partial, at: Date()))
        earlyTimer = Timer.scheduledTimer(withTimeInterval: EarlyActions.settle + 0.05, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.listening, self.earlyAllowed else { return }
                self.runEarly(self.early.hear(partial, at: Date()))
            }
        }
    }

    @MainActor private func runEarly(_ indices: [Int]) {
        let round = earlyRound
        for i in indices {
            let before = earlyChain
            earlyChain = Task { @MainActor in
                // Cancelling the last step in the chain reaches the one still running.
                await withTaskCancellationHandler { await before?.value } onCancel: { before?.cancel() }
                guard round == earlyRound else { return }
                guard early.mayRun(i), earlyAllowed else { return early.mark(i, ok: false) }
                if NSApp.isActive { NSApp.deactivate() }
                let ok = await perform(early.steps[i].command)
                if round == earlyRound { early.mark(i, ok: ok) }
            }
        }
    }

    @MainActor private func perform(_ command: InstantCommand) async -> Bool {
        switch command {
        case .open(let target), .web(let target):
            return await NativeExecutor(system: nativeSystem()).run(.open(target: target)).ok
        default:
            do {
                try await Instant.run(command, on: desktop)
                return true
            } catch {
                VoiceLog.add("Early step failed: \(error.localizedDescription)")
                return false
            }
        }
    }

    /// Esc or Stop while early steps are queued or running: the running one is cancelled and nothing more runs.
    @MainActor private func cancelEarly() {
        guard !early.steps.isEmpty, !early.cancelled else { return }
        early.cancel()
        earlyChain?.cancel()
    }

    /// Runs what is left of a request whose start already ran while it was spoken. False when nothing ran early.
    @MainActor private func finishEarly(_ heard: String) async -> Bool {
        earlyTimer?.invalidate()
        defer {
            early = EarlyActions()
            earlyRound += 1
        }
        guard !early.steps.isEmpty else { return false }
        if earlyAllowed { runEarly(early.finish(heard)) }
        await earlyChain?.value
        if early.cancelled {
            ui.restore(working: working)
            ui.flash("Stopped", seconds: 2)
            stopStreamWhenIdle()
            return true
        }
        guard early.ranAny else { return false }
        ChatLog.shared.asked("(spoken) " + heard)
        for step in early.steps where step.state == .done { ChatLog.shared.step(step.text) }
        let rest = early.request(final: heard) { Instant.match($0) != nil || NativeParser.parse($0) != nil }
        guard let rest else {
            ui.restore(working: false)
            ui.flash("Done", seconds: 2)
            ChatLog.shared.ended(.replied("Done"))
            stopStreamWhenIdle()
            return true
        }
        run("(spoken) " + rest, alreadyInChat: true)
        return true
    }

    /// Does what this request has needed the last two times. If any step fails, the agent takes it from there.
    @MainActor private func replay(_ steps: [Routines.Step], otherwise text: String) {
        idleTimer?.invalidate()
        if NSApp.isActive { NSApp.deactivate() }
        ui.restore(working: false)
        Task { @MainActor in
            do {
                try await desktop.followPointer()
                _ = try await desktop.frame()
                for step in steps {
                    try await desktop.perform(step.action)
                    await desktop.settle()
                }
                ui.flash("Done", seconds: 2)
                ChatLog.shared.ended(.replied("Done"))
                stopStreamWhenIdle()
            } catch {
                Routines.shared.forget(text)
                run(text, allowInstant: false)
            }
        }
    }

    private func stopStreamWhenIdle() {
        idleTimer?.invalidate()
        // The stream stays up briefly for follow-ups, then stops so nothing records while idle.
        idleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            self?.desktop.stop()
        }
    }

    @MainActor private func stopTask(by reason: String) {
        cancelEarly()
        resumeAfterYield()
        if working, reason != "stuck" { NSSound(named: "Pop")?.play() }
        ui.cancelConfirm()
        Speaker.shared.stop()
        // During an Ask step the model's task is stopped below like any other, and no further step runs.
        if let scriptTask, reason != "stuck" {
            scriptTask.cancel()
            if askStep == nil {
                cancelledByUser = true
                requests.clear()
                afterStop = nil
                return
            }
        }
        guard working else {
            requests.clear()
            calm.on = false
            ui.hide()
            return
        }
        safety.halt()
        // Stopping by hand means "leave it"; a task that got stuck says nothing about the requests behind it.
        if reason != "stuck" {
            cancelledByUser = true
            requests.clear()
        }
        ui.showWorking("Stopping")
        ChatLog.shared.stopRequested()
        stopping = true
        agent?.stop(by: reason)
        stopTimer?.invalidate()
        // Whatever is hung (the screen capture, the model's process), Stop always ends the task.
        stopTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.working, self.stopping else { return }
                self.agent?.reset(forgetting: false)
                self.handle(.stopped(byAgent: false))
            }
        }
    }

    /// A one-time tip, after the reply has had a moment on screen. Not during the guide, which teaches the same.
    @MainActor private func showTipSoon(spoken: Bool) {
        Prefs.tasksFinished += 1
        guard Prefs.guideDone, let tip = Tips.next(spoken: spoken, finished: Prefs.tasksFinished, shown: Prefs.tipsShown) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.working, !self.listening, !self.typing.busy, !self.ui.confirming, !Speaker.shared.speaking else { return }
                Prefs.tipsShown.insert(tip)
                self.ui.flash(tip, seconds: 5)
            }
        }
    }

    /// A question, or a long job, finished while the user was in another app: the card may have been missed.
    @MainActor private func notifyIfMissed(_ text: String) {
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty, !cancelledByUser, !NSApp.isActive, Bundle.main.bundleIdentifier != nil,
              reply.hasSuffix("?") || Date().timeIntervalSince(taskBegan) > 20 else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Glide"
            content.body = String(reply.prefix(140))
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    @MainActor private func handle(_ event: AgentEvent) {
        // No agent task runs beside a saved task's own steps, so anything arriving now is a late one.
        if (scriptTask != nil && askStep == nil) || FinishGuard.isStale(event, working: working, stopping: stopping) { return }
        let agentStopped = if case .stopped(byAgent: true) = event { true } else { false }
        let event = FinishGuard.ending(event)
        var ending = ""
        var answer = TaskRunner.Answer.done
        if case .finished(let text) = event {
            Routines.shared.end(succeeded: !cancelledByUser && !agentStopped && stuckMessage == nil && !text.hasSuffix("?"))
        } else if case .failed = event {
            Routines.shared.end(succeeded: false)
        }
        switch event {
        case .said(let text):
            if working {
                patience.stepped()
                ChatLog.shared.step(text, said: true)
            }
            return
        case .working(let what):
            if working {
                lastStep = what
                ChatLog.shared.step(what)
                ui.showWorking(what)
                pointer.say(what)
            }
            return
        case .tool(let id, let what, let command):
            if working {
                lastStep = what
                ChatLog.shared.toolStarted(id: id, what: what, command: command)
                let step = planner.isRunning ? planner.snapshot?.label : nil
                ui.showWorking(step.map { "\($0): \(what)" } ?? what)
                pointer.say(what)
            }
            return
        case .toolEnded(let id, let failed, let output):
            if working { ChatLog.shared.toolEnded(id: id, failed: failed, output: output) }
            return
        case .live(let thinking, let text):
            if working { ChatLog.shared.streamed(thinking: thinking, text: text) }
            return
        case .plan(let entries):
            if working { ChatLog.shared.planned(entries) }
            return
        case .stopped:
            return  // turned into a finish by `FinishGuard.ending` above
        case .retrying(let line):
            if working, !stopping {
                ChatLog.shared.retrying(line)
                ui.showWorking(line)
            }
            return
        case .finished(let text):
            let wasStuck = stuckMessage != nil
            let text = stuckMessage ?? text
            stuckMessage = nil
            ending = text
            if cancelledByUser || agentStopped {
                answer = .stopped
            } else if wasStuck || ModelTier.gaveUp(text) {
                answer = .failed(text)
            } else if text.hasSuffix("?") {
                answer = .question
            }
            ChatLog.shared.ended(.replied(text))
            pointer.hide()
            // The docked chat already shows the reply; a card on top of it would say it twice.
            ui.finishTask(chat?.isVisible == true ? "" : text, cancelled: cancelledByUser || wasStuck || agentStopped)
            notifyIfMissed(text)
            // So the hands-free filter lets the answer to a question through.
            gate.glideSaid(text)
            // Never over an open microphone: the reply would end up in what is being said.
            if !cancelledByUser, !listening, !typing.busy, let line = Speaker.line(for: text, request: currentTask, acted: lastStep != nil, enabled: Prefs.speakReplies) {
                Speaker.shared.speak(line)
            }
            if !cancelledByUser { showTipSoon(spoken: currentTask?.hasPrefix("(spoken)") == true) }
        case .failed(let why):
            planner.pause()
            stuckMessage = nil
            answer = .failed(why)
            ChatLog.shared.ended(.failed(why))
            pointer.hide()
            ui.cancelConfirm()
            ui.showCard(why)
            ui.hide()
        }
        // A question left open belongs to the task that just ended.
        ui.cancelConfirm()
        if hold.on { hold.release(); yieldTimer?.invalidate(); yieldTimer = nil; patience.resume() }
        stopTimer?.invalidate()
        // A saved task's later steps still run, so Stop, Esc and Power keep reaching them.
        if askStep == nil { working = false }
        stopping = false
        currentTask = nil
        gate.workingOn(nil)
        patience.end()
        safety.end()
        stopStreamWhenIdle()
        // The task's next steps come before anything queued.
        if askStep != nil { return askEnded(answer) }
        if let next = afterStop {
            afterStop = nil
            run(next.text, attachments: next.pictures)
            return
        }
        if !cancelledByUser, requests.count > 0 {
            // A beat, so the result of the last task can be read before the next one takes over the bar.
            // The request stays in the queue until then, where Stop and New conversation can still drop it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.working, !self.cancelledByUser, let request = self.requests.next(after: ending) else { return }
                    self.run(request)
                }
            }
        }
    }

    // MARK: Hotkey: tap to type, hold to talk

    private func installHotKey() {
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let event, let data else { return noErr }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(data).takeUnretainedValue()
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let action = GlideAction.from(hotKeyID: id.id)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let action {
                        if pressed { delegate.perform(action) }
                    } else if pressed {
                        delegate.hotKeyDown()
                    } else {
                        delegate.hotKeyUp()
                    }
                }
            }
            return noErr
        }, 2, &specs, me, nil)
        // One message for every key another app already holds.
        var taken = GlideAction.allCases.filter { !bind($0) }.compactMap { Shortcuts.label($0) }
        if Power.saved.assistantActive(), !register(shortcut) {
            askKeyWarned = true
            taken.insert(shortcut.label, at: 0)
        }
        guard !taken.isEmpty else { return }
        let message = "\(ListFormatter.localizedString(byJoining: taken)) \(taken.count == 1 ? "is" : "are") already used by another app. Change it in Settings > General."
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.ui.flash(message, seconds: 8) }
        }
    }

    private var shortcut: Shortcut {
        get {
            let d = UserDefaults.standard
            guard let label = d.string(forKey: "shortcutLabel") else {
                return Shortcut(code: UInt32(kVK_Space), modifiers: UInt32(optionKey), label: "⌥Space")
            }
            return Shortcut(code: UInt32(d.integer(forKey: "shortcutCode")), modifiers: UInt32(d.integer(forKey: "shortcutModifiers")), label: label)
        }
        set {
            let d = UserDefaults.standard
            d.set(Int(newValue.code), forKey: "shortcutCode")
            d.set(Int(newValue.modifiers), forKey: "shortcutModifiers")
            d.set(newValue.label, forKey: "shortcutLabel")
        }
    }

    /// Makes the key for this action match what is saved. False when another app already has it.
    @discardableResult private func bind(_ action: GlideAction) -> Bool {
        if let old = actionKeys[action] { UnregisterEventHotKey(old) }
        actionKeys[action] = nil
        takenKeys.remove(action)
        HealthCheck.bindFailures.remove(action.rawValue)
        guard let s = Shortcuts.shortcut(for: action) else { return true }
        var ref: EventHotKeyRef?
        guard RegisterEventHotKey(s.code, s.modifiers, EventHotKeyID(signature: 0x474C4944, id: action.hotKeyID),
                                  GetApplicationEventTarget(), 0, &ref) == noErr, let ref else {
            takenKeys.insert(action)
            HealthCheck.bindFailures.insert(action.rawValue)
            return false
        }
        actionKeys[action] = ref
        return true
    }

    @MainActor private func perform(_ action: GlideAction) {
        let power = Power.saved
        let live = power.main && !power.paused()
        // Only the main switch works while Glide is off.
        guard action == .toggleGlide || live else {
            ui.flash("Glide is off. \(Shortcuts.turnOnHint)", seconds: 3)
            return
        }
        switch action {
        case .toggleGlide: setPower(power.toggledAll())
        case .stopTask: if working { stopTask(by: "shortcut") }
        case .pauseTask:
            guard working else { return }
            if hold.on { resumeAfterYield() } else { yieldToUser(auto: false) }
        case .openChat: showChat()
        case .typeRequest: if power.assistantActive() { ui.showInput() }
        case .newChat: newConversation()
        case .toggleHandsFree: setHandsFree(!Prefs.handsFree)
        case .toggleAssistant:
            var next = power
            next.assistant.toggle()
            setPower(next)
        case .toggleVoiceTyping:
            var next = power
            next.dictation.toggle()
            setPower(next)
        case .pauseHour:
            setPower(Power(assistant: power.assistant, dictation: power.dictation, pausedUntil: Date().addingTimeInterval(3600)))
        case .stopSpeaking: Speaker.shared.stop()
        case .skipSpeech: Speaker.shared.skip()
        case .markArea: if power.assistantActive() { markArea() }
        case .toggleDoNotInterrupt: setDoNotInterrupt(!calm.on)
        }
    }

    /// Asks for a key combination. Nil if cancelled.
    @MainActor private func capture(_ message: String, _ info: String) -> Shortcut? {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        var picked: Shortcut?
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { return event }
            guard let s = Shortcut(event: event) else {
                NSSound.beep()
                return nil
            }
            picked = s
            NSApp.abortModal()
            return nil
        }
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        if let monitor { NSEvent.removeMonitor(monitor) }
        alert.window.orderOut(nil)
        NSApp.deactivate()
        return picked
    }

    @MainActor private func chooseShortcut(for action: GlideAction) {
        // Released first, so pressing the current combination is recorded instead of firing.
        if let old = actionKeys[action] { UnregisterEventHotKey(old) }
        actionKeys[action] = nil
        defer { settings?.model.tick += 1; menuModel.tick += 1 }
        guard let picked = capture("Press the keys for “\(action.title)”",
                                   "Use ⌘, ⌥ or ⌃ with another key (like ⌃⌥C), or a single F key.") else {
            bind(action)
            return
        }
        if let owner = Shortcuts.owner(of: picked, besides: action, askKey: shortcut) {
            bind(action)
            ui.flash("\(picked.label) already does “\(owner)”. Pick another.", seconds: 5)
            return
        }
        let before = Shortcuts.shortcut(for: action)
        Shortcuts.set(picked, for: action)
        if bind(action) {
            ui.flash("\(picked.label) now: \(action.title)", seconds: 3)
        } else {
            Shortcuts.set(before, for: action)
            bind(action)
            ui.flash("\(picked.label) is taken by another app. Pick another.", seconds: 5)
        }
    }

    @MainActor private func clearShortcut(for action: GlideAction) {
        Shortcuts.set(nil, for: action)
        bind(action)
        settings?.model.tick += 1
        menuModel.tick += 1
    }

    private func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    private func register(_ s: Shortcut) -> Bool {
        unregister()
        let ok = RegisterEventHotKey(s.code, s.modifiers, EventHotKeyID(signature: 0x474C4944, id: 1),
                                     GetApplicationEventTarget(), 0, &hotKey) == noErr
        if ok { HealthCheck.bindFailures.remove(HealthCheck.askKeyID) } else { HealthCheck.bindFailures.insert(HealthCheck.askKeyID) }
        return ok
    }

    @objc private func changeShortcut() {
        MainActor.assumeIsolated {
            // The current shortcut is released first, so pressing it here is recorded instead of firing.
            unregister()
            let alert = NSAlert()
            alert.messageText = "Press the keys you want to hold"
            alert.informativeText = "Use ⌘, ⌥ or ⌃ with another key (like ⌃Space), or a single F key (like F5)."
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            var picked: Shortcut?
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if event.keyCode == 53 { return event }
                guard let s = Shortcut(event: event) else {
                    NSSound.beep()
                    return nil
                }
                picked = s
                NSApp.abortModal()
                return nil
            }
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            if let monitor { NSEvent.removeMonitor(monitor) }
            alert.window.orderOut(nil)
            NSApp.deactivate()
            defer { settings?.model.tick += 1 }
            if let picked, register(picked) {
                shortcut = picked
                ui.flash("Hold \(picked.label) to talk, tap it to type", seconds: 4)
            } else {
                _ = register(shortcut)
                if let picked { ui.flash("\(picked.label) is taken by another app. Kept \(shortcut.label).", seconds: 6) }
            }
            // Switched off, Glide must not hold the keys.
            if !Power.saved.assistantActive() { unregister() }
        }
    }

    @MainActor private func hotKeyDown() {
        releasedByWatchdog = false
        guard holdTimer == nil, !listening, Power.saved.assistantActive() else { return }
        // Right Option is also the Option in ⌥Space.
        typing.makeWay()
        Speaker.shared.stop()
        requestPointer = Pointing.capture()
        let busy = working
        Task { busy ? try? await desktop.start() : try? await desktop.followPointer() }
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.startListening() }
        }
    }

    @MainActor private func hotKeyUp() {
        releaseTimer?.invalidate()
        // The real release, arriving after the watchdog already ended the recording.
        if releasedByWatchdog {
            releasedByWatchdog = false
            return
        }
        holdTimer?.invalidate()
        holdTimer = nil
        // Pressing the key starts the screen capture; a request that is sent cancels this timer.
        if !working { stopStreamWhenIdle() }
        if listening {
            // Talking from Chat sends the pictures waiting there, as the send button would.
            let fromChat = chatVoice?.listening == true
            listening = false
            ui.showListening("…")
            let released = ContinuousClock.now
            Task { @MainActor in
                let heard = await voice.finish()
                let transcribedAt = ContinuousClock.now
                resumeHandsFree()
                let handled = heard.isEmpty ? false : await finishEarly(heard)
                if heard.isEmpty {
                    ui.restore(working: working)
                    ui.flash(voice.whyNothing, seconds: voice.whyNothing.count > 40 ? 8 : 2)
                } else if !handled {
                    run("(spoken) " + heard, attachments: fromChat ? chat?.draft.takePictures() ?? [] : [])
                    VoiceLog.add(SpeechTiming.key(transcribed: released.duration(to: transcribedAt), submitted: transcribedAt.duration(to: .now)))
                }
            }
        } else {
            ui.toggleInput(working: working)
        }
    }

    /// The talk button in the chat window: tap to start, tap again to send.
    @MainActor private func toggleChatVoice() {
        guard let chatVoice else { return }
        // The pointer is on Chat while talking there; an earlier press of the hotkey must not lend its position.
        requestPointer = nil
        if chatVoice.listening {
            hotKeyUp()
            return
        }
        guard !listening, !typing.busy, Power.saved.assistantActive() else {
            ui.flash(Power.saved.assistantActive() ? "The microphone is busy. Try again in a moment" : "Glide is off. \(Shortcuts.turnOnHint)", seconds: 3)
            return
        }
        Speaker.shared.stop()
        listener.stop()
        do {
            try voice.start { [weak self] partial in
                guard let self, self.listening else { return }
                self.chatVoice?.partial = partial
            }
            // No key is held here, so a release still owed from an earlier press must not swallow the send.
            releasedByWatchdog = false
            listening = true
            chatVoice.listening = true
        } catch {
            resumeHandsFree()
            ui.flash(error.localizedDescription, seconds: 6)
        }
    }

    /// Closing the window or pressing cancel drops the recording; only the send button sends it.
    @MainActor private func cancelChatVoice() {
        guard listening else { return }
        listening = false
        voice.cancel()
        resumeHandsFree()
    }

    @MainActor private func startListening() {
        holdTimer = nil
        // Push-to-talk owns the microphone while the key is down.
        listener.stop()
        early = EarlyActions()
        earlyRound += 1
        do {
            try voice.start { [weak self] partial in
                guard let self, self.listening else { return }
                self.ui.showListening(partial)
                self.heardPartial(partial)
            }
            listening = true
            ui.showListening("Listening")
            watchForLostRelease()
        } catch {
            resumeHandsFree()
            ui.flash(error.localizedDescription, seconds: 5)
        }
    }

    /// macOS sometimes never delivers the key release, which would leave the microphone open for good.
    @MainActor private func watchForLostRelease() {
        let modifiers = shortcut.event.1
        guard !modifiers.isEmpty else { return }
        var missing = 0
        releaseTimer?.invalidate()
        releaseTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.listening else { return timer.invalidate() }
                let held = !CGEventSource.flagsState(.hidSystemState).intersection(modifiers).isEmpty
                missing = held ? 0 : missing + 1
                guard missing >= 3 else { return }
                self.hotKeyUp()
                self.releasedByWatchdog = true
            }
        }
    }

    // MARK: Esc twice stops

    private func installEscapeMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53,
                  event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid())
            else { return }
            MainActor.assumeIsolated {
                if !self.working { self.cancelEarly() }
                // An Esc that answers a confirmation is a No, not a pause.
                guard self.working, !ConfirmKeyCapture.owns(event) else { return }
                // Paused: Esc ends the task. Acting: one Esc pauses it, and the bar shows that it did.
                // A command can't be paused, so one Esc ends a task's own steps.
                if (self.scriptTask != nil && self.askStep == nil) || self.hold.on || Date().timeIntervalSince(self.lastEscape) < 0.8 {
                    self.stopTask(by: "escape")
                } else if self.safety.interruptible {
                    self.yieldToUser(auto: false)
                }
                self.lastEscape = Date()
            }
        }
    }

    // MARK: Menus

    private func installMenus() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: "Glide")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        menuModel.setPower = { [weak self] power in MainActor.assumeIsolated { self?.setPower(power) } }
        menuModel.setHandsFree = { [weak self] on in MainActor.assumeIsolated { self?.setHandsFree(on) } }
        func closing(_ action: @escaping @MainActor (AppDelegate) -> Void) -> () -> Void {
            { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.popover?.performClose(nil)
                    action(self)
                }
            }
        }
        menuModel.openChat = closing { $0.showChat() }
        menuModel.typeRequest = closing { $0.ui.showInput() }
        menuModel.newConversation = closing { $0.newConversation() }
        menuModel.openSettings = closing { $0.showSettings(.general) }
        menuModel.quit = closing { _ in NSApp.terminate(nil) }
        menuModel.report = closing { app in
            app.ui.flash("Preparing the report…", seconds: 10)
            DispatchQueue.global(qos: .userInitiated).async { [weak app] in
                let zip = Diagnostics.save("report")
                DispatchQueue.main.async {
                    guard let zip else {
                        app?.ui.flash("Couldn't save the report", seconds: 5)
                        return
                    }
                    // Every earlier report goes too: the freeze being reported is usually one of those.
                    NSWorkspace.shared.activateFileViewerSelecting([zip])
                    app?.ui.flash("Send the zip files in this folder", seconds: 8)
                }
            }
        }
        menuModel.stop = closing { $0.stopTask(by: "menu") }
        menuModel.showGuide = closing { $0.showGuide(again: Prefs.guideDone) }
        menuModel.thingsToTry = closing { app in
            ChatExamples.shared.shown = true
            app.showChat()
        }
        menuModel.shortcuts = closing { $0.showSettings(.general, scrollTo: "shortcuts") }
        menuModel.checkEverything = closing { app in
            app.showSettings(.permissions)
            app.settings?.model.checkNow += 1
        }
        menuModel.runSaved = { [weak self] task in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.popover?.performClose(nil)
                // A name sent while a question is open would be read as its answer, and its words as the request.
                guard !self.ui.confirming else { return self.ui.flash("Answer Glide's question first", seconds: 3) }
                // The menu greys its button out; Settings has one too.
                guard Power.saved.assistantActive() else { return self.ui.flash("Glide is off", seconds: 3) }
                self.run(task.name)
            }
        }
        menuModel.doNotInterrupt = { [weak self] in MainActor.assumeIsolated { self?.calm.on ?? false } }
        menuModel.setDoNotInterrupt = { [weak self] on in MainActor.assumeIsolated { self?.setDoNotInterrupt(on) } }
        menuModel.editSaved = closing { $0.showSettings(.general, scrollTo: "saved") }
        menuModel.status = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.working, let task = self.currentTask else { return nil }
                return "Working on: " + String(task.prefix(40))
            }
        }

        // An accessory app has no Edit menu, and without one ⌘V and ⌘A do nothing in the input field.
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    @objc private func togglePanel() {
        MainActor.assumeIsolated {
            if let popover, popover.isShown { return popover.performClose(nil) }
            guard let button = statusItem.button else { return }
            let p = NSPopover()
            p.behavior = .transient
            p.animates = false
            let host = NSHostingController(rootView: MenuPanel(model: menuModel))
            host.sizingOptions = .preferredContentSize
            p.contentViewController = host
            popover = p
            NSApp.activate(ignoringOtherApps: true)
            // Hand the keyboard back to the app the user came from once the menu closes.
            NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: p, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, NSApp.isActive, self.chat?.isVisible != true, self.settings?.isVisible != true else { return }
                    NSApp.deactivate()
                }
            }
            p.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            p.contentViewController?.view.window?.makeKey()
        }
    }

    @MainActor private func showChat() {
        makeChat()
        chat?.show()
    }

    @MainActor private func makeChat() {
        if chat == nil {
            let talk = ChatVoice()
            talk.toggle = { [weak self] in MainActor.assumeIsolated { self?.toggleChatVoice() } }
            talk.cancel = { [weak self] in MainActor.assumeIsolated { self?.cancelChatVoice() } }
            chatVoice = talk
            chat = ChatWindow(voice: talk, send: { [weak self] text, pictures in
                                  self?.run(text, attachments: pictures)
                                  return Power.saved.assistantActive()
                              },
                              newConversation: { [weak self] in self?.newConversation() },
                              modelChanged: { [weak self] name in self?.modelChanged(to: name) },
                              stop: { [weak self] in self?.stopTask(by: "chat") })
            chat?.closedWhileWorking = { [weak self] in
                self?.ui.flash("Glide is still working. Open Chat from the menu bar to watch.", seconds: 4)
            }
            chat?.markArea = { [weak self] in self?.markArea() }
        }
    }

    /// The marked area joins the message being written in Chat, which opens to show it.
    @MainActor private func markArea() {
        makeChat()
        guard let chat else { return }
        guard chat.draft.room > 0 else {
            chat.show()
            return ui.flash("A message can carry up to \(Attachments.limit) files", seconds: 3)
        }
        guard !areaPicker.isOpen else { return }
        areaPicker.problem = { [weak self] why in self?.ui.flash(why, seconds: 5) }
        // Chat is left out of the picture, so it must not sit over what the user marks.
        let chatWasOpen = chat.isVisible
        areaPicker.closed = { [weak chat] in if chatWasOpen { chat?.show() } }
        areaPicker.start { [weak chat] picked in chat?.attach(picked.image, region: picked.rect) }
        if chatWasOpen, areaPicker.isOpen { chat.hide() }
    }

    /// `again` starts from the welcome screen, for someone who finished it before.
    @MainActor private func showGuide(again: Bool = false) {
        if guide == nil {
            let g = GuideWindow()
            g.configure = { [weak self] model in
                model.openChat = { self?.showChat() }
                model.openAISettings = { self?.showSettings(.ai) }
                model.changeShortcut = { self?.changeShortcut() }
                model.askKeyTaken = { self.map { Power.saved.assistantActive() && $0.hotKey == nil } ?? false }
                model.isListening = { self?.listening == true }
                model.turnOnVoiceTyping = {
                    guard let self else { return }
                    var next = Power.saved
                    next.dictation = true
                    next.main = true
                    next.pausedUntil = nil
                    self.setPower(next)
                }
            }
            guide = g
        }
        guide?.show(at: again ? .welcome : nil)
        menuModel.tick += 1
    }

    /// The new model takes over in a fresh session, which gets the recap of this chat.
    @MainActor private func modelChanged(to name: String) {
        agent?.refresh()
        settings?.model.tick += 1
        guard !ChatLog.shared.turns.isEmpty else { return }
        ChatLog.shared.notice("Now using \(name). It starts fresh, with a short summary of this chat.")
    }

    @objc private func newConversation() {
        MainActor.assumeIsolated {
            if working {
                let alert = NSAlert()
                alert.messageText = "Stop and start a new chat?"
                alert.informativeText = "Glide is still working. A new chat stops it and clears this chat."
                alert.addButton(withTitle: "Keep going")
                alert.addButton(withTitle: "Stop and start a new chat").hasDestructiveAction = true
                NSApp.activate(ignoringOtherApps: true)
                guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            stopStreamWhenIdle()
            ui.cancelConfirm()
            cancelledByUser = scriptTask != nil || cancelledByUser
            scriptTask?.cancel()
            agent?.reset()
            safety?.end()
            requests.clear()
            ChatLog.shared.clear()
            currentTask = nil
            gate.workingOn(nil)
            patience.end()
            // A task's commands take a moment to end; `stepsEnded` marks Glide idle once they have.
            if scriptTask == nil || askStep != nil { working = false }
            // The reset model sends no end, so the waiting steps are told here. Their result stays out of the new chat.
            stepsAskedModel = false
            askEnded(.stopped)
            calm.on = false
            stopping = false
            afterStop = nil
            pointer.hide()
            ui.hide()
            ui.flash("New chat", seconds: 2)
        }
    }

    @MainActor private func showSettings(_ tab: SettingsTab, scrollTo section: String? = nil) {
        // Tries again if the Keychain could not be read earlier, so tasks can still be saved.
        loadTaskKey()
        if settings == nil {
            let w = SettingsWindow()
            w.model.changeShortcut = { [weak self] in self?.changeShortcut() }
            w.model.resetBar = { [weak self] in MainActor.assumeIsolated { self?.ui.resetPosition() } }
            w.model.chooseShortcut = { [weak self] action in MainActor.assumeIsolated { self?.chooseShortcut(for: action) } }
            w.model.clearShortcut = { [weak self] action in MainActor.assumeIsolated { self?.clearShortcut(for: action) } }
            w.model.newConversation = { [weak self] in self?.newConversation() }
            w.model.runSaved = { [weak self] in self?.menuModel.runSaved($0) }
            w.model.improve = { [weak self] arguments in self?.improve(arguments) }
            w.model.isImproving = { [weak self] in self?.improver?.isRunning == true }
            w.model.takenKeys = { [weak self] in self?.takenKeys ?? [] }
            w.model.setHandsFree = { [weak self] on in
                MainActor.assumeIsolated { self?.setHandsFree(on) }
            }
            w.model.setPower = { [weak self] power in
                MainActor.assumeIsolated { self?.setPower(power) }
            }
            settings = w
        }
        settings?.show(tab, scrollTo: section)
    }
}

/// What a new request does before a shortcut, a spoken command or a routine runs.
/// What happens when the wait for the rest of a WAIT request runs out.
enum WaitingRest: Equatable {
    case act, waitAgain, giveUp

    static func next(talking: Bool, usual: Bool) -> WaitingRest {
        guard usual else { return .giveUp }
        return talking ? .waitAgain : .act
    }
}

enum RequestStart {
    /// A slow scroll would fight anything but its own commands. The gate starts fresh, as it does for the model, so a
    /// Stop, an unused approval or grants from the request before do not carry over. A running task keeps its gate.
    static func begin(_ text: String, working: Bool, action: NativeAction?, gate: SafetyGate, scroller: AutoScroller = .shared) {
        if case .some(.autoScroll) = action {} else { scroller.stop() }
        if !working { gate.begin(request: text) }
    }
}

/// A finish that belongs to no running task: a second one after Stop's own fallback ended the task, or a late
/// stop that would otherwise end the next task. A stop the app asked for sets `stopping`; the agent's own stops
/// (its step limit) come tagged, since the app never asked for them.
enum FinishGuard {
    static func isStale(_ event: AgentEvent, working: Bool, stopping: Bool) -> Bool {
        switch event {
        case .finished: return !working
        case .stopped(let byAgent): return !working || (!byAgent && !stopping)
        default: return false
        }
    }

    /// A stop ends the task like any other finish, with "Stopped." as its text.
    static func ending(_ event: AgentEvent) -> AgentEvent {
        if case .stopped = event { return .finished("Stopped.") }
        return event
    }
}
