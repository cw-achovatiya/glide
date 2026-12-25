import AppKit

private extension DictationKey {
    /// The modifier without its side. macOS always reports this one for a held key, so a key that is still down is
    /// never taken for released.
    var eitherSide: CGEventFlags {
        switch self {
        case .rightOption: return .maskAlternate
        case .rightCommand: return .maskCommand
        case .rightControl: return .maskControl
        case .rightShift: return .maskShift
        case .fn: return .maskSecondaryFn
        }
    }
}

/// Voice typing: hold the dictation key, speak, and the words land where the cursor is.
/// It has its own microphone session and never sends anything to the assistant.
@MainActor
final class Dictate {
    /// The microphone is about to open; hands-free must let go of it first, or its echo cancellation
    /// closing afterwards leaves this recording silent.
    var onOpen: () -> Void = {}
    /// The key is really being used to dictate.
    var onBegin: () -> Void = {}
    /// Dictation is over, however it ended.
    var onEnd: () -> Void = {}
    /// False while something else owns the microphone.
    var canBegin: () -> Bool = { true }
    var isWorking: () -> Bool = { false }

    private let ui: ScreenUI
    private let voice = Voice()
    /// Replaced in tests, which have no microphone.
    lazy var openMicrophone: () throws -> Void = { [voice] in try voice.start { _ in } }
    lazy var opensBluetooth: () -> Bool = { AudioRoute.opensBluetooth }
    lazy var modelNotice: () async -> String? = { [voice] in await voice.modelNotice() }
    /// The rest of what tests replace: they have no speech, keyboard, other apps or clipboard of the user's.
    lazy var transcribe: () async -> String = { [voice] in await voice.finish() }
    lazy var transcribeAgain: () async -> String = { [voice] in await voice.retryLast() }
    lazy var readSelection: () async -> String? = { await Pointing.selection(limit: Dictate.longestSelection) }
    lazy var startEditor: () -> TextPolish = { TextPolish(prompt: TextPolish.editPrompt) }
    lazy var editText: (TextPolish, String, String) async -> String? = { await $0.edit($1, $2) }
    lazy var frontBundle: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    lazy var copy: (String) -> Void = { Clipboard.write($0, to: .general, temporary: false) }
    lazy var keyIsDown: () -> Bool = { CGEventSource.flagsState(.hidSystemState).contains(Prefs.dictationKey.eitherSide) }
    lazy var frontApp: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    lazy var focus: () async -> TextInsert.Focus? = { await TextInsert.currentFocus() }
    lazy var insert: (String, TextInsert.Plan) async -> TextInsert.Plan = { await TextInsert.insert($0, plan: $1) }
    private var press = DictationPress()
    private var monitors: [Any] = []
    private var watchesForSleep = false
    private var tapTimer: Timer?
    private var showTimer: Timer?
    private var releaseTimer: Timer?
    /// Checks in a row that found the key up although its release never arrived.
    private var missedReleases = 0
    /// When the key went down, in system uptime.
    private var began: TimeInterval = 0
    private var polish: TextPolish?
    private var recording = false
    private var finishing = false
    /// Counts recordings that ended, so words that arrive after Esc dropped them go nowhere.
    private var round = 0
    private var microphoneLost = false
    /// `onBegin()` has run for this press.
    private var begun = false
    /// The microphone is a Bluetooth one, so it opens once the key turns out to be held.
    private var waitingToOpen = false
    /// The microphone failed at key-down; shown only if the key turns out to be held.
    private var startError: String?
    /// What the capsule says while recording, put back when a silent microphone comes to life.
    private var label = ""
    private var silent = false
    private var toldUnsupported = false

    static let longestSelection = 6_000
    /// The selected text this recording says how to change, instead of being typed itself.
    private var edit: (selection: String, app: pid_t?, polish: TextPolish)?
    private var openingEdit = false
    /// The AI call for a finished edit, ended when the user drops it.
    private var changing: TextPolish?

    /// The newest dictations, only in memory.
    private var history: [(heard: String, text: String)] = []
    static let historyLimit = 10

    init(ui: ScreenUI) {
        self.ui = ui
        voice.onSilent = { [weak self] in self?.microphoneSilent(true) }
        voice.onFirstSound = { [weak self] in self?.microphoneSilent(false) }
        voice.onMicrophoneLost = { [weak self] in
            guard let self, self.recording else { return }
            self.microphoneLost = true
            self.press.reset()
            self.finish()
        }
    }

    var enabled: Bool { !monitors.isEmpty }
    /// True from the key going down until the text has been placed.
    var busy: Bool { recording || finishing }

    /// Another use of Glide is starting. A locked dictation may hold minutes of speech, so it is finished;
    /// a held key at this point was only the start of a shortcut.
    func makeWay() {
        let keep = press.locked && edit == nil
        press.reset()
        if keep { finish() } else { cancel() }
    }

    /// The Finish button of a locked dictation.
    func finishNow() {
        guard recording else { return }
        press.reset()
        finish()
    }

    /// The Discard button: nothing is typed or copied.
    func discard() {
        press.reset()
        cancel()
    }

    func microphoneSilent(_ now: Bool) {
        guard recording else { return }
        silent = now
        if begun { showRecording() }
    }

    private func showRecording() {
        show(silent ? "No sound from the mic" : label, locked: press.locked, arming: silent || !voice.heardSound)
    }

    /// The Globe key can send a key of its own beside the modifier, which is not the user pressing another key.
    static func isGlobeEcho(_ keyCode: UInt16, _ key: DictationKey) -> Bool { key == .fn && keyCode == 179 }

    func setEnabled(_ on: Bool) {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        makeWay()
        guard on else { return }
        stopWhenTheUserLeaves()
        let flags: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated { self?.flagsChanged(event) }
        }
        let key: (NSEvent) -> Void = { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
            MainActor.assumeIsolated {
                guard let self, !Self.isGlobeEcho(event.keyCode, Prefs.dictationKey) else { return }
                if self.press.active { return self.apply(self.press.otherKey(escape: event.keyCode == 53)) }
                // Holding Esc to end a locked dictation repeats it, and that must not drop the words just kept.
                if event.keyCode == 53, !event.isARepeat { self.dropTranscription() }
            }
        }
        let mouse: (NSEvent) -> Void = { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
            MainActor.assumeIsolated { self?.mouseDown() }
        }
        // Global monitors see other apps' events, local ones see Glide's own windows.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags),
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { flags($0); return $0 },
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: key),
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { key($0); return $0 },
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: mouse),
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { mouse($0); return $0 },
        ].compactMap { $0 }
    }

    /// A click just after the key went down means the key is part of it, like ⌥-dragging a file. Later on it is only
    /// the user clicking somewhere while they talk.
    func mouseDown() {
        guard press.active, !press.locked, ProcessInfo.processInfo.systemUptime - began < 0.5 else { return }
        apply(press.otherKey(escape: false))
    }

    /// A locked dictation would go on recording the room behind a locked screen.
    private func stopWhenTheUserLeaves() {
        guard !watchesForSleep else { return }
        watchesForSleep = true
        let stop: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.keepAndStop() } }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main, using: stop)
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: stop)
    }

    /// Ends the recording and keeps the words on the clipboard; nothing is typed.
    func keepAndStop() {
        guard recording || waitingToOpen else { return }
        press.reset()
        if edit == nil { finish(copyOnly: true) } else { cancel() }
    }

    private func flagsChanged(_ event: NSEvent) {
        let dictationKey = Prefs.dictationKey
        guard event.keyCode == dictationKey.keyCode else {
            if press.active, !press.locked { apply(press.otherKey(escape: false)) }
            return
        }
        keyChanged(down: event.modifierFlags.rawValue & dictationKey.mask != 0, at: event.timestamp)
    }

    func keyChanged(down: Bool, at now: TimeInterval) {
        if down {
            if !press.active, finishing || !canBegin() { return }
            apply(press.down(at: now))
        } else {
            apply(press.up(at: now))
        }
    }

    private func apply(_ action: DictationPress.Action) {
        switch action {
        case .none:
            break
        case .begin:
            begin()
        case .lock:
            tapTimer?.invalidate()
            guard engage() else { return }
            label = "Press \(Prefs.dictationKey.short) to finish"
            showRecording()
        case .waitForSecondTap:
            tapTimer?.invalidate()
            tapTimer = Timer.scheduledTimer(withTimeInterval: DictationPress.doubleTap, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.apply(self.press.tapExpired())
                }
            }
        case .finish:
            finish()
        case .keep:
            if edit == nil { finish(copyOnly: true) } else { cancel() }
        case .cancel:
            cancel()
        }
    }

    /// The listening pill replaces Glide's input field, so it stays away while the user is dictating into that.
    private func show(_ label: String, busy: Bool = false, locked: Bool = false, arming: Bool = false) {
        if !ui.typingInField { ui.showDictating(label, busy: busy, locked: locked, arming: arming) }
    }

    /// A paste posted while the dictation key, or the keys of a shortcut, are still down can arrive as ⌘⌥V.
    private func waitForKeyRelease(shortcut: Bool = false) async {
        let keys: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let mask = shortcut ? keys.rawValue : UInt64(Prefs.dictationKey.mask)
        for _ in 0..<20 where CGEventSource.flagsState(.hidSystemState).rawValue & mask != 0 {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// macOS sometimes never delivers the key release, which would leave the microphone open.
    func checkRelease() {
        guard press.active else {
            releaseTimer?.invalidate()
            return
        }
        guard !press.locked, tapTimer?.isValid != true, !keyIsDown() else {
            missedReleases = 0
            return
        }
        missedReleases += 1
        guard missedReleases >= 3 else { return }
        apply(press.up(at: ProcessInfo.processInfo.systemUptime))
    }

    /// Recording starts on key-down so no word is lost, but the key may only be Option for a character (@ € { on many layouts).
    func begin() {
        startError = nil
        microphoneLost = false
        silent = false
        label = ""
        began = ProcessInfo.processInfo.systemUptime
        missedReleases = 0
        releaseTimer?.invalidate()
        releaseTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                self.checkRelease()
            }
        }
        // A headset drops to call quality each time its microphone opens, too much for a key that types a character.
        waitingToOpen = opensBluetooth()
        if !waitingToOpen { open() }
        // Everything the user notices waits a beat, so using the key for a character or shortcut changes nothing.
        showTimer = Timer.scheduledTimer(withTimeInterval: DictationPress.shortest, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.showTimer = nil
                // A quick tap waits for a possible second one; `.lock` engages then.
                guard self.press.active, !self.press.locked, self.tapTimer?.isValid != true, self.engage(), self.recording else { return }
                self.showRecording()
                if self.polish == nil, Prefs.dictationCleanup, !TextPolish.isResting {
                    self.polish = TextPolish(cleanup: true, place: TextPolish.Place(bundle: self.frontBundle()))
                }
            }
        }
    }

    private func open() {
        onOpen()
        do {
            // What is being said is not shown: a calm capsule with moving bars is all the user needs.
            try openMicrophone()
            recording = true
        } catch {
            startError = error.localizedDescription
            onEnd()
        }
    }

    /// The key is really being used to dictate: Glide stops talking.
    /// False when the microphone failed to start; the error is shown now, on a real hold only.
    private func engage() -> Bool {
        if waitingToOpen {
            waitingToOpen = false
            open()
        }
        if let startError {
            self.startError = nil
            press.reset()
            ui.flash(startError, seconds: 5)
            return false
        }
        if !begun {
            begun = true
            onBegin()
        }
        return true
    }

    private func cancel() {
        releaseTimer?.invalidate()
        tapTimer?.invalidate()
        showTimer?.invalidate()
        showTimer = nil
        startError = nil
        waitingToOpen = false
        polish?.cancel()
        polish = nil
        edit?.polish.cancel()
        edit = nil
        let shown = begun
        begun = false
        guard recording else { return }
        recording = false
        voice.cancel()
        if shown, !ui.typingInField { ui.restore(working: isWorking()) }
        // Safe when hands-free was never stopped: starting it again is a no-op while it runs.
        onEnd()
    }

    /// Esc while the words are still being worked out: they are dropped, and the key works again at once.
    func dropTranscription() {
        guard finishing else { return }
        finishing = false
        round += 1
        changing?.cancel()
        changing = nil
        if !ui.typingInField, canBegin() { ui.restore(working: isWorking()) }
        onEnd()
    }

    /// Where the words go once they are ready. The user may have gone elsewhere in the meantime, and then only the
    /// clipboard is safe. `samePlace`: the app in front, or Glide's own field, is still the one they spoke into.
    static func plan(copyOnly: Bool, samePlace: Bool, microphoneFree: Bool, ownField: Bool, working: Bool,
                     focus: @MainActor () -> TextInsert.Focus?) -> TextInsert.Plan {
        if copyOnly || !samePlace || !microphoneFree { return .copy }
        if ownField { return .paste }
        return TextInsert.plan(for: working ? nil : focus(), glideIsWorking: working)
    }

    private func finish(copyOnly: Bool = false) {
        releaseTimer?.invalidate()
        tapTimer?.invalidate()
        showTimer?.invalidate()
        showTimer = nil
        waitingToOpen = false
        guard recording else {
            // Released right at the hold threshold, before the timer could show the error.
            if startError != nil { _ = engage() }
            return
        }
        _ = engage()
        begun = false
        recording = false
        finishing = true
        show("", busy: true)
        let warm = polish
        polish = nil
        let edit = self.edit
        self.edit = nil
        round += 1
        let mine = round, app = frontApp(), inOwnField = ui.typingInField, lost = microphoneLost
        Task { @MainActor in
            let heard = await transcribe()
            guard mine == round else {
                warm?.cancel()
                edit?.polish.cancel()
                return
            }
            if let edit { return await change(edit, as: heard, round: mine, lost: lost) }
            await deliver(heard, warm: warm, round: mine, copyOnly: copyOnly, app: app, inOwnField: inOwnField, lost: lost)
        }
    }

    private func deliver(_ heard: String, warm: TextPolish? = nil, round mine: Int, copyOnly: Bool, app: pid_t?, inOwnField: Bool,
                         lost: Bool = false) async {
        let final = await Self.finalText(heard, warm: warm, place: TextPolish.Place(bundle: frontBundle()))
        await waitForKeyRelease()
        let target = final.text.isEmpty || ui.typingInField ? nil : await focus()
        guard mine == round else { return }
        finishing = false
        onEnd()
        let ownField = ui.typingInField
        // Push-to-talk has opened meanwhile, and its Listening bar must stay up while it records.
        let free = canBegin()
        guard !final.text.isEmpty else { return sayNothingHeard(lost: lost) }
        let working = isWorking()
        if target?.secure != true { remember(heard, final.text) }
        let plan = Self.plan(copyOnly: copyOnly, samePlace: frontApp() == app && ownField == inOwnField, microphoneFree: free,
                             ownField: ownField, working: working, focus: { target })
        var note: String?
        switch final.cleanUp {
        case .done, .notNeeded: break
        case .failed: note = "Typed without clean-up. The AI didn't answer"
        case .keyRefused: note = "Typed without clean-up. " + FriendlyError.keychainRefused
        case .unsupported:
            if !toldUnsupported { note = "Typed without clean-up. It works only with Claude or a custom server" }
            toldUnsupported = true
        }
        if lost { note = "Typed what Glide heard before the microphone was disconnected" }
        await place(final.text, plan, before: target?.before, ownField: ownField, free: free, round: mine, note: note)
    }

    /// Puts the text where `plan` says, and tells the user where it went.
    private func place(_ text: String, _ plan: TextInsert.Plan, before: String?, ownField: Bool, free: Bool, round mine: Int,
                       note: String? = nil) async {
        let code = !ownField && TypedRules.runsCode(frontBundle() ?? "")
        // A pasted line break can run what comes before it.
        let plan = code && text.contains(where: \.isNewline) ? .copy : plan
        let done = await insert(plan == .paste && !code ? DictatedText.joined(text, before: before) : text, plan)
        guard free, mine == round, !recording else { return }
        switch done {
        case .paste:
            guard !ownField else { return }
            var note = note
            if note == nil { note = await modelNotice() }
            guard mine == round, !recording else { return }
            if let note { ui.flash(note, seconds: note.count > 40 ? 8 : 4) } else { ui.dictationDone(working: isWorking()) }
        case .pasteAndKeep: ui.flash("Typed. It's on your clipboard too", seconds: 2.5)
        case .copy:
            let trusted = AXIsProcessTrusted()
            ui.flash(trusted ? "Copied. Press ⌘V to paste it" : "Copied. To have it typed for you, allow Accessibility in Settings > Permissions", seconds: trusted ? 4 : 7)
        }
    }

    private func sayNothingHeard(lost: Bool) {
        let why = lost ? Self.lostNote : voice.whyNothing
        tell(why, seconds: why.count > 40 ? 8 : 2)
    }

    /// Never over push-to-talk's bar, nor over the user's typing.
    private func tell(_ text: String, seconds: Double) {
        guard !ui.typingInField, canBegin() else { return }
        ui.restore(working: isWorking())
        ui.flash(text, seconds: seconds)
    }

    private static let lostNote = "The microphone was disconnected. Connect it again, or pick another in Settings > Voice"

    enum CleanUp: Equatable { case notNeeded, done, failed, unsupported, keyRefused }

    static func finalText(_ heard: String, warm: TextPolish?, place: TextPolish.Place? = nil, cleanup: Bool = Prefs.dictationCleanup,
                          resting: Bool = TextPolish.isResting, words: String = Prefs.personalWords,
                          hindiInRoman: Bool = VoicePrefs.hindiInRoman) async -> (text: String, cleanUp: CleanUp) {
        var text = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let hindi = hindiInRoman && TextPolish.hasDevanagari(text)
        var state = CleanUp.notNeeded
        // Two or three words have nothing to tidy, and waiting for the AI would only slow them down.
        if hindi || (cleanup && text.split(whereSeparator: \.isWhitespace).count > 3) {
            var better: String?
            var missed = CleanUp.failed
            if resting {
                warm?.cancel()
            } else {
                let polish = warm ?? TextPolish(cleanup: cleanup, place: place)
                better = await polish.run(text)
                missed = polish.unsupported ? .unsupported : polish.keyRefused ? .keyRefused : .failed
            }
            if cleanup { state = better != nil ? .done : missed }
            text = better ?? (hindi ? TextPolish.romanizeLocally(text) : text)
        } else {
            warm?.cancel()
        }
        return (DictatedText.replacing(DictatedText.rules(in: words), in: DictatedText.withBreaks(text)), state)
    }

    // MARK: The last dictations

    /// Audio that came back empty is still there to try again.
    var canRetry: Bool { voice.canRetry && !busy && canBegin() }

    /// Works out the failed recording again. The result is only copied: the user is in a menu now, not in the text.
    func retry() {
        guard !busy, canBegin() else { return }
        finishing = true
        round += 1
        show("", busy: true)
        let mine = round, app = frontApp()
        Task { @MainActor in
            let heard = await transcribeAgain()
            guard mine == round else { return }
            await deliver(heard, round: mine, copyOnly: true, app: app, inOwnField: ui.typingInField)
        }
    }

    private func remember(_ heard: String, _ text: String) {
        history.append((heard, text))
        history = history.suffix(Self.historyLimit)
    }

    var lastText: String? { history.last?.text }
    /// What was heard, when what was typed differs from it.
    var lastAsSpoken: String? { history.last.flatMap { $0.heard == $0.text ? nil : $0.heard } }
    var remembered: Int { history.count }

    func copyLast(asSpoken: Bool = false) {
        guard let text = asSpoken ? lastAsSpoken : lastText else { return }
        copy(text)
        tell("Copied", seconds: 1.5)
    }

    /// Types the last dictation again, for one that landed in the wrong place.
    func pasteLast() {
        guard !busy, canBegin(), let text = lastText else { return }
        let mine = round, app = frontApp(), inOwnField = ui.typingInField
        Task { @MainActor in
            await waitForKeyRelease(shortcut: true)
            guard mine == round, !busy else { return }
            let target = ui.typingInField ? nil : await focus()
            guard mine == round, !busy else { return }
            let ownField = ui.typingInField, free = canBegin()
            let plan = Self.plan(copyOnly: false, samePlace: frontApp() == app && ownField == inOwnField, microphoneFree: free,
                                 ownField: ownField, working: isWorking(), focus: { target })
            await place(text, plan, before: target?.before, ownField: ownField, free: free, round: mine)
        }
    }

    func forget() { history = [] }

    // MARK: Changing the selected text

    /// First press: say how to change the selected text. Second press: done.
    func editSelection() {
        if edit != nil { return finishNow() }
        guard !busy, !openingEdit, canBegin() else { return }
        openingEdit = true
        let app = frontApp()
        Task { @MainActor in
            let selection = await readSelection()
            openingEdit = false
            guard !busy, canBegin(), frontApp() == app else { return }
            guard let selection else { return tell("Select some text first", seconds: 3) }
            guard selection.count <= Self.longestSelection else { return tell("Select a shorter piece of text", seconds: 3) }
            // As a locked dictation: it goes on with no key held.
            _ = press.down(at: 0)
            _ = press.up(at: 0)
            _ = press.down(at: 0)
            begin()
            guard engage() else { return }
            edit = (selection, app, startEditor())
            label = "Say what to change"
            showRecording()
        }
    }

    private func change(_ edit: (selection: String, app: pid_t?, polish: TextPolish), as heard: String, round mine: Int, lost: Bool) async {
        let instruction = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        var edited: String?
        if instruction.isEmpty {
            edit.polish.cancel()
        } else {
            changing = edit.polish
            edited = await editText(edit.polish, edit.selection, instruction)
            guard mine == round else { return }
            changing = nil
        }
        await waitForKeyRelease(shortcut: true)
        let target = edited != nil ? await focus() : nil
        // Read again last, so nothing is pasted over text the user has moved on to.
        let unchanged = edited != nil ? await readSelection() == edit.selection : false
        guard mine == round else { return }
        finishing = false
        onEnd()
        guard !instruction.isEmpty else { return sayNothingHeard(lost: lost) }
        guard let edited else {
            return tell(edit.polish.unsupported ? "Changing text works only with Claude or a custom server" : edit.polish.keyRefused ? FriendlyError.keychainRefused : "The AI couldn't change the text, so it is as it was. Try again", seconds: 5)
        }
        let free = canBegin()
        let plan = Self.plan(copyOnly: false, samePlace: unchanged && frontApp() == edit.app, microphoneFree: free, ownField: false,
                             working: isWorking(), focus: { target })
        await place(edited, plan, before: nil, ownField: false, free: free, round: mine)
    }
}
