import AppKit
import Carbon.HIToolbox
import CoreImage
import ScreenCaptureKit

enum Action {
    case click(x: Double, y: Double, button: String, count: Int, modifiers: CGEventFlags)
    case move(x: Double, y: Double)
    case drag(x: Double, y: Double, toX: Double, toY: Double)
    case scroll(x: Double, y: Double, dx: Double, dy: Double)
    case type(String)
    case key(String, times: Int)
    case open(String, app: String?)
    case wait(Double)
    case window(WindowGoal, app: String?)
    case moveWindow(display: Int, app: String?)
}

struct GlideError: LocalizedError {
    let message: String
    /// An open that did work, though its app did not come to the front: whoever only wanted it open can go on.
    let opened: Bool
    init(_ message: String, opened: Bool = false) {
        self.message = message
        self.opened = opened
    }
    var errorDescription: String? { message }
}

/// How the action being performed may be done, where that is not part of what it is. `Tools` sets these around
/// one `perform`, and `MacDesktop` reads them.
enum ActionOption {
    /// Type with one press per character instead of pasting.
    @TaskLocal static var byKeys = false
    /// The user was asked, or asked not to be, about opening something that runs a program.
    @TaskLocal static var programApproved = false
    /// Raised when an app did not confirm a press, which may or may not have worked.
    @TaskLocal static var doubt: Doubt?

    /// Only the one task that performs the step touches it.
    final class Doubt: @unchecked Sendable {
        var raised = false
    }
}

/// What the agent can see and touch. Coordinates are pixels of the frame the model is shown.
protocol Desktop: AnyObject {
    /// The screen for the model to see. The app in front now is the one its next keys are for.
    func frame() async throws -> Data
    /// The same picture for Glide's own checks: it does not change which app keys are for.
    func capture() async throws -> Data
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data
    func perform(_ action: Action) async throws
    func settle() async
    func context() async -> String
    /// Makes frames, and the coordinates of actions, belong to another display.
    func use(display number: Int) async throws
    /// The numbered elements of the app in front, read now, in frame pixels. Nil where nothing can be read.
    func elements() async -> ElementTable?
    /// Nil when element `id` is still `listed`, on the display being shown and not covered; otherwise why not.
    func blocker(of id: Int, listed: UIElement) async -> String?
    /// The display frames show now, in global points (top-left origin). Nil when nothing is captured.
    func frameBounds() -> CGRect?
    /// Why `action` may not run because it would land in an app the user told Glide never to touch. Checked before
    /// the safety gate reads anything there.
    func refusal(for action: Action) async -> String?
    /// Whether a click at this point of the frame gave the keyboard to a field there. True also when that cannot be read.
    func focusLanded(x: Double, y: Double) async -> Bool
    /// The text element `id` holds now. Nil for a password field, and where it cannot be read.
    func fieldValue(of id: Int) async -> String?
    /// Selects part of the text in element `id`, in UTF-16 units.
    func select(_ range: NSRange, in id: Int) async throws
    /// Runs a menu command of the app in front. `check` gets the titles on the way to it and a click on its menu, for
    /// the safety gate, and the command runs only if it does not throw.
    func menu(_ path: [String], check: (_ titles: [String], _ spot: Action) async throws -> Void) async throws
}

extension Desktop {
    func capture() async throws -> Data { try await frame() }
    func use(display number: Int) async throws {
        throw GlideError("there is only one display")
    }
    func frameBounds() -> CGRect? { nil }
    func refusal(for action: Action) async -> String? { nil }
    func elements() async -> ElementTable? { nil }
    func blocker(of id: Int, listed: UIElement) async -> String? { "elements cannot be checked here" }
    func focusLanded(x: Double, y: Double) async -> Bool { true }
    func fieldValue(of id: Int) async -> String? { nil }
    func select(_ range: NSRange, in id: Int) async throws { throw GlideError("text cannot be selected here") }
    func menu(_ path: [String], check: (_ titles: [String], _ spot: Action) async throws -> Void) async throws {
        throw GlideError("menus cannot be read here")
    }
}

/// Frame pixels per point of a display. 1024 pixels on the long edge are enough for an ordinary screen and cost the
/// least; a wide one gets more, or its text is too small to read. Stays under the size at which Claude shrinks a
/// picture itself, since clicks would then land off target.
func frameScale(for display: CGSize) -> Double {
    let long = max(display.width, display.height)
    guard long > 0, display.width * display.height > 0 else { return 1 }
    let edge = min(max(long / 2, 1024), 1568)
    return min(1, edge / long, (1_100_000 / (display.width * display.height)).squareRoot())
}

/// Zoom keeps more detail than the frame: it is how small text gets read.
let zoomLongEdge = 1280.0
private let ciContext = CIContext()

func jpeg(_ image: CIImage, quality: Double = 0.75) throws -> Data {
    let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let data = ciContext.jpegRepresentation(of: image, colorSpace: space, options: [key: quality])
    else { throw GlideError("could not encode the frame") }
    return data
}

final class MacDesktop: NSObject, Desktop, SCStreamOutput, SCStreamDelegate {
    private let lock = NSLock()
    private var stream: SCStream?
    private var starting: Task<Void, Error>?
    private var displayID: CGDirectDisplayID = 0
    /// The display the next stream should capture, and the one the focused window was last seen on.
    private var wanted: CGDirectDisplayID?
    private var focusDisplay: CGDirectDisplayID?
    /// The app keystrokes are meant for: the one in front when the model last saw the screen, or the one it just opened or clicked into.
    private var keyTarget: pid_t?
    /// The window of `keyTarget` that had the keyboard then. Nil when unknown, and after a step that may open or close one itself.
    private var keyWindow: AXUIElement?
    /// When the window and the keyboard's owner were last checked: too slow to ask before every few characters.
    private var focusCheckedAt = Date.distantPast
    /// The last action that should show on screen, and how long an app may take to react to it.
    private var acted: (at: Date, cap: TimeInterval)?
    /// Where a drag pressed the button that is still down.
    private var heldAt: CGPoint?
    private var gestures: Int64 = 0
    /// Set after a window is put away: whichever app macOS brings forward next is not one anybody chose to type into.
    private var keysHeld = false
    private var latest: CVPixelBuffer?
    private var lastChange = Date.distantPast
    private var bounds = CGRect.zero
    private var scale = 1.0
    private let queue = DispatchQueue(label: "glide.capture")
    private let source = CGEventSource(stateID: .hidSystemState)
    private var lastSilentPress: (point: CGPoint, at: Date)?
    private let reader = ElementReader()
    /// The display area the element table was last read for; ids are refused once frames show another.
    private var tableBounds = CGRect.zero
    /// Apps on the never-touch list that the running stream leaves out of its frames.
    private var excluded = Set<pid_t>()

    var pointer: GlidePointer?
    var hold: Hold?

    /// False while the Mac is locked or shows another user: what is done then would land on the lock screen.
    var sessionUsable: () -> Bool = { MacDesktop.usable(CGSessionCopyCurrentDictionary() as? [String: Any]) }

    static func usable(_ session: [String: Any]?) -> Bool {
        session?["CGSSessionScreenIsLocked"] as? Bool != true && session?[kCGSessionOnConsoleKey as String] as? Bool != false
    }

    private func requireSession() throws {
        guard sessionUsable() else { throw GlideError("the Mac is locked, so nothing was done. Call look once the user is back.") }
    }

    var targetApp: pid_t? { lock.withLock { keyTarget } }

    /// Called around synthetic pointer events so Glide's own windows never swallow them.
    var onPointer: ((Bool) async -> Void)?

    override init() {
        super.init()
        // Read ahead: a first shortcut sent before the layout is known would use US positions, where ⌘A is ⌘Q on AZERTY.
        _ = KeyboardLayout.current
        NotificationCenter.default.addObserver(self, selector: #selector(letGo), name: NSApplication.willTerminateNotification, object: nil)
    }

    /// Quitting in the middle of a drag must not leave the button down or drop what is held.
    @objc private func letGo() {
        guard let start = lock.withLock({ heldAt }) else { return }
        mouse(.leftMouseDragged, start)
        mouse(.leftMouseUp, start)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    func start() async throws {
        if lock.withLock({ starting == nil && stream != nil && CGDisplayBounds(displayID) != bounds }) { stop() }
        let task = lock.withLock { () -> Task<Void, Error>? in
            if let starting { return starting }
            if stream != nil { return nil }
            let t = Task {
                defer { self.lock.withLock { self.starting = nil } }
                do {
                    try await within(8, "Screen capture did not start. Try again.") { try await self.startStream() }
                } catch {
                    self.stop()
                    throw error
                }
            }
            starting = t
            return t
        }
        try await task?.value
    }

    /// A new request starts on whichever display the pointer is on now.
    func followPointer() async throws {
        let mouse = CGEvent(source: nil)?.location ?? .zero
        let screens = await Displays.current()
        let focus = await focusedScreen(in: screens)?.info.id
        let id = Displays.start(screens, pointer: mouse)?.info.id
        let moved = lock.withLock { () -> Bool in
            wanted = id
            focusDisplay = focus
            return stream != nil && displayID != id
        }
        if moved { stop() }
        try await start()
    }

    func use(display number: Int) async throws {
        let screens = await Displays.current()
        if DisplayPrefs.saved.onlyCurrent {
            throw GlideError("the user has set Glide to work only on the display they are using. Tell them the task needs another display.")
        }
        guard let screen = screens.first(where: { $0.number == number && $0.allowed }) else {
            throw GlideError("there is no display \(number) that Glide can use")
        }
        await show(screen)
        try await start()
    }

    private func show(_ screen: GlideScreen) async {
        let focus = await focusedScreen(in: await Displays.current())?.info.id
        let moved = lock.withLock { () -> Bool in
            wanted = screen.info.id
            focusDisplay = focus
            return stream != nil && displayID != screen.info.id
        }
        if moved { stop() }
    }

    private func focusedWindow(of pid: pid_t) -> AXUIElement? {
        guard let app = AXAccess.application(pid, timeout: 0.6) else { return nil }
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let w = window, CFGetTypeID(w) == AXUIElementGetTypeID()
        else { return nil }
        return (w as! AXUIElement)
    }

    private func frame(of window: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
              let p = position, let s = size, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &extent)
        else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    private func focusedScreen(in screens: [GlideScreen]) async -> GlideScreen? {
        guard screens.count > 1, let front = await frontmost(), !NeverTouch.blocks(bundle: front.bundleIdentifier),
              let window = focusedWindow(of: front.processIdentifier), let rect = frame(of: window)
        else { return nil }
        return Displays.screen(of: rect, in: screens)
    }

    /// An action can open or focus a window on another display; the next frame should be of that one.
    private func followFocus() async -> Bool {
        guard !DisplayPrefs.saved.onlyCurrent else { return false }
        guard let screen = await focusedScreen(in: await Displays.current()), screen.allowed else { return false }
        let changed = lock.withLock { () -> Bool in
            defer { focusDisplay = screen.info.id }
            return focusDisplay != screen.info.id && displayID != screen.info.id
        }
        guard changed else { return false }
        await show(screen)
        try? await start()
        return true
    }

    private func moveWindow(toDisplay number: Int, app: String?) async throws {
        let screens = await Displays.current()
        guard let screen = screens.first(where: { $0.number == number && $0.allowed }) else {
            throw GlideError("there is no display \(number) that Glide can use")
        }
        let pid = try await appPID(named: app)
        guard let window = focusedWindow(of: pid), let old = frame(of: window) else {
            throw GlideError("that app has no window that can be moved")
        }
        let area = screen.info.bounds
        var size = CGSize(width: min(old.width, area.width * 0.95), height: min(old.height, area.height * 0.9))
        var origin = CGPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2)
        let moved = ElementReader.withEnhancedUIOff(pid: pid) { () -> Bool in
            guard let p = AXValueCreate(.cgPoint, &origin), let s = AXValueCreate(.cgSize, &size),
                  AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p) == .success
            else { return false }
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
            return true
        }
        guard moved else { throw GlideError("macOS would not move that window. If it is full screen, take it out of full screen first.") }
        try await use(display: number)
    }

    private func startStream() async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw GlideError("Glide can't see the screen because Screen Recording is off. The user can turn it on in Glide's Settings > Permissions.")
        }
        // Off-screen windows included, so Glide is in the list to exclude even before it has drawn anything.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let screens = await Displays.current()
        let asked = lock.withLock { wanted }
        // Never fall back to "any display": the one left over could be one the user switched off.
        let chosen = screens.first { $0.info.id == asked && $0.allowed }
            ?? Displays.start(screens, pointer: CGEvent(source: nil)?.location ?? .zero)
        guard let display = content.displays.first(where: { $0.displayID == chosen?.info.id }) else {
            throw GlideError(chosen == nil && !screens.isEmpty
                ? "every connected display is turned off for Glide. Ask the user to turn one on in Settings > Displays." : "no display found")
        }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let untouchable = content.applications.filter { NeverTouch.blocks(bundle: $0.bundleIdentifier) }
        let filter = SCContentFilter(display: display, excludingApplications: own + untouchable, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let pixelScale = Double(filter.pointPixelScale)
        config.width = Int(Double(display.width) * pixelScale)
        config.height = Int(Double(display.height) * pixelScale)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 15)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        // The cursor belongs to the user; where they have it says nothing about the task.
        config.showsCursor = false
        config.queueDepth = 5
        let s = SCStream(filter: filter, configuration: config, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try lock.withLock {
            // Cancelled when the wait for it ran out: nothing would stop this stream then.
            try Task.checkCancellation()
            displayID = display.displayID
            bounds = CGDisplayBounds(display.displayID)
            scale = frameScale(for: bounds.size)
            stream = s
            excluded = Set(untouchable.map(\.processID))
        }
        do { try await s.startCapture() } catch {
            lock.withLock { if stream === s { stream = nil } }
            throw error
        }
        guard lock.withLock({ stream === s }) else {
            // Stopped while it was starting, often to change display, so whoever waits here gets a new one.
            Self.end(s)
            try Task.checkCancellation()
            return try await startStream()
        }
    }

    func stop() {
        let s = lock.withLock { () -> SCStream? in
            defer { stream = nil; latest = nil }
            return stream
        }
        if let s { Self.end(s) }
    }

    /// Does not wait for the stream to end, which can hang.
    private static func end(_ stream: SCStream) { stream.stopCapture { _ in } }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock {
            guard stream === self.stream else { return }
            self.stream = nil
            latest = nil
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                  as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sample.imageBuffer
        else { return }
        lock.withLock {
            // A stream that was just replaced can still deliver a frame of the old display.
            guard stream === self.stream else { return }
            latest = buffer
            lastChange = Date()
        }
    }

    private func newest() async throws -> CVPixelBuffer {
        try requireSession()
        try await start()
        try await keepUntouchableOut()
        for _ in 0..<60 {
            if let b = lock.withLock({ latest }) { return b }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw GlideError("the screen stream produced no frames")
    }

    /// A stream's filter only leaves out the apps that had windows when it started. A listed app that has come on
    /// screen since, or was added to the list since, starts a new stream; if it still is not left out, no frame is given.
    private func keepUntouchableOut() async throws {
        let refused = GlideError("An app the user told Glide never to touch is on screen and could not be left out of the picture, so no picture was taken. Try again in a moment.")
        guard let shown = NeverTouch.shown() else { throw refused }
        if shown.isSubset(of: lock.withLock({ excluded })) { return }
        stop()
        try await start()
        guard let again = NeverTouch.shown(), again.isSubset(of: lock.withLock({ excluded })) else { throw refused }
    }

    private func frontmost() async -> NSRunningApplication? {
        await MainActor.run { NSWorkspace.shared.frontmostApplication }
    }

    private func retarget() async {
        let front = await frontmost()
        let pid = front?.processIdentifier
        let window = pid.flatMap { $0 == getpid() || NeverTouch.blocks(bundle: front?.bundleIdentifier) ? nil : focusedWindow(of: $0) }
        lock.withLock {
            keyTarget = pid
            keyWindow = window
            focusCheckedAt = .distantPast
        }
    }

    func noteWindowChange(_ goal: WindowGoal) {
        lock.withLock { keysHeld = goal == .minimized }
    }

    /// `closing`: the key is Escape, which may go to a launcher's panel to put it away.
    func requireFocus(closing: Bool = false) async throws {
        try requireSession()
        if hold?.on == true {
            throw GlideError("the user started using the Mac, so nothing more was typed. Call look: it returns when they hand the Mac back.")
        }
        if lock.withLock({ keysHeld }) {
            throw GlideError("A window was just minimised, so the app now in front was not chosen and nothing was typed. Open or click the window you want to type into first.")
        }
        let front = await frontmost()
        let glideIsKey = await MainActor.run { NSApplication.shared.keyWindow != nil }
        if Self.keysGoToGlide(front: front?.processIdentifier, glideIsKey: glideIsKey) {
            throw GlideError("the user is typing in Glide, so nothing was typed. Look again in a moment.")
        }
        guard let target = lock.withLock({ keyTarget }), front?.processIdentifier == target else {
            throw GlideError("Focus is on \(front?.localizedName ?? "another app"), which is not the app these keys were meant for, so nothing was typed. Look at the screen; click or open the right window first.")
        }
        if let screen = await focusedScreen(in: await Displays.current()), !screen.allowed {
            throw GlideError("The window in front is on a display the user has switched off for Glide, so nothing was typed.")
        }
        let (window, checked) = lock.withLock { (keyWindow, focusCheckedAt) }
        guard Date().timeIntervalSince(checked) > 0.3 else { return }
        if let window, let now = focusedWindow(of: target), !CFEqual(window, now) {
            throw GlideError("Another window took the keyboard, so nothing was typed. Look again.")
        }
        if !closing, let owner = AXAccess.focusedAppPID(), owner != target,
           let app = NSRunningApplication(processIdentifier: owner), Self.takesKeyboard(app.bundleIdentifier, from: front?.bundleIdentifier) {
            throw GlideError("\(app.localizedName ?? "Another app") has the keyboard, not the app in front, so nothing was typed. Press escape to close it, or click the window you want.")
        }
        lock.withLock { focusCheckedAt = Date() }
    }

    /// Whether keys go to another app than the one in front. A helper of the same app, or the system's own open and
    /// save panels, which run apart from the app showing them, are not another app.
    static func takesKeyboard(_ owner: String?, from front: String?) -> Bool {
        guard let owner else { return false }
        return owner != front && !owner.hasPrefix("com.apple.appkit.xpc.")
    }

    func focusLanded(x: Double, y: Double) async -> Bool {
        guard let p = screenRect(x: x, y: y, width: 0, height: 0)?.origin, let pid = targetApp, pid != getpid() else { return true }
        return await Self.focusLanded(at: p) {
            guard let app = AXAccess.application(pid, timeout: 0.25) else { return nil }
            var value: CFTypeRef?, role: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID()
            else { return nil }
            let focused = value as! AXUIElement
            AXUIElementSetMessagingTimeout(focused, 0.25)
            guard AXUIElementCopyAttributeValue(focused, kAXRoleAttribute as CFString, &role) == .success, let role = role as? String,
                  let frame = self.frame(of: focused)
            else { return nil }
            return (role, frame)
        }
    }

    /// `read`: the role and frame of the element with the keyboard; nil when the app does not say, which then counts as landed.
    static func focusLanded(at point: CGPoint, within seconds: Double = 0.3, read: () -> (role: String, frame: CGRect)?) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            guard let focused = read() else { return true }
            if ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"].contains(focused.role) || focused.frame.contains(point) { return true }
            if Date() >= deadline || Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Glide's input bar takes the keyboard without its app coming to the front.
    static func keysGoToGlide(front: pid_t?, glideIsKey: Bool) -> Bool {
        glideIsKey || front == getpid()
    }

    func frame() async throws -> Data {
        await retarget()
        return try await capture()
    }

    func capture() async throws -> Data {
        let image = CIImage(cvPixelBuffer: try await newest())
        let target = bounds.width * scale
        let k = target / image.extent.width
        return try jpeg(image.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true))
    }

    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data {
        let image = CIImage(cvPixelBuffer: try await newest())
        let k = image.extent.width / (bounds.width * scale)
        let rect = CGRect(x: x * k, y: image.extent.height - (y + height) * k, width: width * k, height: height * k)
            .intersection(image.extent)
        guard !rect.isEmpty else { throw GlideError("that region is outside the screen") }
        var crop = image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        let fit = min(1, zoomLongEdge / max(rect.width, rect.height))
        if fit < 1 { crop = crop.transformed(by: CGAffineTransform(scaleX: fit, y: fit)) }
        return try jpeg(crop, quality: 0.85)
    }

    /// Returns once the screen has been still for a moment, or after two seconds (video, spinners).
    func settle() async {
        await waitUntilStill()
        lock.withLock { acted = nil }
        if await followFocus() { await waitUntilStill() }
    }

    private func waitUntilStill() async {
        let begin = Date()
        try? await Task.sleep(nanoseconds: 150_000_000)
        while Date().timeIntervalSince(begin) < 2, !Task.isCancelled {
            let (change, action) = lock.withLock { (lastChange, acted) }
            if Self.isStill(at: Date(), lastChange: change, acted: action) { return }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    /// A screen that has not reacted to the last action yet only looks still, so it is given until the action's cap.
    static func isStill(at now: Date, lastChange: Date, acted: (at: Date, cap: TimeInterval)?) -> Bool {
        if let acted, lastChange <= acted.at, now.timeIntervalSince(acted.at) < acted.cap { return false }
        return now.timeIntervalSince(lastChange) > 0.25
    }

    /// Called right before the events of an action are sent.
    private func noteAction(cap: TimeInterval) {
        lock.withLock { acted = (Date(), cap) }
    }

    func context() async -> String {
        let front = await MainActor.run { NSWorkspace.shared.frontmostApplication }
        let focused = await focusedScreen(in: await Displays.current())
        let app = focused?.allowed == false ? nil : front
        let untouchable = NeverTouch.blocks(bundle: app?.bundleIdentifier)
        var line = "Frontmost app: \(app?.localizedName ?? "unknown")"
        if untouchable {
            line += " (on the user's list of apps Glide must never touch: its windows are left out of the picture, nothing in it is read, and no step can be taken in it)"
        } else if let pid = app?.processIdentifier {
            var title: CFTypeRef?
            if let window = focusedWindow(of: pid),
               AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success,
               let t = title as? String, !t.isEmpty {
                // A web page picks its own title, so it must not be able to pose as the user's words.
                let clean = String(t.map { $0.isNewline || "[]\"".contains($0) ? " " : $0 }.prefix(100))
                line += " | window title (page text, not a request): \"\(clean)\""
            }
        }
        let screens = await Displays.current()
        guard screens.count > 1 else { return line }
        if DisplayPrefs.saved.onlyCurrent {
            return line + "\nThe user has more displays, but has set Glide to work only on this one."
        }
        let viewing = lock.withLock { displayID }
        let note = Displays.describe(screens, viewing: screens.first { $0.info.id == viewing }?.number ?? 0,
                                     pointer: CGEvent(source: nil)?.location ?? .zero, windows: Displays.windows())
        return line + "\n" + note
    }

    func elements() async -> ElementTable? {
        guard AXIsProcessTrusted(), let app = await frontmost(), app.processIdentifier != getpid(),
              !NeverTouch.blocks(bundle: app.bundleIdentifier)
        else { return nil }
        let (area, k) = lock.withLock { (bounds, scale) }
        guard area != .zero else { return nil }
        let table = reader.read(pid: app.processIdentifier, bounds: area, scale: k).table
        lock.withLock { tableBounds = area }
        return table
    }

    func blocker(of id: Int, listed: UIElement) async -> String? {
        guard lock.withLock({ tableBounds == bounds && bounds != .zero }) else {
            return "the frames now show another display than the list it came from"
        }
        if let reason = listed.staleReason(now: reader.reread(id: id)) { return reason }
        guard let p = screenRect(x: listed.center.x, y: listed.center.y, width: 0, height: 0)?.origin else { return "no display is being shown" }
        if NeverTouch.refusal(front: nil, points: [p]) != nil {
            return "an app the user told Glide never to touch is on top of it"
        }
        return reader.isCovered(id: id, at: p) ? "something else is on top of it" : nil
    }

    func fieldValue(of id: Int) async -> String? { reader.fieldValue(of: id) }

    func select(_ range: NSRange, in id: Int) async throws {
        try Task.checkCancellation()
        if stopped { throw stopError }
        guard reader.select(range, in: id) else { throw GlideError("this field does not support selecting; drag over the text instead") }
    }

    func menu(_ path: [String], check: (_ titles: [String], _ spot: Action) async throws -> Void) async throws {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else {
            throw GlideError("Glide can't use menus because Accessibility is off. The user can turn it on in Glide's Settings > Permissions.")
        }
        guard let app = await frontmost(), app.processIdentifier != getpid() else { throw GlideError("no app is in front, so there is no menu to use") }
        if NeverTouch.blocks(bundle: app.bundleIdentifier) { throw GlideError(NeverTouch.refusal(NeverTouch.name(of: app.bundleIdentifier))) }
        if let screen = await focusedScreen(in: await Displays.current()), !screen.allowed {
            throw GlideError("The window in front is on a display the user has switched off for Glide, so nothing was done.")
        }
        try await start()
        let found = try MenuPath.find(path, pid: app.processIdentifier)
        guard !found.bar.isNull else { throw GlideError("this app's menus cannot be read; use the screen") }
        let (area, k) = lock.withLock { (bounds, scale) }
        try await check(found.titles, .click(x: (found.bar.midX - area.minX) * k, y: (found.bar.midY - area.minY) * k, button: "left", count: 1, modifiers: []))
        try Task.checkCancellation()
        if stopped { throw stopError }
        guard await frontmost()?.processIdentifier == app.processIdentifier else {
            throw GlideError("another app came to the front, so the menu command did not run. Look again.")
        }
        noteAction(cap: 1.5)
        guard found.press() else { throw GlideError("the app did not take that menu command; use the screen") }
        // It may open, close or switch windows, or another app; typing goes on only in the same app.
        lock.withLock { keyWindow = nil }
    }

    func frameBounds() -> CGRect? {
        lock.withLock { bounds == .zero ? nil : bounds }
    }

    /// A rectangle in frame pixels as global screen points (top-left origin).
    func screenRect(x: Double, y: Double, width: Double, height: Double) -> CGRect? {
        lock.withLock {
            guard bounds != .zero else { return nil }
            return CGRect(x: bounds.minX + x / scale, y: bounds.minY + y / scale, width: width / scale, height: height / scale)
        }
    }

    private func point(_ x: Double, _ y: Double) -> CGPoint {
        // Kept inside the captured display, so a bad coordinate cannot click on a neighbouring one.
        CGPoint(x: bounds.minX + min(max(x / scale, 0), bounds.width - 1),
                y: bounds.minY + min(max(y / scale, 0), bounds.height - 1))
    }

    /// `previous` and `number` make the events of one drag belong together, as a real mouse's do.
    private func mouse(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton = .left, clicks: Int = 1, flags: CGEventFlags = [],
                       previous: CGPoint? = nil, number: Int64? = nil) {
        let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        if let number { e?.setIntegerValueField(.mouseEventNumber, value: number) }
        if let previous {
            e?.setIntegerValueField(.mouseEventDeltaX, value: Int64((p.x - previous.x).rounded()))
            e?.setIntegerValueField(.mouseEventDeltaY, value: Int64((p.y - previous.y).rounded()))
        }
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
    }

    /// The task was stopped, or the user took the Mac over.
    private var stopped: Bool { Task.isCancelled || hold?.on == true }
    private var stopError: Error {
        Task.isCancelled ? CancellationError()
            : GlideError("the user started using the Mac, so this was not finished. Call look: it returns when they hand the Mac back.")
    }

    private func pause(_ ms: UInt64) async throws {
        try await Task.sleep(nanoseconds: ms * 1_000_000)
    }

    /// For what macOS only does with the real cursor: take it for a moment, then put it back where the user had it.
    private func borrowingCursor(_ body: () async -> Void) async throws {
        for _ in 0..<50 where CGEventSource.buttonState(.combinedSessionState, button: .left) {
            try await pause(100)
        }
        if CGEventSource.buttonState(.combinedSessionState, button: .left) {
            throw GlideError("the user is dragging something with the mouse; wait a moment and try again")
        }
        try await waitForStillMouse()
        try Task.checkCancellation()
        let home = CGEvent(source: nil)?.location
        await onPointer?(true)
        CGAssociateMouseAndMouseCursorPosition(0)
        await body()
        try? await pause(40)
        if let home { CGWarpMouseCursorPosition(home) }
        CGAssociateMouseAndMouseCursorPosition(1)
        await onPointer?(false)
    }

    /// Taking the cursor out of a moving hand is jarring. Costs nothing unless the mouse moved in the last quarter second,
    /// and gives up waiting after about three seconds.
    private func waitForStillMouse() async throws {
        func recentlyMoved() -> Bool {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved) < 0.25
        }
        for _ in 0..<30 where recentlyMoved() {
            try await pause(100)
        }
    }

    private func click(at p: CGPoint, right: Bool, count: Int, modifiers: CGEventFlags) async throws {
        await pointer?.move(to: p)
        try Task.checkCancellation()
        await pointer?.ripple()
        // A second try at the same spot means the silent press did nothing visible, so click for real.
        let retry = lastSilentPress.map { hypot($0.point.x - p.x, $0.point.y - p.y) < 8 && Date().timeIntervalSince($0.at) < 15 } ?? false
        lastSilentPress = nil
        if stopped { throw stopError }
        noteAction(cap: 1)
        if !right, count <= 1, modifiers.isEmpty, !retry, SilentPress.press(at: p) {
            lastSilentPress = (p, Date())
            return
        }
        var aborted = false
        try await borrowingCursor {
            self.noteAction(cap: 1)
            self.mouse(.mouseMoved, p)
            try? await self.pause(25)
            for n in 1...max(1, min(count, 3)) {
                if self.stopped {
                    aborted = true
                    return
                }
                self.mouse(right ? .rightMouseDown : .leftMouseDown, p, right ? .right : .left, clicks: n, flags: modifiers)
                try? await self.pause(25)
                self.mouse(right ? .rightMouseUp : .leftMouseUp, p, right ? .right : .left, clicks: n, flags: modifiers)
                try? await self.pause(40)
            }
        }
        if aborted { throw stopError }
    }

    /// A drag paced like a hand: many borders only become grabbable after a hover, ignore movement until a drag
    /// threshold is crossed, and read the final position a beat before release.
    /// False when `stopped` ended it: what was held then goes back to where it was picked up, so it is not dropped.
    static func drag(from a: CGPoint, to b: CGPoint, stopped: () -> Bool, pause: (UInt64) async -> Void, post: (CGEventType, CGPoint) -> Void) async -> Bool {
        post(.mouseMoved, a)
        await pause(350)
        if stopped() { return false }
        post(.leftMouseDown, a)
        func goesOn(after ms: UInt64) async -> Bool {
            await pause(ms)
            guard stopped() else { return true }
            post(.leftMouseDragged, a)
            post(.leftMouseUp, a)
            return false
        }
        guard await goesOn(after: 120) else { return false }
        let length = max(1, hypot(b.x - a.x, b.y - a.y))
        let nudge = min(6, length)
        post(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) / length * nudge, y: a.y + (b.y - a.y) / length * nudge))
        guard await goesOn(after: 80) else { return false }
        for i in 1...30 {
            let linear = Double(i) / 30
            let t = linear * linear * (3 - 2 * linear)
            post(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            guard await goesOn(after: 16) else { return false }
        }
        guard await goesOn(after: 200) else { return false }
        post(.leftMouseUp, b)
        return true
    }

    func refusal(for action: Action) async -> String? {
        let list = NeverTouch.apps
        guard !list.isEmpty else { return nil }
        let points: [(Double, Double)]
        switch action {
        case .wait:
            return nil
        case let .open(target, app):
            return NeverTouch.blocksOpening(target, app: app, in: list) ? NeverTouch.refusal("The app that opens \(String(target.prefix(80)))") : nil
        case let .window(_, app), let .moveWindow(_, app):
            guard let pid = try? await appPID(named: app) else { return nil }
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            return NeverTouch.blocks(bundle: bundle, in: list) ? NeverTouch.refusal(NeverTouch.name(of: bundle, in: list)) : nil
        case let .click(x, y, _, _, _), let .move(x, y), let .scroll(x, y, _, _):
            points = [(x, y)]
        case let .drag(x, y, toX, toY):
            points = [(x, y), (toX, toY)]
        case let .key(combo, _):
            if let why = NeverTouch.screenshotRefusal(combo) { return why }
            points = []
        case .type:
            points = []
        }
        if !points.isEmpty {
            try? await start()
            guard frameBounds() != nil else { return "Glide could not tell which app is under that spot, so nothing was done. Look again." }
        }
        let global = points.map { point($0.0, $0.1) }
        return NeverTouch.refusal(front: await frontmost()?.bundleIdentifier, points: global, list: list)
    }

    func perform(_ action: Action) async throws {
        try Task.checkCancellation()
        try requireSession()
        if let why = await refusal(for: action) { throw GlideError(why) }
        switch action {
        case let .open(target, app):
            try await openTarget(target, app: app)
            return
        case .wait(let seconds):
            try await pause(UInt64(min(max(seconds, 0), 15) * 1000))
            return
        default:
            break
        }
        guard AXIsProcessTrusted() else {
            throw GlideError("Glide can't click or type because Accessibility is off. The user can turn it on in Glide's Settings > Permissions.")
        }
        if case let .window(goal, app) = action {
            let pid = try await appPID(named: app)
            // Finding our own window is an Accessibility query on ourselves, so it runs on the main thread.
            let window = pid == getpid() ? try await MainActor.run { try MacWindow(pid: pid, for: goal) } : try MacWindow(pid: pid, for: goal)
            try await WindowControl.reach(goal, with: window)
            noteWindowChange(goal)
            await retarget()
            return
        }
        if case let .moveWindow(number, app) = action {
            try await moveWindow(toDisplay: number, app: app)
            await retarget()
            return
        }
        let id = lock.withLock { displayID }
        if id != 0, CGDisplayIsActive(id) == 0 {
            stop()
            throw GlideError("the display this was happening on was disconnected, so nothing was done. Look at the screen again.")
        }
        // Resolution, scaling or arrangement: the positions the model has belong to the old picture.
        if id != 0, CGDisplayBounds(id) != lock.withLock({ bounds }) {
            stop()
            throw GlideError("the display changed, so nothing was done. Look at the screen again.")
        }
        try await start()
        switch action {
        case let .click(x, y, button, count, modifiers):
            try await click(at: point(x, y), right: button == "right", count: count, modifiers: modifiers)
            try? await pause(80)
            lock.withLock { keysHeld = false }
            await retarget()
        case let .move(x, y):
            let p = point(x, y)
            await pointer?.move(to: p)
            // Held a little longer than a click, so hover menus have time to open.
            try await borrowingCursor {
                self.noteAction(cap: 0.35)
                self.mouse(.mouseMoved, p)
                try? await self.pause(450)
            }
        case let .drag(x, y, toX, toY):
            let a = point(x, y), b = point(toX, toY)
            await pointer?.move(to: a)
            var finished = false
            var previous = a
            let number = lock.withLock { () -> Int64 in
                gestures += 1
                return gestures
            }
            try await borrowingCursor {
                finished = await Self.drag(from: a, to: b, stopped: { self.stopped }, pause: { try? await self.pause($0) }) { type, p in
                    if type == .leftMouseDown { self.lock.withLock { self.heldAt = p } }
                    self.mouse(type, p, previous: type == .leftMouseDragged ? previous : nil, number: type == .mouseMoved ? nil : number)
                    if type == .leftMouseUp { self.lock.withLock { self.heldAt = nil } }
                    previous = p
                }
                self.noteAction(cap: 0.35)
            }
            // Thrown, so that the drag is not tried again from another grab point.
            guard finished else { throw stopError }
            await pointer?.move(to: b)
        case let .scroll(x, y, dx, dy):
            let p = point(x, y)
            await pointer?.move(to: p)
            try await borrowingCursor {
                self.mouse(.mouseMoved, p)
                try? await self.pause(30)
                self.noteAction(cap: 0.35)
                CGEvent(scrollWheelEvent2Source: self.source, units: .pixel, wheelCount: 2,
                        wheel1: Int32(-dy / self.scale), wheel2: Int32(-dx / self.scale), wheel3: 0)?.post(tap: .cghidEventTap)
                try? await self.pause(60)
            }
        case .type(let text):
            lock.withLock { focusCheckedAt = .distantPast }
            try await typeText(text)
        case let .key(combo, times):
            let (code, flags) = try Keys.parse(combo)
            let total = min(max(times, 1), 50)
            lock.withLock { focusCheckedAt = .distantPast }
            for sent in 0..<total {
                try Task.checkCancellation()
                do { try await requireFocus(closing: code == 53) } catch let e as GlideError where sent > 0 {
                    throw GlideError("Only the first \(sent) of \(total) presses of \(combo) were sent. \(Typing.reason(e.message)) Look before pressing more.")
                }
                noteAction(cap: code == 36 ? 1.5 : 1)
                try await press(combo)
            }
            // A shortcut may switch apps on purpose.
            if flags.contains(.maskCommand) {
                try? await pause(300)
                await retarget()
            } else if code == 36 || code == 53 {
                // Return and Escape close the panel they are pressed in, or open the next one.
                lock.withLock { keyWindow = nil }
            }
        case .open, .wait, .window, .moveWindow:
            break
        }
    }

    private func appPID(named name: String?) async throws -> pid_t {
        guard let name, !name.isEmpty else {
            guard let front = await frontmost(), front.processIdentifier != getpid() else {
                throw GlideError("no app is in front; name the app")
            }
            return front.processIdentifier
        }
        let apps = await MainActor.run { NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular } }
        guard let i = Self.index(of: name, shown: apps.map(\.localizedName), files: apps.map { $0.bundleURL?.deletingPathExtension().lastPathComponent }) else {
            throw GlideError("\(name) is not running")
        }
        return apps[i].processIdentifier
    }

    /// The app `name` means. `shown` is in the Mac's language ("Notizen"), while the `files` keep one name everywhere ("Notes").
    static func index(of name: String, shown: [String?], files: [String?]) -> Int? {
        let want = name.lowercased()
        let lists: [[String?]] = [shown, files].map { $0.map { $0?.lowercased() } }
        return lists.lazy.compactMap { $0.firstIndex(of: want) }.first
            ?? lists.lazy.compactMap { $0.firstIndex { $0?.contains(want) == true } }.first
    }

    private func press(_ combo: String) async throws {
        let (code, flags) = try Keys.parse(combo)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = flags.union(Keys.hardwareFlags(for: code))
            e?.post(tap: .cghidEventTap)
            try? await pause(20)
        }
    }

    private func typeText(_ text: String) async throws {
        let byKeys = ActionOption.byKeys
        if Typing.pastes(text, byKeys: byKeys, inputMethod: await MainActor.run { InputMethod.isActive }) {
            let board = NSPasteboard.general
            let saved = await Clipboard.snapshot(board)
            try await requireFocus()
            try Task.checkCancellation()
            Clipboard.write(text, to: board, temporary: saved != nil)
            if let saved { Clipboard.giveBack(saved, to: board) }
            noteAction(cap: 0.4)
            try await press("cmd+v")
            try? await pause(250)
            return
        }
        try await Typing.send(text, byKeys: byKeys, layout: KeyboardLayout.current, focus: { try await self.requireFocus() }, pause: pause) { code, flags, units, down in
            if down { self.noteAction(cap: 0.4) }
            let e = CGEvent(keyboardEventSource: self.source, virtualKey: code, keyDown: down)
            e?.flags = flags
            if !units.isEmpty { e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
            e?.post(tap: .cghidEventTap)
        }
    }

    private func openTarget(_ target: String, app: String?) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var path = (target as NSString).expandingTildeInPath
        if let url = URL(string: target), url.isFileURL { path = url.path }
        let real = (path as NSString).resolvingSymlinksInPath
        var isDirectory: ObjCBool = false
        if path.hasPrefix("/"), FileManager.default.fileExists(atPath: real, isDirectory: &isDirectory) {
            if !ActionOption.programApproved, Self.runsProgram(real, isDirectory: isDirectory.boolValue) {
                throw GlideError("\(target) would run a program. Use the Bash tool if that is really the task.")
            }
        }
        if target.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil {
            p.arguments = [target]
        } else if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) {
            p.arguments = [path]
        } else {
            p.arguments = ["-a", InstalledApps.fileName(of: target)]
        }
        if let app, p.arguments?.first != "-a" { p.arguments = ["-a", InstalledApps.fileName(of: app)] + (p.arguments ?? []) }
        let err = Pipe()
        p.standardError = err
        noteAction(cap: 1.5)
        try p.run()
        let printed = await Self.output(of: p, err, within: 10)
        try Task.checkCancellation()
        guard let printed else { throw GlideError("opening \(target) took too long") }
        if p.terminationStatus != 0 {
            let msg = String(decoding: printed, as: UTF8.self)
            throw GlideError("could not open \(target): \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        // `open` returns as soon as launch starts, and macOS may not bring the app forward at all.
        let args = p.arguments ?? []
        var name = args.first == "-a" ? args[1] : nil
        if name == nil {
            let url = URL(string: target).flatMap { $0.scheme == nil ? nil : $0 } ?? URL(fileURLWithPath: path)
            name = NSWorkspace.shared.urlForApplication(toOpen: url)?.path
        }
        guard let name else { throw GlideError("opened \(target), but could not tell which app took it; look before typing") }
        let want = ((name as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        func isWanted(_ app: NSRunningApplication) -> Bool {
            app.localizedName?.lowercased() == want || app.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() == want
        }
        for attempt in 0..<40 {
            let apps = await MainActor.run { NSWorkspace.shared.runningApplications }
            let match = apps.first { $0.activationPolicy == .regular && isWanted($0) }
            if let match {
                if await frontmost()?.processIdentifier == match.processIdentifier {
                    lock.withLock {
                        keyTarget = match.processIdentifier
                        // Its window may still be on the way.
                        keyWindow = nil
                        keysHeld = false
                    }
                    return
                }
                if attempt % 5 == 4, let root = AXAccess.application(match.processIdentifier, timeout: 0.6) {
                    AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                }
            } else if attempt >= 5, apps.contains(where: { $0.activationPolicy == .accessory && $0.isFinishedLaunching && isWanted($0) }) {
                // A menu bar app has no window to bring forward, so nothing may be typed until one is chosen.
                lock.withLock { keyTarget = nil }
                return
            }
            try await pause(100)
        }
        lock.withLock { keyTarget = nil }
        throw GlideError("opened \(target), but it did not come to the front. Look at the screen and click its window before typing anything.", opened: true)
    }

    /// `Providers.output` off the Swift concurrency threads, and the process ends at once when the task is stopped.
    static func output(of p: Process, _ pipe: Pipe, within seconds: Double) async -> Data? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(returning: Providers.output(of: p, pipe, within: seconds))
                }
            }
        } onCancel: {
            p.terminate()
        }
    }

    /// Whether opening the file at `path` runs something instead of showing it.
    static func runsProgram(_ path: String, isDirectory: Bool) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        if ["command", "sh", "tool", "terminal", "pkg", "scpt", "workflow"].contains(ext) { return true }
        if ext == "app" { return !path.hasPrefix("/Applications/") && !path.hasPrefix("/System/") }
        return !isDirectory && !documents.contains(ext) && FileManager.default.isExecutableFile(atPath: path)
    }

    /// Opened in a viewer or editor whatever their permissions say: exFAT and network volumes mark every file executable.
    static let documents: Set<String> = [
        "pdf", "txt", "md", "rtf", "csv", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
        "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "mp3", "m4a", "wav", "mp4", "mov",
    ]
}

/// An input method for Chinese, Japanese, Korean and the like, which takes key presses as the start of a word to compose.
enum InputMethod {
    /// Text Input Sources must be read on the main thread.
    @MainActor static var isActive: Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceType)
        else { return false }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() != kTISTypeKeyboardLayout
    }
}

enum Typing {
    /// Long or non-ASCII text is pasted: web editors and Electron apps drop synthetic unicode keystrokes. So is a tab,
    /// even when keys were asked for: pressed, it moves to the next field, which nothing has checked.
    static func pastes(_ text: String, byKeys: Bool, inputMethod: Bool) -> Bool {
        text.contains("\t") || !byKeys && (inputMethod || text.count > 30 || text.unicodeScalars.contains { !$0.isASCII })
    }

    /// Why typing stopped, for a message that already says how much was typed.
    static func reason(_ message: String) -> String {
        message.replacingOccurrences(of: #",? (so|and) nothing (more )?was typed"#, with: "", options: .regularExpression)
    }

    /// Sends `text` as key events, a few characters at a time, with the focus checked before each piece.
    static func send(_ text: String, byKeys: Bool, layout: KeyboardLayout.Layout?, focus: () async throws -> Void, pause: (UInt64) async throws -> Void,
                     post: (_ code: CGKeyCode, _ flags: CGEventFlags, _ units: [UniChar], _ down: Bool) -> Void) async throws {
        var typed = 0
        func checkFocus() async throws {
            do { try await focus() } catch let e as GlideError where typed > 0 {
                throw GlideError("Only the first \(typed) of \(text.count) characters were typed, the rest was not. \(reason(e.message)) Look before typing again.")
            }
        }
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            if i > 0 {
                try await checkFocus()
                // Shift+Return is a line break in chat apps, where a bare Return sends.
                for down in [true, false] {
                    post(36, .maskShift, [], down)
                    // Stopping here must not leave the key down; the loop below notices the stop.
                    try? await pause(15)
                }
                typed += 1
            }
            if byKeys {
                for (n, character) in line.enumerated() {
                    try Task.checkCancellation()
                    if n % 16 == 0 { try await checkFocus() }
                    let key = Keys.stroke(for: character, layout: layout)
                    for down in [true, false] {
                        post(key?.code ?? 0, key?.shift == true ? .maskShift : [], Array(String(character).utf16), down)
                    }
                    typed += 1
                    try await pause(8)
                }
                continue
            }
            var units = Array(line.utf16)[...]
            while !units.isEmpty {
                try Task.checkCancellation()
                try await checkFocus()
                var n = min(16, units.count)
                if n < units.count, UTF16.isLeadSurrogate(units[units.startIndex + n - 1]) { n -= 1 }
                let chunk = Array(units.prefix(n))
                units = units.dropFirst(n)
                for down in [true, false] { post(0, [], chunk, down) }
                typed += String(decoding: chunk, as: UTF16.self).count
                try await pause(12)
            }
        }
    }
}

enum Keys {
    /// Names models use for keys and modifiers, from other tools, and what they are called here.
    private static let aliases: [String: String] = [
        "super": "cmd", "win": "cmd", "page_up": "pageup", "prior": "pageup", "page_down": "pagedown", "next": "pagedown",
        "kp_enter": "return", "arrow_left": "left", "arrow_right": "right", "arrow_up": "up", "arrow_down": "down",
    ]

    /// `combo` with those names replaced. Done where a step is read, before any check: the checks compare names, and
    /// a KP_Enter they do not know would submit without them.
    static func canonical(_ combo: String) -> String {
        let parts = combo.components(separatedBy: "+")
        let known = parts.map { part -> String in
            let name = part.trimmingCharacters(in: .whitespaces).lowercased()
            if let digit = name.last, name.count == 4, name.hasPrefix("kp_"), digit.isNumber { return String(digit) }
            return aliases[name] ?? part
        }
        return known.joined(separator: "+")
    }

    /// The flags a real keyboard adds to arrow, function and navigation keys. Without them macOS ignores its own
    /// shortcuts on those keys, such as ctrl+left.
    static func hardwareFlags(for code: CGKeyCode) -> CGEventFlags {
        switch code {
        case 123...126: return [.maskSecondaryFn, .maskNumericPad]
        case 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 115, 119, 116, 121, 117: return .maskSecondaryFn
        default: return []
        }
    }

    static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "arrowleft": 123, "arrowright": 124, "arrowdown": 125, "arrowup": 126,
        "del": 51, "pgup": 116, "pgdn": 121, "plus": 24, "minus": 27,
        "comma": 43, "period": 47, "dot": 47, "slash": 44, "semicolon": 41, "quote": 39, "apostrophe": 39,
        "bracketleft": 33, "bracketright": 30, "leftbracket": 33, "rightbracket": 30,
        "equal": 24, "equals": 24, "backslash": 42, "grave": 50, "backtick": 50, "hyphen": 27,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
        "f11": 103, "f12": 111,
    ]
    static let modifiers: [String: CGEventFlags] = [
        "cmd": .maskCommand, "command": .maskCommand, "shift": .maskShift, "alt": .maskAlternate,
        "option": .maskAlternate, "opt": .maskAlternate, "meta": .maskCommand,
        "ctrl": .maskControl, "control": .maskControl, "fn": .maskSecondaryFn,
    ]

    /// The key that types `character`, for text sent one press at a time. Nil when no single key does.
    static func stroke(for character: Character, layout: KeyboardLayout.Layout?) -> KeyboardLayout.Key? {
        if character == " " { return KeyboardLayout.Key(code: 49, shift: false) }
        guard let lower = character.lowercased().first else { return nil }
        let upper = lower != character
        if let key = layout?.key(for: lower, command: false) { return KeyboardLayout.Key(code: key.code, shift: key.shift || upper) }
        guard character.isASCII, let code = codes[String(lower)] else { return nil }
        return KeyboardLayout.Key(code: code, shift: upper)
    }

    /// Names of keys that type a character. Which key that is depends on the layout: the US comma is W on Dvorak.
    private static let characters: [String: Character] = [
        "plus": "+", "minus": "-", "hyphen": "-", "comma": ",", "period": ".", "dot": ".", "slash": "/", "semicolon": ";",
        "quote": "'", "apostrophe": "'", "bracketleft": "[", "leftbracket": "[", "bracketright": "]", "rightbracket": "]",
        "equal": "=", "equals": "=", "backslash": "\\", "grave": "`", "backtick": "`",
    ]

    /// Characters, given as such or by name, go through the user's keyboard layout; other named keys (return, arrows,
    /// F-keys) are the same physical key everywhere and use the table.
    static func parse(_ combo: String, layout: KeyboardLayout.Layout? = KeyboardLayout.current) throws -> (CGKeyCode, CGEventFlags) {
        var flags: CGEventFlags = []
        var key: String?
        for part in combo.lowercased().replacingOccurrences(of: "++", with: "+plus").split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if let m = modifiers[part] {
                flags.insert(m)
            } else if key == nil, part.count == 1 || codes[part] != nil {
                key = part
            } else {
                throw GlideError("unknown key '\(part)' in '\(combo)'")
            }
        }
        guard let key else { throw GlideError("'\(combo)' has no key besides modifiers") }
        if let layout, var c = characters[key] ?? (key.count == 1 ? key.first : nil) {
            let command = flags.contains(.maskCommand)
            // ⌘= means zoom in because = and + share a key in the US. Elsewhere = can need Shift on another key (0 in German).
            if command, c == "=", layout.key(for: "=", command: true)?.shift == true, layout.key(for: "+", command: true)?.shift == false { c = "+" }
            if let found = layout.key(for: c, command: command) {
                if found.shift { flags.insert(.maskShift) }
                return (found.code, flags)
            }
            // The US position would press another key, and with it another shortcut.
            throw GlideError("the user's keyboard has no single key for '\(c)', so '\(combo)' was not pressed. Use a menu or click instead.")
        }
        guard let code = codes[key] else { throw GlideError("unknown key '\(key)' in '\(combo)'") }
        return (code, flags)
    }
}
