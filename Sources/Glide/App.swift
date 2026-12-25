import AppKit
import AVFoundation
import Carbon.HIToolbox
import Speech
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

    /// Whether the user still holds these keys. A single F key has no modifier to look at.
    func isHeld(flags: CGEventFlags, keyDown: Bool) -> Bool {
        let modifiers = event.1
        return modifiers.isEmpty ? keyDown : !flags.intersection(modifiers).isEmpty
    }

    /// Nil for a combination that would swallow ordinary typing.
    init?(event: NSEvent) {
        let functionKeys: [Int: String] = [
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        let special: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        ]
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
    private var popoverClosed: NSObjectProtocol?
    private var chat: ChatWindow?
    private var settings: SettingsWindow?
    private var guide: GuideWindow?
    private var hotKey: EventHotKeyRef?
    private var actionKeys: [GlideAction: EventHotKeyRef] = [:]
    private var pauseTimer: Timer?
    private var holdTimer: Timer?
    /// The microphone was opened when the Ask key went down, before it is known whether this is a tap or a hold.
    private var opened: Result<Void, Error>?
    private var openedPartial = ""
    private var retryingRecording = false
    private var questionSince: Date?
    private var questionNotified = false
    /// A permission Glide needs is off, or another app holds the Ask key.
    private var needsAttention = false
    /// The AI and account the session was last told about.
    private var connection: [String] = []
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
                if oldValue, !working {
                    calm.on = false
                    guardEscape()
                }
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
            MainActor.assumeIsolated { updateIcon() }
        }
    }
    private var improver: Process?
    private var improveTimer: Timer?
    private var idleTimer: Timer?
    private var lastEscape = Date.distantPast
    /// When Esc was last seen by either way of seeing it, so that one press never counts twice.
    private var escapeSeen = Date.distantPast
    private var keyMonitor: Any?
    /// Esc as a hot key of its own, held only during a task while macOS hides keys from the monitor.
    private var escapeKey: EventHotKeyRef?
    private var escapeBlocked = false
    private var listener: Listener!
    private var typing: Dictate!
    private var handsFreeAfterDictation: DispatchWorkItem?
    private var loadingTaskKey = false
    private var scriptTask: Task<Void, Never>?
    private var stepsRunning: SavedTask?
    /// Counts the runs, so the late end of one that was given up is ignored.
    private var stepsRun = 0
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
    @MainActor private var requests = TaskQueue() {
        didSet { if ChatLog.shared.waiting != requests.waiting { ChatLog.shared.waiting = requests.waiting } }
    }
    private var cancelledByUser = false
    private var stopping = false
    /// Asked before Glide was ready, while a stop was still landing, or with files beside a task's own steps; each
    /// runs as its own task, in order.
    private var afterStop: [(text: String, pictures: [Attachment])] = []
    /// Why there will be no agent until Glide is opened again.
    private var startFailure: String?
    /// The request being done without the model. Nil once it has ended or was cancelled.
    private var localTask: Task<Void, Never>?
    /// Set while the running capture was started only by speech that may not be for Glide.
    private var speechCapture: Task<Void, Never>?
    /// Recordings being turned into text. Esc empties it, which drops their results.
    private var transcribing: [Int: EarlyRun] = [:]
    private var recordings = 0
    /// Shell, web and helper calls still running: progress the user can't be told about while they run.
    private var outsideCalls = Set<String>()
    private static let outsideWork = Set(["Bash", "WebSearch", "Agent"].map { Agent.describe($0, [:]) })
    /// The screen is locked, or another user's session is in front.
    private var locked = false
    /// When the recording that may answer a card began.
    private var talkingSince: TimeInterval = 0
    /// What was in front as the user began to ask; the next request they say or type in the box takes it.
    private var askedAt = AskedAt()
    /// The app in front before Glide's own windows.
    private var lastApp: NSRunningApplication?
    /// The last reply was a question, so a short answer is meant for Glide until then.
    private var replyWantedUntil = Date.distantPast
    private var micSilent = false
    private let areaPicker = AreaPicker()
    /// The start of a request that broke off, waiting for the rest of it.
    private var unfinished: String?
    /// The early steps of one recording. The next recording can start while this one is still being turned into text.
    /// Used on the main thread only.
    private final class EarlyRun: @unchecked Sendable {
        var actions = EarlyActions()
        var chain: Task<Void, Never>?
    }
    /// Steps of the request being spoken that already ran; new on each push-to-talk.
    private var early = EarlyRun()
    /// Early steps run one after another, in the order they were said.
    private var earlyChain: Task<Void, Never>?
    /// Looks at an unchanged partial again once it has settled.
    private var earlyWait: Task<Void, Never>?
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
                endDictation(Dictation.reason(error.localizedDescription))
            }
        }
    }

    @MainActor private func endDictation(_ message: String) {
        dictating = false
        ui.showCard(message, action: ui.settingsAction(for: message))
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
                endDictation("Dictation stopped. " + Dictation.reason(error.localizedDescription))
            }
        }
    }

    /// Glide waits and the bar says so. A pause the user asked for lasts until Resume; one caused by them using the
    /// Mac ends by itself once they have been idle a few seconds.
    @MainActor private func yieldToUser(auto: Bool, away: Bool = false) {
        // A task's own commands can't be paused.
        guard working, scriptTask == nil || askStep != nil else { return }
        let first = hold.take()
        if !auto { yieldTimer?.invalidate(); yieldTimer = nil }
        guard first else {
            // It was paused by use of the Mac, and would have gone on by itself; now it waits for Resume.
            if away { ui.showPaused(Self.pausedAway) }
            return
        }
        patience.pause()
        if !away { NSSound(named: "Tink")?.play() }
        ui.showPaused(away ? Self.pausedAway : auto ? "Paused while you use your Mac" : "Paused. Esc again to stop")
        guard auto else { return }
        yieldTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                guard Self.idleSeconds >= 3 || !self.working else { return }
                timer.invalidate()
                self.resumeAfterYield()
            }
        }
    }

    private static let pausedAway = "Paused while you were away"

    /// How long nobody has used the keyboard or mouse.
    private static var idleSeconds: Double {
        [CGEventType.keyDown, .leftMouseDown, .scrollWheel, .mouseMoved]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }

    /// Locked, asleep or another user in front: clicks and keys would land on the wrong screen, and nobody can answer.
    /// Only Resume carries on, with a fresh look at the screen first.
    @MainActor private func pauseWhileAway() {
        if ui.confirming { ui.answer(.noAnswer) }
        if !stopping { yieldToUser(auto: false, away: true) }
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
        // Anything but yes keeps the plan; "continue" or New chat decide later.
        guard await ui.confirm(ConfirmText.clean("Resume “\(goal)” (\(label.lowercased()))? Glide checks the screen first."), canChange: false) == .yes, !working else { return }
        run(plan.resumeRequest, allowInstant: false, asked: AskedAt())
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
        // Only the limit for a quiet step: the limit for the whole task still counts.
        if working, !outsideCalls.isEmpty { patience.stepped() }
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
            if !working { stopStreamWhenIdle() }
        }
        Prefs.handsFree = on
        ui.handsFree = on
        updateIcon()
        menuModel.tick += 1
        // At launch this would replace the message saying the shortcut could not be registered.
        if !on || hotKey != nil {
            ui.flash(turnedOnAssistant ? "Assistant and hands-free are on" : on ? Self.handsFreeOn : "Hands-free is off", seconds: 2.5)
        }
        settings?.model.tick += 1
    }

    @MainActor private func resumeHandsFree(retrying: Bool = true) {
        guard Prefs.handsFree, Power.saved.assistantActive(), !locked, !listening, opened == nil, !typing.busy,
              !(Speaker.shared.speaking && listener.hearsItself) else { return }
        do {
            try listener.start()
            // The first try warms the gate where it is needed; a late start has nobody else to do it.
            if retrying || !connected { gate.rearm() } else { gate.warm() }
            ui.handsFree = true
            updateIcon()
        } catch {
            VoiceLog.add("hands-free: could not start listening: \(error.localizedDescription)")
            guard retrying else {
                ui.handsFree = false
                return ui.flash(error.localizedDescription, seconds: 6)
            }
            // A microphone that just appeared or woke up is often not ready at once.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { self?.resumeHandsFree(retrying: false) }
            }
        }
    }

    @MainActor private func resumeHandsFreeSoon() {
        handsFreeAfterDictation?.cancel()
        let resume = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.resumeHandsFree() } }
        handsFreeAfterDictation = resume
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: resume)
    }

    /// Nobody at the Mac: whoever is near it must not be heard, or hear a reply.
    @MainActor private func setLocked(_ on: Bool) {
        locked = on
        guard on else { return resumeHandsFree() }
        listener.stop()
        Speaker.shared.stop()
        unfinished = nil
        dropHold()
        if listening {
            listening = false
            voice.cancel()
            ui.restore(working: working)
        }
        if dictating { endDictation("Dictation is off.") }
        pauseWhileAway()
        if !working { stopStreamWhenIdle() }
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
                ui.flash("\(shortcut.label) is already used by another app. Change it in Settings > Shortcuts.", seconds: 8)
            }
            // With no AI known to work, warming would go looking for one, which runs commands nobody asked for.
            if connected { agent?.warm() }
            resumeHandsFree()
            if listener.running, connected { gate.warm() }
        } else {
            dropHold()
            if listening {
                listening = false
                voice.cancel()
            }
            if working { stopTask(by: "switched off") }
            cancelLocal()
            dropWaiting()
            unregister()
            askKeyWarned = false
            listener.stop()
            gate.shutdown()
            agent?.rest()
            dictating = false
            unfinished = nil
            // Takes away a question card left open by the last task.
            ui.beginTask()
            if !working { stopStreamWhenIdle() }
        }
        ui.handsFree = Prefs.handsFree && power.assistantActive()
        if !power.assistantActive() { ui.dropOffCapsule() }
        checkAttention()
        updateIcon()
    }

    // MARK: The AI connection

    /// An AI was chosen, or a check found one that works. Nothing is looked for here.
    @MainActor private var connected: Bool { Connections.shared.chosen != nil }

    /// At launch, when no AI is connected: the page where one is set up, or a line for someone who skipped the guide.
    @MainActor private func askToConnect() {
        let connections = Connections.shared
        guard SetupPrompt.needed(chosen: connections.chosen, checked: connections.results[ConnectionMemory.shared.claudeNow] != nil,
                                 existingUser: ConnectionMemory.shared.isExistingUser) else { return }
        if Prefs.guideDone { return showSettings(.ai) }
        ui.flash("Glide is not connected to an AI yet. Connect one in Settings > AI.", seconds: 8)
    }

    /// A new key, account or AI: the idle session still runs on the old one.
    @MainActor private func connectionChanged() {
        let now = [Prefs.provider, Providers.connectionStamp]
        guard now != connection else { return }
        connection = now
        if Power.saved.assistantActive() { agent?.refresh() }
        settings?.model.tick += 1
    }

    /// Looked at when something may have changed, not on a timer: each permission is a question to macOS.
    @MainActor private func checkAttention() {
        let was = needsAttention
        needsAttention = !Guide.permissionsReady || HealthCheck.bindFailures.contains(HealthCheck.askKeyID)
        Diagnostics.takenKeys.withLock { [taken = HealthCheck.bindFailures] in $0 = taken }
        if needsAttention != was { updateIcon() }
    }

    /// The menu bar icon with a small mark in its corner. One colour, so macOS tints it like the others.
    private static let attentionIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            let badge = NSRect(x: 11, y: 0, width: 9, height: 9)
            NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: nil)?.draw(in: NSRect(x: 0, y: 1, width: 16, height: 16))
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSBezierPath(ovalIn: badge.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: nil)?.draw(in: badge)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Glide needs attention"
        return image
    }()

    @MainActor private func updateIcon() {
        let power = Power.saved
        let on = power.assistantActive() || power.dictationActive()
        // An open menu shows the same states as the icon.
        defer { menuModel.tick += 1 }
        if needsAttention, on, !working, !calm.on {
            statusItem.button?.image = Self.attentionIcon
            statusItem.button?.appearsDisabled = false
            return
        }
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
        let steersScroll = !busy && RequestStart.steersScroll(text)
        // Text that heard() answers by itself never reaches the model, so a guess for it would be wasted.
        let handledHere = (ui.confirming && ConfirmReply(text) != nil)
            || (!busy && (Dictation.command(text, dictating: false) == .start || Instant.match(text)?.needsNoCheck == true))
            || stopsTalking(text) || steersScroll
            || DoNotInterrupt.command(text) != nil || calm.heard(text, working: busy) != .usual
        if !handledHere {
            earlyVerdict.start(Heard(text: text, working: busy)) { [gate] in
                await gate.judge(text, working: busy, remember: false)
            }
        }
        // A capture kept for follow-ups to a task runs out as planned, whatever is said near the Mac.
        if !busy, speechCapture != nil || idleTimer?.isValid != true {
            stopStreamWhenIdle()
            speechCapture = Task { _ = try? await desktop.followPointer() }
        }
    }

    /// What was said was not for Glide, so the capture started for it ends now instead of after the idle time.
    @MainActor private func dropSpeechCapture() {
        guard let capture = speechCapture else { return }
        Task { @MainActor in
            // Stopping before the capture is up would leave it running.
            await capture.value
            guard speechCapture == capture, idleTimer?.isValid == true, !working, !listening, !dictating else { return }
            idleTimer?.invalidate()
            speechCapture = nil
            desktop.stop()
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

    private static var handsFreeOn: String {
        VoicePrefs.handsFreeNeedsName ? "Hands-free is on. Say Glide, then what you want." : "Hands-free is on. Just talk."
    }

    /// A bare "stop", "enough" or the like while Glide is talking, or just after the user cut it off.
    @MainActor private func stopsTalking(_ text: String) -> Bool {
        let words = EchoFilter.words(text).joined(separator: " ")
        let stops: Set<String> = ["stop", "stop it", "enough", "ok ok", "okay okay", "quiet", "shut up", "chup", "bas"]
        return (stops.contains(words) || SpokenWords.isStop(words)) && listener.glideSpokeRecently(within: 3)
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
        // "stop" and "faster" mean the slow scroll on screen; the AI check would not know there is one.
        if !working, RequestStart.steersScroll(utterance) {
            acted()
            unfinished = nil
            Speaker.shared.stop()
            return run("(heard hands-free) " + utterance)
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
        switch calm.on && working && RequestStart.saysStop(utterance) ? .stop : calm.heard(utterance, working: working) {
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
            guard Prefs.handsFree, Power.saved.assistantActive(), !locked, !typing.busy else { return }
            // Don't interrupt may have come on while this was being judged.
            guard calm.heard(text, working: working) == .usual else { return }
            if [.act, .next, .status, .stop, .exit].contains(verdict) { acted() }
            switch verdict {
            case .ignore:
                listener.gateIgnored()
                dropSpeechCapture()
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
                ui.showCard(requests.add("(heard hands-free) " + text) ? "Got it. I'll do this next: \(spokenText(text))" : Self.queueFull)
            case .status:
                guard working, let task = currentTask else { return run("(heard hands-free) " + text) }
                ui.showCard(statusReply(task: task, step: lastStep, seconds: Int(Date().timeIntervalSince(taskBegan)), queued: requests.count))
            case .stop:
                if working { return stopTask(by: "voice") }
                AutoScroller.shared.stop()
                cancelLocal()
                dropWaiting()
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
        p.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let settings = self.settings else { return }
                    settings.model.tick += 1
                    guard p.terminationStatus != 0, settings.isVisible else { return }
                    self.ui.flash(arguments.isEmpty ? "The review didn't finish. Try again later." : "That didn't work. Try again later.", seconds: 5)
                }
            }
        }
        do {
            try p.run()
            improver = p
            UserDefaults.standard.set(Self.today, forKey: "improvedOn")
        } catch {
            VoiceLog.add("improve.py did not start: \(VoiceLog.describe(error))")
            MainActor.assumeIsolated {
                guard settings?.isVisible == true else { return }
                ui.flash("The review could not start on this Mac. Try again later.", seconds: 5)
            }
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

    private func observe(_ name: Notification.Name, in center: NotificationCenter, _ act: @escaping @MainActor @Sendable (AppDelegate) -> Void) {
        _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { act(self) } }
        }
    }

    @MainActor private func setUp() {
        NeverTouch.addPasswordManagers()
        HealthCheck.openAISettings = { [weak self] in MainActor.assumeIsolated { self?.showSettings(.ai) } }
        HealthCheck.openSettings = { [weak self] tab in MainActor.assumeIsolated { self?.showSettings(tab) } }
        LiveAutoScroll.onNotice = { [weak self] why in self?.ui.flash(why, seconds: 4) }
        noteFrontApp()
        observe(NSWorkspace.didActivateApplicationNotification, in: NSWorkspace.shared.notificationCenter) { $0.noteFrontApp() }
        ui = ScreenUI(desktop: desktop)
        // Old saved audio is removed now, not when the next recording starts.
        _ = AudioBackup.shared
        voice = Voice()
        // What was said until then is still sent.
        voice.onMicrophoneLost = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.opened != nil {
                    // Not a recording yet: if the key stays down, one starts afresh on the microphone that is left.
                    self.opened = nil
                    self.voice.cancel()
                }
                guard self.listening else { return }
                self.hotKeyUp()
                self.ui.flash("The microphone was disconnected. Connect it again, or pick another in Settings > Voice", seconds: 6)
            }
        }
        voice.onSilent = { [weak self] in MainActor.assumeIsolated { self?.microphoneSilent(true) } }
        voice.onFirstSound = { [weak self] in MainActor.assumeIsolated { self?.microphoneSilent(false) } }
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
        listener.onUtterance = { [weak self] text in
            self?.heard(text)
            Task { @MainActor in
                guard let self, let slow = await self.voice.modelNotice() else { return }
                self.ui.notice(slow, seconds: 8)
            }
        }
        listener.onSpeechStart = { [weak self] in self?.captureAsked() }
        listener.awaitsReply = { [weak self] in
            guard let self else { return false }
            return self.ui.confirming || self.dictating || self.unfinished != nil || self.replyWantedUntil > Date()
        }
        listener.onPause = { [weak self] text in self?.paused(text) }
        // Hands-free stays on as the user set it, so listening resumes when the microphone is back.
        listener.onFailure = { [weak self] why in
            guard let self else { return }
            // The capsule must not say "Listening" over a closed microphone.
            if !self.listener.running { self.ui.handsFree = false }
            self.updateIcon()
            self.ui.flash(why, seconds: 6)
        }
        listener.onEchoTrouble = { [weak self] in
            guard let self else { return }
            if Speaker.shared.speaking { self.listener.hold() }
            self.ui.flash("Glide is hearing itself. Try headphones, or turn hands-free off.", seconds: 8)
        }
        listener.onMissed = { [weak self] _ in self?.ui.flash("I didn't catch that. Please say it again.", seconds: 4) }
        typing = Dictate(ui: ui)
        ui.onFinishDictation = { [weak self] in MainActor.assumeIsolated { self?.typing.finishNow() } }
        ui.onDiscardDictation = { [weak self] in MainActor.assumeIsolated { self?.typing.discard() } }
        typing.canBegin = { [weak self] in self?.listening == false && self?.opened == nil }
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
        typing.onEnd = { [weak self] in MainActor.assumeIsolated { self?.resumeHandsFreeSoon() } }
        // After sleep the old audio session is often dead even though nothing reported it.
        observe(NSWorkspace.didWakeNotification, in: NSWorkspace.shared.notificationCenter) { app in
            app.checkAttention()
            // A timer stands still in sleep, so a pause would outlast its hour.
            if app.pauseTimer != nil { app.applyPower() }
            guard Prefs.handsFree else { return }
            app.listener.stop()
            app.listener.inputChanged()
            app.resumeHandsFree()
        }
        observe(Providers.claudeIsBack, in: .default) { $0.agent?.refresh() }
        connection = [Prefs.provider, Providers.connectionStamp]
        // Not `observe`: a check posts this from its own thread, which would then wait for the main thread.
        _ = NotificationCenter.default.addObserver(forName: ConnectionMemory.changed, object: nil, queue: nil) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.connectionChanged() } }
        }
        observe(NSApplication.didBecomeActiveNotification, in: .default) { $0.checkAttention() }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            observe(name, in: NSWorkspace.shared.notificationCenter) { $0.pauseWhileAway() }
        }
        // Outside the app bundle there is no notification centre, and asking for it ends the process.
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
        let lockChanges: [(NotificationCenter, Notification.Name, Bool)] = [
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked"), true),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked"), false),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidResignActiveNotification, true),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidBecomeActiveNotification, false),
        ]
        for (center, name, on) in lockChanges { observe(name, in: center) { $0.setLocked(on) } }
        AudioRoute.onInputChange { [weak self] in
            MainActor.assumeIsolated {
                self?.listener.inputChanged()
                self?.resumeHandsFree()
            }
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
        ui.onOpenSettings = { [weak self] page in MainActor.assumeIsolated { self?.showSettings(page) } }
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
        safety = SafetyGate(probe: { [desktop] in await AXProbe.target(for: $0, on: desktop) }, appName: SafetyGate.runningAppName)
        takeover = Takeover()
        startTakeover()
        // Key monitors set up before Accessibility was granted see no keys; arm them again once it is.
        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rearmAfterAccessibilityGrant()
                self?.guardEscape()
                self?.notifyOfQuestion()
            }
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
                VoiceLog.add("tool server did not start: \(VoiceLog.describe(error))")
                let failure = "Glide could not start. Quit it and open it again."
                ui.flash(failure, seconds: 10)
                startFailure = failure
                runWaiting()
                return
            }
            agent = Agent(desktop: desktop, server: server)
            agent.onEvent = { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
            }
            agent.onNotice = { [weak self] text in
                MainActor.assumeIsolated {
                    // Without its tools Glide can do nothing on the Mac, so the reason stays readable in Chat.
                    if [FriendlyError.toolsBlocked, FriendlyError.toolsFailed].contains(text) { ChatLog.shared.notice(text) }
                    self?.ui.notice(text, seconds: 4)
                }
            }
            agent.remember(ChatLog.shared.turns)
            // An update can relaunch Glide behind the lock screen, where no lock notice will come.
            locked = !desktop.sessionUsable()
            applyPower()
            // Without the Ask key, the message about that key stays instead.
            if listener.running, hotKey != nil { ui.flash(Self.handsFreeOn, seconds: 2.5) }
            checkAttention()
            // The guide and the permissions page come first; the guide has its own step for the AI.
            if !Guide.opensAtLaunch(), !Prefs.guideDone || Guide.permissionsReady { askToConnect() }
            runWaiting()
            await offerResume()
        }
        if Guide.opensAtLaunch() {
            showGuide()
        } else if Prefs.guideDone, !Guide.permissionsReady {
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
        MainActor.assumeIsolated { ChatLog.shared.flush() }
        // Ends a saved task's running command, which would otherwise go on without its time limit.
        scriptTask?.cancel()
        TaskRunner.Commands.shared.endAll()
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

    @MainActor private func noteFrontApp() {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return }
        lastApp = front
    }

    @MainActor private func captureAsked() {
        askedAt = AskedAt(pointer: Pointing.capture(), selection: Task { await Pointing.selection() })
    }

    /// A request typed in the box never points: by then the pointer has gone to the box.
    @MainActor private func takeAsked(spoken: Bool) -> AskedAt {
        defer { askedAt = AskedAt() }
        return spoken ? askedAt : AskedAt(selection: askedAt.selection)
    }

    @MainActor private func microphoneSilent(_ silent: Bool) {
        micSilent = silent
        guard listening, chatVoice?.listening != true else { return }
        ui.showListening(silent ? "No sound from the mic" : openedPartial.isEmpty ? "Listening" : openedPartial,
                         arming: silent || !voice.heardSound)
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
        if trusted != wasTrusted { checkAttention() }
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
        guard Power.saved.assistantActive() else { return ui.flash("Glide is off. \(Shortcuts.turnOnHint)", seconds: 3) }
        guard !working, scriptTask == nil else { return doNext(request) }
        cancelLocal()
        if dictating { endDictation("Dictation is off.") }
        ChatLog.shared.asked(task.name)
        idleTimer?.invalidate()
        cancelledByUser = false
        working = true
        ui.showWorking(task.name)
        let system = nativeSystem()
        let actions = TaskRunner.Actions(
            confirm: { [ui] in await ui.confirm($0, canChange: false) == .yes },
            open: { target in
                let result = await NativeExecutor(system: system).run(.open(target: target))
                return result.ok || result.opened != nil ? nil : result.message
            },
            terminal: { await TaskRunner.openInTerminal($0, in: $1) },
            progress: { [weak self] in self?.ui.showWorking($0) },
            ask: { [weak self] words, output in
                // The mark keeps a task started hands-free from being permitted anything by its words.
                let mark = ["(spoken) ", "(heard hands-free) "].first { request.hasPrefix($0) } ?? ""
                return await self?.askModel(mark + words, output: output) ?? .stopped
            },
            ready: { [weak self] in await self?.waitForUnlock() })
        stepsRunning = task
        stepsRun += 1
        let run = stepsRun
        scriptTask = Task { @MainActor in
            let overheard = request.hasPrefix("(heard hands-free)")
            let outcome = await TaskRunner.run(task, askFirst: overheard, unrestricted: Prefs.unrestricted && !overheard, actions: actions)
            if run == stepsRun { stepsEnded(task, outcome) }
        }
    }

    /// A command that is running when the Mac is locked goes on; the step after it waits. Stop ends the wait.
    @MainActor private func waitForUnlock() async {
        while locked, !Task.isCancelled { try? await Task.sleep(nanoseconds: 300_000_000) }
    }

    /// A stopped step can hang, on an app that does not answer for one. Glide must not stay busy with it for good.
    @MainActor private func endStepsIfHung() {
        guard let task = stepsRunning else { return }
        let run = stepsRun
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.scriptTask != nil, self.stepsRun == run else { return }
                self.stepsRun += 1
                self.stepsEnded(task, .stopped)
            }
        }
    }

    @MainActor private func stepsEnded(_ task: SavedTask, _ outcome: TaskRunner.Outcome) {
        scriptTask = nil
        stepsRunning = nil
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
            ui.showCard(why, action: ui.settingsAction(for: why))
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
        runNext(after: message)
    }

    // MARK: Requests that wait their turn

    private static let queueFull = "Too many requests are waiting. Try again when one is done."

    /// Keeps a request that can't start yet. One made after a stop is not part of what was stopped.
    @MainActor private func doNext(_ text: String, attachments: [Attachment] = []) {
        if attachments.isEmpty, !stopping, !cancelledByUser {
            guard requests.add(text) else { return ui.flash(Self.queueFull, seconds: 5) }
        } else {
            afterStop.append((text, attachments))
        }
        ui.flash("Got it. I'll do this next: \(spokenText(text))", seconds: 4)
    }

    @MainActor private func dropWaiting() {
        requests.clear()
        afterStop = []
    }

    /// Each one waits for the one before it, except where that one started nothing.
    @MainActor private func runWaiting() {
        // Before Glide is ready, run() would only put each one back.
        guard agent != nil || startFailure != nil else { return }
        while !working,localTask == nil, !afterStop.isEmpty {
            let next = afterStop.removeFirst()
            run(next.text, attachments: next.pictures, asked: AskedAt())
        }
    }

    /// `message` is how the last task ended.
    @MainActor private func runNext(after message: String) {
        guard afterStop.isEmpty else { return runWaiting() }
        guard !cancelledByUser, requests.count > 0 else { return }
        // A beat, so the result of the last task can be read before the next one takes over the bar.
        // The request stays in the queue until then, where Stop and New conversation can still drop it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.working, self.localTask == nil, !self.cancelledByUser,
                      let request = self.requests.next(after: message) else { return }
                self.run(request, asked: AskedAt())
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
            return ui.flash("“\(task.name)” was changed outside Glide. Choose Edit beside it in Settings > Saved tasks to check it.", seconds: 8)
        }
        Task { @MainActor in
            guard await ui.confirm(card, canChange: false) == .yes else { return }
            guard SavedTasks.shared.approve(task) else {
                return ui.flash("Glide could not save that “\(task.name)” is allowed. Check that your disk has free space, then run it again.", seconds: 8)
            }
            ui.flash("Allowed. Run it again", seconds: 3)
        }
    }

    /// `partlyDone`: the same request got some way before, so the model is told, and nothing runs without it.
    /// `asked`: nil for what the user just said or typed in the box, which takes `askedAt`.
    @MainActor private func run(_ text: String, attachments: [Attachment] = [], allowInstant: Bool = true, alreadyInChat: Bool = false,
                                partlyDone: Bool = false, asked: AskedAt? = nil, saidSince: TimeInterval? = nil) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var allowInstant = allowInstant && !partlyDone
        if attachments.isEmpty, !ui.confirming, let on = DoNotInterrupt.command(text) {
            ui.restore(working: working)
            return setDoNotInterrupt(on)
        }
        // Said to the model, "stop" would only be one more message for it to get to.
        if attachments.isEmpty, working || localTask != nil, RequestStart.saysStop(text),
           !(ui.confirming && ConfirmReply(spokenText(text)) != nil) {
            ui.restore(working: working)
            if working {
                if !stopping { stopTask(by: "stop word") }
            } else {
                stopLocal()
            }
            return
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
        let asked = asked ?? takeAsked(spoken: text.hasPrefix("(spoken)") || text.hasPrefix("(heard hands-free)"))
        // Pictures need the model: a shortcut that opens an app would drop them.
        allowInstant = allowInstant && attachments.isEmpty
        guard !text.isEmpty else {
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
                ui.restore(working: working)
                if reply == .no {
                    ui.answer(.no)
                } else if !ui.answerYes(since: saidSince ?? ProcessInfo.processInfo.systemUptime) {
                    ui.flash("Answer Glide's question first", seconds: 3)
                }
            }
            return
        }
        // Nothing else runs beside a task's own steps: there is no agent task for it to join. One that joined a task
        // being stopped would be lost, or run with nothing on screen to stop it.
        if (scriptTask != nil && askStep == nil) || (working && stopping) {
            doNext(text, attachments: attachments)
            // As with the agent's cards, new words instead of a yes or no close the question.
            if ui.confirming { ui.cancelConfirm() }
            return
        }
        guard let agent else {
            if let startFailure {
                // The words stay in Chat: the box they were typed in is already empty.
                if !alreadyInChat { ChatLog.shared.asked(text, attachments: attachments) }
                ChatLog.shared.ended(.failed(startFailure))
                return ui.flash(startFailure, seconds: 8)
            }
            afterStop.append((text, attachments))
            return ui.flash("Glide is still starting. It will do this in a moment.", seconds: 4)
        }
        cancelLocal()
        // A task and dictation must not both be typing.
        if dictating { endDictation("Dictation is off.") }
        // A request that fell through from a shortcut is already in the chat.
        if !alreadyInChat, allowInstant || !attachments.isEmpty || savedTask || partlyDone { ChatLog.shared.asked(text, attachments: attachments) }
        // A shortcut is a short command; matching a pasted page against them only stalls the window.
        if allowInstant, !working, text.utf8.count <= 2000 {
            let command = Instant.match(text)
            let action = command == nil ? NativeParser.parse(text) : nil
            let steps = command == nil && action == nil ? Routines.shared.steps(for: text) : nil
            RequestStart.begin(text, working: working, action: action, gate: safety)
            // The model closes an old answer card as it starts; these run without it.
            if command != nil || action != nil || steps != nil { ui.closeCard() }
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
            if let steps {
                replay(steps, otherwise: text)
                return
            }
        }
        startAgent(agent, text, context: partlyDone ? RequestStart.partlyDoneNote : "", attachments: attachments, asked: asked)
    }

    /// Gives `text` to the model. `context` goes with it without being the user's words: the safety gate and
    /// everything else that reads the request see `text` only. While Glide is working, `text` joins that task unless
    /// `newTask` says it is one of its own.
    @MainActor private func startAgent(_ agent: Agent, _ text: String, context: String = "", attachments: [Attachment] = [],
                                       asked: AskedAt = AskedAt(), newTask: Bool = false) {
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
            outsideCalls = []
            gate.workingOn(text)
        }
        idleTimer?.invalidate()
        if fresh { ui.beginTask() }
        working = true
        // New words for a paused task mean carry on.
        resumeAfterYield()
        ui.showWorking("On it")
        // The next one in the queue can start on its own while the Mac is locked.
        if locked { pauseWhileAway() }
        // The permissions window activates Glide; keys must go to the user's app, not to us.
        if NSApp.isActive { NSApp.deactivate() }
        noteFrontApp()
        var asked = asked
        asked.app = lastApp?.bundleIdentifier
        replyWantedUntil = .distantPast
        // Anything but yes or no closes the card, once the words are there for the agent to read.
        agent.send(text + context, attachments: attachments, askedAt: asked,
                   written: ui.confirming || ui.handingOver ? { [weak self] in self?.ui.cancelConfirm() } : nil)
    }

    /// Esc, Stop or a newer request while a request is done without the model: no further step of it runs, and it is
    /// not handed to the model.
    @MainActor private func cancelLocal() {
        guard let task = localTask else { return }
        localTask = nil
        task.cancel()
        ui.cancelConfirm()
        ChatLog.shared.ended(.replied("Stopped."))
        stopStreamWhenIdle()
    }

    /// Esc or "stop" while something is done without the model.
    @MainActor private func stopLocal() {
        cancelLocal()
        dropWaiting()
        ui.flash("Stopped", seconds: 2)
    }

    @MainActor private func localEnded(_ reply: String) {
        localTask = nil
        ChatLog.shared.ended(.replied(reply))
        stopStreamWhenIdle()
        runNext(after: reply)
    }

    @MainActor private func runInstant(_ command: InstantCommand, otherwise text: String) {
        idleTimer?.invalidate()
        if NSApp.isActive { NSApp.deactivate() }
        ui.restore(working: false)
        let began = Date()
        localTask = Task { @MainActor in
            do {
                let moved = try await Instant.run(command, on: desktop)
                guard !Task.isCancelled else { return }
                logLocal(lane: "instant", began: began)
                guard moved else {
                    ui.flash(Instant.nothingMoved, seconds: 3)
                    return localEnded(Instant.nothingMoved)
                }
                if case .scroll(let dy) = command { ScrollMemoryStore.shared.note(dy) } else { ScrollMemoryStore.shared.clear() }
                localEnded("Done")
            } catch {
                guard !Task.isCancelled else { return }
                localTask = nil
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
        LiveSystem(desktop: desktop, gate: safety, ask: { [ui] in await ui.confirm(ConfirmText.clean($0), canChange: false) })
    }

    /// Opens, finds or switches something through the OS in one step. If that fails, the agent takes the request.
    @MainActor private func runNative(_ action: NativeAction, otherwise text: String) {
        idleTimer?.invalidate()
        if NSApp.isActive { NSApp.deactivate() }
        ui.restore(working: false)
        let began = Date()
        localTask = Task { @MainActor in
            let result = await NativeExecutor(system: nativeSystem()).run(action)
            guard !Task.isCancelled else { return }
            // A search that finds nothing by name goes to the model, which can look further.
            let foundNothing = if case .findFiles = action { result.detail.isEmpty } else { false }
            guard result.ok || result.opened != nil, !foundNothing else {
                localTask = nil
                return run(text, allowInstant: false)
            }
            logLocal(lane: "native", began: began)
            let reply = result.opened ?? result.text
            if result.detail.isEmpty { ui.flash(reply, seconds: 2.5) } else { ui.showCard(reply) }
            localEnded(reply)
        }
    }

    // MARK: Early steps while push-to-talk is held

    @MainActor private var earlyAllowed: Bool {
        Prefs.earlyActions && Power.saved.assistantActive() && !working && !stopping && !dictating && !ui.confirming && !hold.on
    }

    @MainActor private func heardPartial(_ partial: String) {
        earlyWait?.cancel()
        guard earlyAllowed, !SavedNames.mayBegin(with: partial, names: SavedTasks.shared.all.map(\.name)) else { return }
        let run = early
        runEarly(run.actions.hear(partial, at: Date()), of: run)
        earlyWait = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(EarlyActions.settle + 0.05))
            guard !Task.isCancelled, let self, self.listening, self.early === run, self.earlyAllowed else { return }
            self.runEarly(run.actions.hear(partial, at: Date()), of: run)
        }
    }

    @MainActor private func runEarly(_ indices: [Int], of run: EarlyRun) {
        for i in indices {
            let before = earlyChain
            earlyChain = Task { @MainActor in
                // Cancelling the last step in the chain reaches the one still running.
                await withTaskCancellationHandler { await before?.value } onCancel: { before?.cancel() }
                guard run.actions.mayRun(i), earlyAllowed else { return run.actions.mark(i, ok: false) }
                if NSApp.isActive { NSApp.deactivate() }
                let ok = await perform(run.actions.steps[i].command)
                run.actions.mark(i, ok: ok)
            }
            run.chain = earlyChain
        }
    }

    @MainActor private func perform(_ command: InstantCommand) async -> Bool {
        switch command {
        case .open(let target), .web(let target):
            let result = await NativeExecutor(system: nativeSystem()).run(.open(target: target))
            return result.ok || result.opened != nil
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
        transcribing.values.forEach(cancelEarly)
        cancelEarly(early)
    }

    @MainActor private func cancelEarly(_ run: EarlyRun) {
        guard !run.actions.steps.isEmpty, !run.actions.cancelled else { return }
        run.actions.cancel()
        run.chain?.cancel()
    }

    /// Runs what is left of a request whose start already ran while it was spoken. False when nothing ran early.
    @MainActor private func finishEarly(_ run: EarlyRun, _ heard: String) async -> Bool {
        guard !run.actions.steps.isEmpty else { return false }
        if earlyAllowed { runEarly(run.actions.finish(heard), of: run) }
        await run.chain?.value
        // The bar and the capture belong to the next recording once that has started.
        if run.actions.cancelled {
            guard !listening else { return true }
            ui.restore(working: working)
            ui.flash("Stopped", seconds: 2)
            stopStreamWhenIdle()
            return true
        }
        guard run.actions.ranAny else { return false }
        cancelLocal()
        ChatLog.shared.asked("(spoken) " + heard)
        for step in run.actions.steps where step.state == .done { ChatLog.shared.step(step.text) }
        let rest = run.actions.request(final: heard) { Instant.match($0) != nil || NativeParser.parse($0) != nil }
        guard let rest else {
            ChatLog.shared.ended(.replied("Done"))
            guard !listening else { return true }
            ui.restore(working: false)
            ui.flash("Done", seconds: 2)
            stopStreamWhenIdle()
            return true
        }
        self.run("(spoken) " + rest, alreadyInChat: true)
        return true
    }

    /// Does what this request has needed the last two times. If any step fails, the agent takes it from there.
    @MainActor private func replay(_ steps: [Routines.Step], otherwise text: String) {
        idleTimer?.invalidate()
        if NSApp.isActive { NSApp.deactivate() }
        ui.restore(working: false)
        localTask = Task { @MainActor in
            do {
                try await desktop.followPointer()
                _ = try await desktop.frame()
                for step in steps {
                    try await desktop.perform(step.action)
                    await desktop.settle()
                }
                guard !Task.isCancelled else { return }
                ui.flash("Done", seconds: 2)
                localEnded("Done")
            } catch {
                guard !Task.isCancelled else { return }
                localTask = nil
                Routines.shared.forget(text)
                run(text, allowInstant: false)
            }
        }
    }

    private func stopStreamWhenIdle() {
        idleTimer?.invalidate()
        speechCapture = nil
        // The stream stays up briefly for follow-ups, then stops so nothing records while idle.
        idleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            // A slow scroll looks at the screen all the time, and would start the stream again with nothing to stop it.
            if AutoScroller.shared.running { self?.stopStreamWhenIdle() } else { self?.desktop.stop() }
        }
    }

    @MainActor private func stopTask(by reason: String) {
        AutoScroller.shared.stop()
        cancelEarly()
        cancelLocal()
        resumeAfterYield()
        if working, reason != "stuck" { NSSound(named: "Pop")?.play() }
        ui.cancelConfirm()
        Speaker.shared.stop()
        // During an Ask step the model's task is stopped below like any other, and no further step runs.
        if let scriptTask, reason != "stuck" {
            scriptTask.cancel()
            if askStep == nil {
                cancelledByUser = true
                dropWaiting()
                endStepsIfHung()
                return
            }
        }
        guard working else {
            // A session still at work after its task ended here must stop too.
            agent?.stop(by: reason)
            dropWaiting()
            calm.on = false
            ui.hide()
            return
        }
        safety.halt()
        // Stopping by hand means "leave it"; a task that got stuck says nothing about the requests behind it.
        if reason != "stuck" {
            cancelledByUser = true
            dropWaiting()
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
    @MainActor private func notifyIfMissed(_ text: String, failed: Bool = false) {
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cancelledByUser, !NSApp.isActive,
              Notices.isWorthIt(reply, after: Date().timeIntervalSince(taskBegan), failed: failed) else { return }
        notify(title: "Glide", body: String(reply.prefix(140)), id: UUID().uuidString)
    }

    private func notify(title: String, body: String, id: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    /// A card nobody is there to see counts as No after a minute, so it is said once more where it can be noticed. The
    /// notification has no yes of its own: that stays on the card. Looked at every second.
    @MainActor private func notifyOfQuestion() {
        guard ui.confirming || ui.handingOver else {
            questionSince = nil
            guard questionNotified else { return }
            questionNotified = false
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Notices.question])
            return
        }
        let since = questionSince ?? Date()
        questionSince = since
        guard !questionNotified, Bundle.main.bundleIdentifier != nil,
              Notices.asksAgain(open: Date().timeIntervalSince(since), idle: Self.idleSeconds, elsewhere: ui.asksElsewhere) else { return }
        questionNotified = true
        if ui.confirming {
            notify(title: "Glide needs your answer", body: "\(Redact.clean(ui.question).prefix(140))\nNo answer counts as no.", id: Notices.question)
        } else {
            notify(title: "Your turn", body: "Glide is waiting for a step only you can do.", id: Notices.question)
        }
    }

    /// An ordinary chat window may be behind the app Glide worked in.
    @MainActor private var chatOnScreen: Bool {
        guard let chat, chat.isVisible else { return false }
        return Prefs.chatOnSide || NSApp.keyWindow?.delegate === chat
    }

    @MainActor private func handle(_ event: AgentEvent) {
        // No agent task runs beside a saved task's own steps, so anything arriving now is a late one.
        if (scriptTask != nil && askStep == nil) || FinishGuard.isStale(event, working: working, stopping: stopping) { return }
        let agentStopped = if case .stopped(byAgent: true) = event { true } else { false }
        let event = FinishGuard.ending(event)
        var ending = ""
        var answer = TaskRunner.Answer.done
        if case .finished(let text) = event {
            Routines.shared.end(succeeded: !cancelledByUser && !agentStopped && stuckMessage == nil && !text.endsInQuestion)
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
                if Self.outsideWork.contains(what) { outsideCalls.insert(id) }
                // A replay of the screen steps would leave the command out.
                if command != nil { Routines.shared.spoil() }
                ChatLog.shared.toolStarted(id: id, what: what, command: command)
                let step = planner.isRunning ? planner.snapshot?.place : nil
                ui.showWorking(step.map { "\($0): \(what)" } ?? what)
                pointer.say(what)
            }
            return
        case .toolEnded(let id, let failed, let output):
            if outsideCalls.remove(id) != nil, working, !failed { patience.stepped() }
            if working { ChatLog.shared.toolEnded(id: id, failed: failed, output: output) }
            return
        case .wroteFile(let path):
            if working { ChatLog.shared.wrote(path) }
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
            } else if text.endsInQuestion {
                answer = .question(text)
                replyWantedUntil = Date().addingTimeInterval(120)
            }
            ChatLog.shared.ended(.replied(text))
            pointer.hide()
            // A chat in use or kept at the side already shows the reply; a card on top of it would say it twice.
            ui.finishTask(chatOnScreen ? "" : text, cancelled: cancelledByUser || wasStuck || agentStopped)
            notifyIfMissed(text)
            // So the hands-free filter lets the answer to a question through.
            gate.glideSaid(text)
            // Never over an open microphone: the reply would end up in what is being said.
            if !cancelledByUser, !listening, !typing.busy, !locked, let line = Speaker.line(for: text, request: currentTask, acted: lastStep != nil, enabled: Prefs.speakReplies) {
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
            ui.showCard(why, action: ui.settingsAction(for: why))
            ui.hide()
            notifyIfMissed(why, failed: true)
            if why.contains(Providers.chooseFirst), !chatOnScreen { showSettings(.ai) }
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
        runNext(after: ending)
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
            let action = GlideAction.from(hotKeyID: id.id), isEscape = id.id == AppDelegate.escapeKeyID
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if isEscape {
                        if pressed { delegate.escapeKeyPressed() }
                    } else if let action {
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
        let message = "\(ListFormatter.localizedString(byJoining: taken)) \(taken.count == 1 ? "is" : "are") already used by another app. Change it in Settings > Shortcuts."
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

    /// Whether the assistant is on. Says so when it is not, or a shortcut of its would seem broken.
    @MainActor private func assistantReady() -> Bool {
        guard !Power.saved.assistantActive() else { return true }
        ui.flash("The assistant is off. \(Shortcuts.label(.toggleAssistant).map { "\($0) turns it on" } ?? "Turn it on from the menu bar")", seconds: 3)
        return false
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
        case .stopTask: if working || localTask != nil || AutoScroller.shared.running { stopTask(by: "shortcut") }
        case .pauseTask:
            guard working else { return }
            if hold.on { resumeAfterYield() } else { yieldToUser(auto: false) }
        case .openChat: showChat()
        case .typeRequest:
            guard assistantReady() else { return }
            captureAsked()
            ui.showInput()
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
        case .markArea: if assistantReady() { markArea() }
        case .toggleDoNotInterrupt: setDoNotInterrupt(!calm.on)
        case .attachWindow: if assistantReady() { attachWindow() }
        case .pasteLast: typing.pasteLast()
        case .editSelection: typing.editSelection()
        }
    }

    /// Asks for a key combination, until it gets one macOS can spare. Nil if cancelled, or left for another app: the
    /// alert would then wait behind its windows with every key of Glide's own switched off.
    @MainActor private func capture(_ message: String, _ info: String) -> Shortcut? {
        // Every key of Glide's own is released first, so pressing one here is recorded instead of firing.
        for (_, key) in actionKeys { UnregisterEventHotKey(key) }
        actionKeys = [:]
        unregister()
        defer {
            for action in GlideAction.allCases { bind(action) }
            if Power.saved.assistantActive() { _ = register(shortcut) }
            checkAttention()
        }
        let alert = NSAlert()
        // There from the start, so the alert keeps its size when a reason appears.
        let reason = NSTextField(wrappingLabelWithString: "")
        reason.frame = NSRect(x: 0, y: 0, width: 228, height: 32)
        reason.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        reason.textColor = NSColor(Theme.warn)
        alert.accessoryView = reason
        alert.messageText = message
        alert.informativeText = info
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        var picked: Shortcut?
        var ended = false
        func end() {
            guard !ended else { return }
            ended = true
            NSApp.abortModal()
        }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { return event }
            guard !ended else { return nil }
            guard let s = Shortcut(event: event) else {
                NSSound.beep()
                reason.stringValue = "Hold ⌃, ⌥ or ⌘ with another key, or press one of F1 to F12."
                return nil
            }
            if let why = Shortcuts.refusal(s) {
                NSSound.beep()
                reason.stringValue = why
                NSAccessibility.post(element: alert.window, notification: .announcementRequested,
                                     userInfo: [.announcement: why, .priority: NSAccessibilityPriorityLevel.high.rawValue])
                return nil
            }
            picked = s
            end()
            return nil
        }
        NSApp.activate(ignoringOtherApps: true)
        let left = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: nil) { _ in MainActor.assumeIsolated { end() } }
        alert.runModal()
        NotificationCenter.default.removeObserver(left)
        if let monitor { NSEvent.removeMonitor(monitor) }
        alert.window.orderOut(nil)
        handBackKeyboard()
        return picked
    }

    /// Back to the app the user came from, unless one of Glide's own windows is still open for them.
    @MainActor private func handBackKeyboard() {
        guard NSApp.isActive, chat?.isVisible != true, settings?.isVisible != true, guide?.isVisible != true, !ui.typingInField else { return }
        NSApp.deactivate()
    }

    @MainActor private func chooseShortcut(for action: GlideAction) {
        defer { settings?.model.tick += 1; menuModel.tick += 1 }
        guard let picked = capture("Press the keys for “\(action.title)”",
                                   "Use ⌘, ⌥ or ⌃ with another key (like ⌃⌥C), or a single F key.") else { return }
        if let owner = Shortcuts.owner(of: picked, besides: action, askKey: shortcut) {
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

    /// Back to the standard key, unless something else has been given it since.
    @MainActor private func resetShortcut(for action: GlideAction) {
        guard let standard = action.standard else { return }
        if let owner = Shortcuts.owner(of: standard, besides: action, askKey: shortcut) {
            return ui.flash("\(standard.label) already does “\(owner)”. Change that one first.", seconds: 5)
        }
        let before = Shortcuts.shortcut(for: action)
        Shortcuts.reset(action)
        if !bind(action) {
            Shortcuts.set(before, for: action)
            bind(action)
            ui.flash("\(standard.label) is taken by another app.", seconds: 5)
        }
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
            defer { settings?.model.tick += 1 }
            guard let picked = capture("Press the keys you want to hold",
                                       "Use ⌘, ⌥ or ⌃ with another key (like ⌃⌥Space), or a single F key (like F5).") else { return }
            if let owner = Shortcuts.owner(of: picked, besides: nil, askKey: shortcut) {
                return ui.flash("\(picked.label) already does “\(owner)”. Pick another.", seconds: 5)
            }
            if register(picked) {
                shortcut = picked
                ui.flash("Hold \(picked.label) to talk, tap it to type", seconds: 4)
            } else {
                _ = register(shortcut)
                ui.flash("\(picked.label) is taken by another app. Kept \(shortcut.label).", seconds: 6)
            }
            // Switched off, Glide must not hold the keys.
            if !Power.saved.assistantActive() { unregister() }
            checkAttention()
        }
    }

    @MainActor private func hotKeyDown() {
        releasedByWatchdog = false
        // One of Glide's own dialogs is waiting; the box or a recording would open behind it.
        guard holdTimer == nil, !listening, Power.saved.assistantActive(), NSApp.modalWindow == nil else { return }
        talkingSince = ProcessInfo.processInfo.systemUptime
        areaPicker.close()
        // The end of an earlier request must not stop the capture in the middle of this one.
        idleTimer?.invalidate()
        // Right Option is also the Option in ⌥Space.
        typing.makeWay()
        Speaker.shared.stop()
        captureAsked()
        let busy = working
        // Without the permission, macOS would put its question over the guide, whose first request needs no screen.
        if CGPreflightScreenCaptureAccess() {
            Task { busy ? try? await desktop.start() : try? await desktop.followPointer() }
        }
        openMicrophoneEarly()
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.startListening() }
        }
    }

    /// People begin to talk as they press, and the first word would be over before the hold time is. Nothing is shown and
    /// an error stays quiet until then, since this may be a tap to type.
    @MainActor private func openMicrophoneEarly() {
        // A Bluetooth headset drops to call quality each time its microphone opens, too much for a tap. Without a
        // permission, opening asks for it. The words of the recording before, or one kept to try again, come first:
        // dropping a recording this short can remove the saved one before it.
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVCaptureDevice.default(for: .audio) != nil, !AudioRoute.opensBluetooth,
              transcribing.isEmpty, !voice.canRetry, !retryingRecording else { return }
        openedPartial = ""
        micSilent = false
        listener.stop(keepingPending: true)
        opened = Result { try voice.start { [weak self] in self?.heardWhileHeld($0) } }
    }

    @MainActor private func heardWhileHeld(_ partial: String) {
        openedPartial = partial
        guard listening else { return }
        ui.showListening(partial)
        heardPartial(partial)
    }

    /// The press is over, or taken away, before it became a hold.
    @MainActor private func dropHold() {
        holdTimer?.invalidate()
        holdTimer = nil
        guard opened != nil else { return }
        opened = nil
        voice.cancel()
        resumeHandsFreeSoon()
    }

    @MainActor private func hotKeyUp() {
        releaseTimer?.invalidate()
        // The real release, arriving after the watchdog already ended the recording.
        if releasedByWatchdog {
            releasedByWatchdog = false
            return
        }
        // Talking from Chat sends the pictures waiting there, as the send button would.
        let fromChat = chatVoice?.listening == true
        if fromChat, let preparing = chat?.draft.preparing, preparing > 0 {
            return ui.flash("Still adding your file. Send again in a moment.", seconds: 3)
        }
        // Still set only for a tap: once the hold time passed, the microphone was opened, or failed to open.
        let tapped = holdTimer != nil
        dropHold()
        // Pressing the key starts the screen capture; a request that is sent cancels this timer.
        if !working { stopStreamWhenIdle() }
        if listening {
            listening = false
            ui.showListening("…")
            let released = ContinuousClock.now
            recordings += 1
            let recording = recordings
            earlyWait?.cancel()
            // Nothing runs early while talking in Chat.
            let spoken = fromChat ? EarlyRun() : early
            transcribing[recording] = spoken
            let since = talkingSince
            Task { @MainActor in
                let heard = await voice.finish()
                let transcribedAt = ContinuousClock.now
                resumeHandsFree()
                guard transcribing[recording] != nil else { return }
                let handled = heard.isEmpty ? false : await finishEarly(spoken, heard)
                transcribing[recording] = nil
                if heard.isEmpty {
                    // The next recording has the bar already.
                    guard !listening else { return }
                    ui.restore(working: working)
                    ui.flash(voice.whyNothing, seconds: voice.whyNothing.count > 40 ? 8 : 2)
                } else if !handled {
                    run("(spoken) " + heard, attachments: fromChat ? chat?.draft.takePictures() ?? [] : [], saidSince: since)
                    VoiceLog.add(SpeechTiming.key(transcribed: released.duration(to: transcribedAt), submitted: transcribedAt.duration(to: .now)))
                }
                if let slow = await voice.modelNotice() { ui.notice(slow, seconds: 8) }
            }
        } else if tapped {
            ui.toggleInput(working: working)
        }
    }

    /// The talk button in the chat window: tap to start, tap again to send.
    @MainActor private func toggleChatVoice() {
        guard let chatVoice else { return }
        // The pointer is on Chat while talking there; an earlier press of the hotkey must not lend its position.
        askedAt = AskedAt()
        if chatVoice.listening {
            hotKeyUp()
            return
        }
        guard !listening, opened == nil, !typing.busy, !retryingRecording, Power.saved.assistantActive() else {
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
            talkingSince = ProcessInfo.processInfo.systemUptime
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
        // The bar never takes an open box away, so it could not show that the microphone is on.
        ui.closeInput()
        // Push-to-talk owns the microphone while the key is down.
        listener.stop()
        // Steps left from a recording that was dropped must not run now.
        if !transcribing.values.contains(where: { $0 === early }) { cancelEarly(early) }
        early = EarlyRun()
        let already = opened
        opened = nil
        do {
            if let already { try already.get() } else {
                openedPartial = ""
                micSilent = false
                try voice.start { [weak self] in self?.heardWhileHeld($0) }
            }
            listening = true
            microphoneSilent(micSilent)
            if !openedPartial.isEmpty { heardWhileHeld(openedPartial) }
            watchForLostRelease()
        } catch {
            resumeHandsFree()
            if !working { stopStreamWhenIdle() }
            ui.flash(error.localizedDescription, seconds: 5)
        }
    }

    /// Esc while the Ask key is held: nothing of the recording is sent.
    @MainActor private func dropRecording() {
        listening = false
        cancelEarly()
        voice.cancel()
        ui.restore(working: working)
        if !working { stopStreamWhenIdle() }
        resumeHandsFree()
    }

    /// macOS sometimes never delivers the key release, which would leave the microphone open for good.
    @MainActor private func watchForLostRelease() {
        let key = shortcut
        var missing = 0
        releaseTimer?.invalidate()
        releaseTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.listening else { return timer.invalidate() }
                let held = key.isHeld(flags: CGEventSource.flagsState(.hidSystemState),
                                      keyDown: CGEventSource.keyState(.hidSystemState, key: key.event.0))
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
            // A key held a little too long repeats, which is not a second Esc.
            guard let self, event.keyCode == 53, !event.isARepeat,
                  event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid())
            else { return }
            // An Esc that answers a confirmation is a No, not a pause.
            MainActor.assumeIsolated { self.escapePressed(answers: ConfirmKeyCapture.owns(event)) }
        }
    }

    @MainActor private func escapePressed(answers: Bool) {
        guard Date().timeIntervalSince(escapeSeen) > 0.05 else { return }
        escapeSeen = Date()
        // The box can stay open after it lost the keyboard to another app.
        if ui.typingInField, !answers { return ui.closeInput() }
        // Drops what is being said, and leaves a running task alone. Talking in Chat has its own cancel.
        if listening, chatVoice?.listening != true, !answers { return dropRecording() }
        // With voice typing off, no monitor of its own sees Esc while the selected text is being changed by voice.
        if typing.busy, !typing.enabled, !answers { return typing.discard() }
        // Words still being turned into text would carry on the task this Esc pauses.
        if working, !answers, !transcribing.isEmpty {
            transcribing = [:]
            ui.restore(working: true)
        }
        if !working {
            cancelEarly()
            if !transcribing.isEmpty {
                transcribing = [:]
                ui.restore(working: false)
            }
            if localTask != nil, !answers { stopLocal() }
        }
        guard working, !answers else { return }
        // Paused: Esc ends the task. Acting: one Esc pauses it, and the bar shows that it did.
        // A command can't be paused, so one Esc ends a task's own steps.
        if (scriptTask != nil && askStep == nil) || hold.on || Date().timeIntervalSince(lastEscape) < 0.8 {
            stopTask(by: "escape")
        } else if safety.interruptible {
            yieldToUser(auto: false)
        }
        lastEscape = Date()
    }

    // MARK: Esc while macOS hides the keys

    /// Actions start at 10 and the Ask key is 1.
    static let escapeKeyID: UInt32 = 2

    /// In a password field, or with Terminal's Secure Keyboard Entry, macOS shows keys to no monitor, so Esc could not
    /// stop a task. A hot key still arrives. It takes Esc from every app, so it is held no longer than needed.
    @MainActor private func guardEscape() {
        let wanted = working && IsSecureEventInputEnabled()
        if !wanted { escapeBlocked = false }
        guard wanted != (escapeKey != nil) else { return }
        if !wanted {
            if let escapeKey { UnregisterEventHotKey(escapeKey) }
            escapeKey = nil
        } else if !escapeBlocked,
                  RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x474C4944, id: Self.escapeKeyID),
                                      GetApplicationEventTarget(), 0, &escapeKey) != noErr {
            escapeKey = nil
            // Said once, not every second.
            escapeBlocked = true
            ui.notice("Esc is blocked by another app. Use the Stop button.", seconds: 5)
        }
    }

    @MainActor private func escapeKeyPressed() {
        // The card's own keys are hidden too, and Esc on a question is always the safe answer.
        if ui.confirming { return ui.answer(.no) }
        escapePressed(answers: false)
    }

    // MARK: A recording that could not be understood

    /// "Your audio is saved": tries it once more. The text goes to the clipboard and nowhere else, since what was in
    /// front when it was said is long gone.
    @MainActor private func retryRecording() {
        guard !retryingRecording else { return }
        guard !listening, opened == nil, !typing.busy, transcribing.isEmpty else {
            return ui.flash("The microphone is busy. Try again in a moment", seconds: 3)
        }
        retryingRecording = true
        menuModel.tick += 1
        ui.flash("Trying your last recording again…", seconds: 60)
        Task { @MainActor in
            let text = await voice.retryLast()
            retryingRecording = false
            menuModel.tick += 1
            guard !text.isEmpty else { return ui.flash(voice.whyNothing, seconds: 6) }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            ui.flash("Copied. Press ⌘V to paste it", seconds: 5)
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
        // Opened at once, the box would lose the keyboard when the closing menu hands it back.
        menuModel.typeRequest = closing { app in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                MainActor.assumeIsolated {
                    app.captureAsked()
                    app.ui.showInput()
                }
            }
        }
        menuModel.askKeyTaken = {
            MainActor.assumeIsolated { Power.saved.assistantActive() && HealthCheck.bindFailures.contains(HealthCheck.askKeyID) }
        }
        menuModel.spoken = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return .init() }
                return .init(canRetryRequest: self.voice.canRetry && !self.retryingRecording, canRetryDictation: self.typing.canRetry,
                             canCopy: self.typing.lastText != nil, canCopyAsSpoken: self.typing.lastAsSpoken != nil)
            }
        }
        menuModel.retryRequest = closing { $0.retryRecording() }
        menuModel.retryDictation = closing { $0.typing.retry() }
        menuModel.copyDictation = { [weak self] asSpoken in
            MainActor.assumeIsolated {
                self?.popover?.performClose(nil)
                self?.typing.copyLast(asSpoken: asSpoken)
            }
        }
        menuModel.newConversation = closing { $0.newConversation() }
        menuModel.openSettings = closing { $0.showSettings(.general) }
        menuModel.openSafety = closing { $0.showSettings(.safety, scrollTo: "asking") }
        menuModel.quit = closing { _ in NSApp.terminate(nil) }
        menuModel.report = closing { app in
            app.ui.flash("Preparing the report…", seconds: 10)
            DispatchQueue.global(qos: .userInitiated).async { [weak app] in
                let zip = Diagnostics.save("report")
                DispatchQueue.main.async {
                    guard let zip else {
                        app?.ui.flash("Glide could not save the report. Check that your disk has free space, then try again.", seconds: 8)
                        return
                    }
                    // Every earlier report goes too: the freeze being reported is usually one of those.
                    NSWorkspace.shared.activateFileViewerSelecting([zip])
                    guard let app else { return }
                    if !app.ui.typingInField { app.ui.messageEnded() }
                    app.ui.showCard(Self.reportNote, persistent: true, action: CardAction(title: "Open bug form") {
                        if let form = URL(string: "https://github.com/cw-achovatiya/glide/issues/new?template=bug_report.yml") { NSWorkspace.shared.open(form) }
                    })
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
                guard Power.saved.assistantActive() else { return self.ui.flash("Glide is off. \(Shortcuts.turnOnHint)", seconds: 3) }
                self.run(task.name, asked: AskedAt())
            }
        }
        menuModel.doNotInterrupt = { [weak self] in MainActor.assumeIsolated { self?.calm.on ?? false } }
        menuModel.setDoNotInterrupt = { [weak self] on in MainActor.assumeIsolated { self?.setDoNotInterrupt(on) } }
        menuModel.editSaved = closing { $0.showSettings(.general, scrollTo: "saved") }
        menuModel.status = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.working, let task = self.currentTask else { return nil }
                return spokenText(task)
            }
        }

        MainActor.assumeIsolated { NSApp.mainMenu = Self.mainMenu() }
    }

    /// An accessory app has no menus, and without them ⌘V, ⌘A and ⌘W do nothing in its windows.
    @MainActor static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = window
        main.addItem(windowItem)
        return main
    }

    private static let reportNote = """
        The report is saved, and Finder shows it. To send it, open the bug form and add the zip files from that folder.

        The form is a public page. The files hold what Glide did and heard lately, and the names of your devices and AI account. Look through them first.
        """

    @objc private func togglePanel() {
        MainActor.assumeIsolated {
            if let popover, popover.isShown { return popover.performClose(nil) }
            guard let button = statusItem.button else { return }
            checkAttention()
            let p = NSPopover()
            p.behavior = .transient
            p.animates = false
            let host = NSHostingController(rootView: MenuPanel(model: menuModel))
            host.sizingOptions = .preferredContentSize
            p.contentViewController = host
            popover = p
            NSApp.activate(ignoringOtherApps: true)
            // Hand the keyboard back to the app the user came from once the menu closes.
            if let popoverClosed { NotificationCenter.default.removeObserver(popoverClosed) }
            popoverClosed = NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: p, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handBackKeyboard() }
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
                                  self?.run(text, attachments: pictures, asked: AskedAt())
                                  return Power.saved.assistantActive()
                              },
                              newConversation: { [weak self] in self?.newConversation() },
                              modelChanged: { [weak self] name in self?.modelChanged(to: name) },
                              stop: { [weak self] in self?.stopTask(by: "chat") })
            chat?.closedWhileWorking = { [weak self] in
                self?.ui.flash("Glide is still working. Open Chat from the menu bar to watch.", seconds: 4)
            }
            chat?.markArea = { [weak self] in self?.markArea() }
            chat?.hooks.resend = { [weak self] text, files in
                self?.run(text, attachments: files, partlyDone: true, asked: AskedAt())
                return Power.saved.assistantActive()
            }
            chat?.hooks.runSaved = { [weak self] task in
                guard let self, !self.ui.confirming, Power.saved.assistantActive() else {
                    self?.menuModel.runSaved(task)
                    return false
                }
                self.menuModel.runSaved(task)
                return true
            }
            chat?.hooks.removeWaiting = { [weak self] id in self?.requests.remove(id) }
            chat?.hooks.openAISettings = { [weak self] in self?.showSettings(.ai) }
            chat?.hooks.addWindow = { [weak self] in self?.attachWindow() }
            chat?.hooks.resumed = { [weak self] turns in self?.agent?.remember(turns) }
        }
    }

    /// The marked area joins the message being written in Chat, which opens to show it.
    @MainActor private func markArea() {
        guard let chat = chatWithRoom(), !areaPicker.isOpen else { return }
        // Chat is left out of the picture, so it must not sit over what the user marks.
        let chatWasOpen = chat.isVisible
        areaPicker.closed = { [weak chat] in if chatWasOpen { chat?.show() } }
        areaPicker.start { [weak chat] picked in chat?.attach(picked.image, region: picked.rect, text: picked.text, name: picked.window?.name) }
        if chatWasOpen, areaPicker.isOpen { chat.hide() }
    }

    /// The front window of the app in front, or of the one before Glide's own windows, joins the message in Chat.
    @MainActor private func attachWindow() {
        guard let chat = chatWithRoom(), !areaPicker.isOpen else { return }
        noteFrontApp()
        guard let lastApp, !lastApp.isTerminated else { return ui.flash("Open the window you want to add first", seconds: 4) }
        areaPicker.addFrontWindow(of: lastApp.processIdentifier) { [weak chat] picked in
            chat?.attach(picked.image, region: picked.rect, text: picked.text, name: picked.window?.name)
        }
    }

    /// Chat, ready to take one more file from the screen. Nil when its message is full.
    @MainActor private func chatWithRoom() -> ChatWindow? {
        makeChat()
        guard let chat else { return nil }
        guard chat.draft.room > 0 else {
            chat.show()
            ui.flash("You can add up to \(Attachments.limit) files", seconds: 3)
            return nil
        }
        areaPicker.problem = { [weak self] why in self?.ui.flash(why, seconds: 5) }
        return chat
    }

    /// `again` starts from the welcome screen, for someone who finished it before.
    @MainActor private func showGuide(again: Bool = false) {
        if guide == nil {
            let g = GuideWindow()
            g.configure = { [weak self] model in
                model.ask = { self?.run($0, asked: AskedAt()) }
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
        if listener.running { gate.warm() }
        settings?.model.tick += 1
        guard !ChatLog.shared.turns.isEmpty else { return }
        ChatLog.shared.notice("Now using \(name). It has a short summary of this chat.")
    }

    @objc private func newConversation() {
        MainActor.assumeIsolated {
            if working {
                let alert = NSAlert()
                alert.messageText = "Stop and start a new chat?"
                alert.informativeText = "Glide is still working. A new chat stops it. This chat moves to Past chats."
                alert.addButton(withTitle: "Keep going")
                alert.addButton(withTitle: "Stop and start a new chat").hasDestructiveAction = true
                NSApp.activate(ignoringOtherApps: true)
                guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            AutoScroller.shared.stop()
            cancelLocal()
            stopStreamWhenIdle()
            ui.cancelConfirm()
            cancelledByUser = scriptTask != nil || cancelledByUser
            scriptTask?.cancel()
            agent?.reset()
            // After the reset, which cancels the paused steps: released before it, they would run on.
            resumeAfterYield()
            safety?.end()
            dropWaiting()
            ChatLog.shared.clear()
            currentTask = nil
            gate.workingOn(nil)
            patience.end()
            // A task's commands take a moment to end; `stepsEnded` marks Glide idle once they have.
            if scriptTask == nil || askStep != nil { working = false } else { endStepsIfHung() }
            // The reset model sends no end, so the waiting steps are told here. Their result stays out of the new chat.
            stepsAskedModel = false
            askEnded(.stopped)
            calm.on = false
            stopping = false
            pointer.hide()
            // Takes away a question card the old chat left open.
            ui.beginTask()
            ui.closeInput()
            ui.closeCard()
            ui.clearMarks()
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
            w.model.askAgain = { [weak self] words in self?.run(words, asked: AskedAt()) }
            w.model.modelChanged = { [weak self] name in MainActor.assumeIsolated { self?.modelChanged(to: name) } }
            w.model.resetShortcut = { [weak self] action in MainActor.assumeIsolated { self?.resetShortcut(for: action) } }
            w.model.listCodexModels = {
                await withCheckedContinuation { done in
                    // A plain queue, not a task: this waits for Codex and would hold one of the few task threads.
                    DispatchQueue.global(qos: .utility).async { done.resume(returning: Codex.listModels()) }
                }
            }
            w.model.activityDeleted = { [weak self] in MainActor.assumeIsolated { self?.typing.forget() } }
            w.model.microphoneChanged = { [weak self] in
                MainActor.assumeIsolated {
                    self?.listener.inputChanged()
                    self?.resumeHandsFree()
                }
            }
            w.model.askAgainBlocked = { [weak self] in
                guard let self else { return nil }
                if !Power.saved.assistantActive() { return "Turn Glide on first" }
                return self.working || self.localTask != nil || self.ui.confirming ? "Wait until Glide is done" : nil
            }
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

extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.openedFromNotification() }
            done()
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler show: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { show(self.chatOnScreen ? [] : [.banner, .sound]) } }
    }

    /// A question's card is above every window already; Chat would only cover it.
    @MainActor private func openedFromNotification() {
        if !ui.confirming, !ui.handingOver { showChat() }
    }
}

enum Notices {
    static let question = "glide.question"

    /// A question to the user, a failure, or the end of a long job.
    static func isWorthIt(_ reply: String, after seconds: TimeInterval, failed: Bool) -> Bool {
        !reply.isEmpty && (failed || reply.endsInQuestion || seconds > 20)
    }

    /// Whether a card that has been open this long needs a notification too: nobody has touched the Mac since it came up,
    /// or the user is on another display.
    static func asksAgain(open seconds: TimeInterval, idle: TimeInterval, elsewhere: Bool = false) -> Bool {
        seconds >= 5 && (idle > 5 || elsewhere)
    }
}

enum SetupPrompt {
    /// Whether to ask for an AI at launch. Someone from an older version who was never checked is not asked: their first
    /// request looks for the AI they already use.
    static func needed(chosen: Connection?, checked: Bool, existingUser: Bool) -> Bool {
        chosen == nil && (checked || !existingUser)
    }
}

/// What happens when the wait for the rest of a WAIT request runs out.
enum WaitingRest: Equatable {
    case act, waitAgain, giveUp

    static func next(talking: Bool, usual: Bool) -> WaitingRest {
        guard usual else { return .giveUp }
        return talking ? .waitAgain : .act
    }
}

/// What a new request does before a shortcut, a spoken command or a routine runs.
enum RequestStart {
    static let partlyDoneNote = "\n\n[From Glide, not the user] The user pressed Try again. Part of this may already be done. Check the screen first and never repeat a step that already took effect."

    /// "Stop, stop" and "okay stop please" mean the same as "stop". Only as the whole request: "stop the timer" is a task.
    static func saysStop(_ text: String) -> Bool {
        let around: Set<String> = ["ok", "okay", "hey", "please", "glide", "now"]
        var words = Routines.words(of: text)
        while let first = words.first, around.contains(first) { words.removeFirst() }
        while let last = words.last, around.contains(last) { words.removeLast() }
        words = words.enumerated().filter { $0.offset == 0 || words[$0.offset - 1] != $0.element }.map(\.element)
        return DoNotInterrupt.isStop(words.joined(separator: " "))
    }

    /// A slow scroll would fight anything but its own commands. The gate starts fresh, as it does for the model, so a
    /// Stop, an unused approval or grants from the request before do not carry over. A running task keeps its gate.
    static func begin(_ text: String, working: Bool, action: NativeAction?, gate: SafetyGate, scroller: AutoScroller = .shared) {
        if case .some(.autoScroll) = action {} else { scroller.stop() }
        if !working { gate.begin(request: text) }
    }

    /// Words that change or end the slow scroll now running, which need no check that they are for Glide.
    static func steersScroll(_ utterance: String, running: Bool = AutoScroller.shared.running) -> Bool {
        running && NativeParser.autoScroll(NativeParser.normalized(utterance).map { $0.lowercased() }, running: true) != nil
    }
}

enum SavedNames {
    /// True while what has been said so far could still become the name of a saved task ("open slack" of "Open Slack"),
    /// which must run that task and not the plain command.
    static func mayBegin(with partial: String, names: [String]) -> Bool {
        let said = Routines.words(of: partial)
        var bare = said
        if let first = bare.first, ["run", "do", "start"].contains(first) { bare.removeFirst() }
        let ways = [said, bare].filter { !$0.isEmpty }
        return names.contains { name in
            let words = Routines.words(of: name)
            return ways.contains { words.starts(with: $0) }
        }
    }
}

/// A finish that belongs to no running task: a second one after Stop's own fallback ended the task, or a late
/// stop that would otherwise end the next task. A stop the app asked for sets `stopping`; the agent's own stops
/// (its step limit) come tagged, since the app never asked for them.
enum FinishGuard {
    static func isStale(_ event: AgentEvent, working: Bool, stopping: Bool) -> Bool {
        switch event {
        case .finished, .failed: return !working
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
