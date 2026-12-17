import AppKit

/// Voice typing: hold the dictation key, speak, and the words land where the cursor is.
/// It has its own microphone session and never sends anything to the assistant.
@MainActor
final class Dictate {
    /// The microphone is about to be used; hands-free must stop listening.
    var onBegin: () -> Void = {}
    /// Dictation is over, however it ended.
    var onEnd: () -> Void = {}
    /// False while something else owns the microphone.
    var canBegin: () -> Bool = { true }
    var isWorking: () -> Bool = { false }

    private let ui: ScreenUI
    private let voice = Voice()
    private var press = DictationPress()
    private var monitors: [Any] = []
    private var tapTimer: Timer?
    private var showTimer: Timer?
    private var polish: TextPolish?
    private var recording = false
    private var finishing = false

    init(ui: ScreenUI) {
        self.ui = ui
    }

    var enabled: Bool { !monitors.isEmpty }
    /// True from the key going down until the text has been placed.
    var busy: Bool { recording || finishing }

    /// Another use of Glide is starting. A locked dictation may hold minutes of speech, so it is finished;
    /// a held key at this point was only the start of a shortcut.
    func makeWay() {
        let locked = press.locked
        press.reset()
        if locked { finish() } else { cancel() }
    }

    func setEnabled(_ on: Bool) {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if recording { cancel() }
        press.reset()
        guard on else { return }
        let flags: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated { self?.flagsChanged(event) }
        }
        let key: (NSEvent) -> Void = { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
            MainActor.assumeIsolated {
                guard let self, self.press.active else { return }
                self.apply(self.press.otherKey(escape: event.keyCode == 53))
            }
        }
        // Global monitors see other apps' events, local ones see Glide's own windows.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags),
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { flags($0); return $0 },
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: key),
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { key($0); return $0 },
        ].compactMap { $0 }
    }

    private func flagsChanged(_ event: NSEvent) {
        let dictationKey = Prefs.dictationKey
        guard event.keyCode == dictationKey.keyCode else {
            if press.active, !press.locked { apply(press.otherKey(escape: false)) }
            return
        }
        let down = event.modifierFlags.rawValue & dictationKey.mask != 0
        let now = event.timestamp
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
            show("Press \(Prefs.dictationKey.short) to finish")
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
            finish(copyOnly: true)
        case .cancel:
            cancel()
        }
    }

    /// The listening pill replaces Glide's input field, so it stays away while the user is dictating into that.
    private func show(_ label: String, busy: Bool = false) {
        if !ui.typingInField { ui.showDictating(label, busy: busy) }
    }

    /// A paste posted while the dictation key is still down can arrive as ⌘⌥V.
    private func waitForKeyRelease() async {
        let mask = UInt64(Prefs.dictationKey.mask)
        for _ in 0..<20 where CGEventSource.flagsState(.hidSystemState).rawValue & mask != 0 {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func begin() {
        onBegin()
        do {
            // What is being said is not shown: a calm capsule with moving bars is all the user needs.
            try voice.start { _ in }
        } catch {
            press.reset()
            onEnd()
            ui.flash(error.localizedDescription, seconds: 5)
            return
        }
        recording = true
        // Shown after a beat, so using the key for a shortcut doesn't flash anything.
        showTimer = Timer.scheduledTimer(withTimeInterval: DictationPress.shortest, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.showTimer = nil
                guard self.recording, !self.press.locked else { return }
                self.show("")
                if self.polish == nil, Prefs.dictationCleanup { self.polish = TextPolish(cleanup: true) }
            }
        }
    }

    private func cancel() {
        tapTimer?.invalidate()
        let shown = showTimer == nil
        showTimer?.invalidate()
        showTimer = nil
        polish?.cancel()
        polish = nil
        guard recording else { return }
        recording = false
        voice.cancel()
        if shown, !ui.typingInField { ui.restore(working: isWorking()) }
        onEnd()
    }

    private func finish(copyOnly: Bool = false) {
        tapTimer?.invalidate()
        showTimer?.invalidate()
        showTimer = nil
        guard recording else { return }
        recording = false
        finishing = true
        show("", busy: true)
        let warm = polish
        polish = nil
        Task { @MainActor in
            var text = await voice.finish()
            text = await Self.finalText(text, warm: warm)
            await waitForKeyRelease()
            finishing = false
            onEnd()
            let ownField = ui.typingInField
            guard !text.isEmpty else {
                if !ownField { ui.restore(working: isWorking()) }
                if !ownField { ui.flash(voice.whyNothing, seconds: voice.whyNothing.count > 40 ? 8 : 2) }
                return
            }
            let working = isWorking()
            let plan = copyOnly ? .copy : ownField ? .paste : TextInsert.plan(for: working ? nil : TextInsert.currentFocus(), glideIsWorking: working)
            switch TextInsert.insert(text, plan: plan) {
            case .paste: if !ownField { ui.dictationDone(working: working) }
            case .pasteAndKeep: ui.flash("Typed. It's on your clipboard too", seconds: 2.5)
            case .copy:
                let trusted = AXIsProcessTrusted()
                ui.flash(trusted ? "Copied. Press ⌘V to paste it" : "Copied. To have it typed for you, allow Accessibility in Settings > Permissions", seconds: trusted ? 4 : 7)
            }
        }
    }

    static func finalText(_ heard: String, warm: TextPolish?) async -> String {
        let text = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let hindi = TextPolish.hasDevanagari(text)
        let cleanup = Prefs.dictationCleanup
        guard !text.isEmpty, hindi || cleanup else {
            warm?.cancel()
            return text
        }
        if let better = await (warm ?? TextPolish(cleanup: cleanup)).run(text) { return better }
        return hindi ? TextPolish.romanizeLocally(text) : text
    }
}
