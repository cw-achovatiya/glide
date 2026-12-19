import AppKit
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
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// What the agent can see and touch. Coordinates are pixels of the frame the model is shown.
protocol Desktop: AnyObject {
    func frame() async throws -> Data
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
}

extension Desktop {
    func use(display number: Int) async throws {
        throw GlideError("there is only one display")
    }
    func frameBounds() -> CGRect? { nil }
    func refusal(for action: Action) async -> String? { nil }
    func elements() async -> ElementTable? { nil }
    func blocker(of id: Int, listed: UIElement) async -> String? { "elements cannot be checked here" }
}

let frameLongEdge = 1024.0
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

    var targetApp: pid_t? { lock.withLock { keyTarget } }

    /// Called around synthetic pointer events so Glide's own windows never swallow them.
    var onPointer: ((Bool) async -> Void)?

    func start() async throws {
        let task = lock.withLock { () -> Task<Void, Error>? in
            if let starting { return starting }
            if stream != nil { return nil }
            let t = Task {
                defer { self.lock.withLock { self.starting = nil } }
                try await self.startStream()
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
              let p = position, let s = size,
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
            throw GlideError("Screen Recording permission is off. Ask the user to open Glide's Settings > Permissions.")
        }
        // Off-screen windows included, so Glide is in the list to exclude even before it has drawn anything.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let screens = await Displays.current()
        let asked = lock.withLock { wanted }
        // Never fall back to "any display": the one left over could be one the user switched off.
        let chosen = screens.first { $0.info.id == asked && $0.allowed }
            ?? Displays.start(screens, pointer: CGEvent(source: nil)?.location ?? .zero)
        guard let display = content.displays.first(where: { $0.displayID == chosen?.info.id }) else {
            throw GlideError("no display found")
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
        lock.withLock {
            displayID = display.displayID
            bounds = CGDisplayBounds(display.displayID)
            scale = min(1, frameLongEdge / max(bounds.width, bounds.height))
            stream = s
            excluded = Set(untouchable.map(\.processID))
        }
        do { try await s.startCapture() } catch {
            lock.withLock { stream = nil }
            throw error
        }
    }

    func stop() {
        let s = lock.withLock { () -> SCStream? in
            defer { stream = nil; latest = nil }
            return stream
        }
        s?.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock { self.stream = nil; latest = nil }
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
        let pid = await frontmost()?.processIdentifier
        lock.withLock { keyTarget = pid }
    }

    func noteWindowChange(_ goal: WindowGoal) {
        lock.withLock { keysHeld = goal == .minimized }
    }

    func requireFocus() async throws {
        if hold?.on == true {
            throw GlideError("the user started using the Mac, so nothing more was typed. Call look: it returns when they hand the Mac back.")
        }
        if lock.withLock({ keysHeld }) {
            throw GlideError("A window was just minimised, so the app now in front was not chosen and nothing was typed. Open or click the window you want to type into first.")
        }
        let front = await frontmost()
        guard let target = lock.withLock({ keyTarget }), front?.processIdentifier == target else {
            throw GlideError("Focus is on \(front?.localizedName ?? "another app"), which is not the app these keys were meant for, so nothing was typed. Look at the screen; click or open the right window first.")
        }
        if let screen = await focusedScreen(in: await Displays.current()), !screen.allowed {
            throw GlideError("The window in front is on a display the user has switched off for Glide, so nothing was typed.")
        }
    }

    func frame() async throws -> Data {
        await retarget()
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
        if await followFocus() { await waitUntilStill() }
    }

    private func waitUntilStill() async {
        let begin = Date()
        try? await Task.sleep(nanoseconds: 150_000_000)
        while Date().timeIntervalSince(begin) < 2 {
            if Date().timeIntervalSince(lock.withLock { lastChange }) > 0.25 { return }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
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
            var window: CFTypeRef?
            var title: CFTypeRef?
            if let root = AXAccess.application(pid, timeout: 0.6),
               AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &window) == .success,
               let w = window,
               AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success,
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

    private func mouse(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton = .left, clicks: Int = 1, flags: CGEventFlags = []) {
        let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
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
        if !right, count <= 1, modifiers.isEmpty, !retry, SilentPress.press(at: p) {
            lastSilentPress = (p, Date())
            return
        }
        try await borrowingCursor {
            self.mouse(.mouseMoved, p)
            try? await self.pause(25)
            for n in 1...max(1, min(count, 3)) {
                self.mouse(right ? .rightMouseDown : .leftMouseDown, p, right ? .right : .left, clicks: n, flags: modifiers)
                try? await self.pause(25)
                self.mouse(right ? .rightMouseUp : .leftMouseUp, p, right ? .right : .left, clicks: n, flags: modifiers)
                try? await self.pause(40)
            }
        }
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
            throw GlideError("Accessibility permission is off, so clicks and keys are blocked. Ask the user to open Glide's Settings > Permissions.")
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
                self.mouse(.mouseMoved, p)
                try? await self.pause(450)
            }
        case let .drag(x, y, toX, toY):
            let a = point(x, y), b = point(toX, toY)
            await pointer?.move(to: a)
            try await borrowingCursor {
                // Paced like a hand: many borders only become grabbable after a hover, ignore movement
                // until a drag threshold is crossed, and read the final position a beat before release.
                self.mouse(.mouseMoved, a)
                try? await self.pause(350)
                self.mouse(.leftMouseDown, a)
                try? await self.pause(120)
                let length = max(1, hypot(b.x - a.x, b.y - a.y))
                let nudge = min(6, length)
                self.mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) / length * nudge, y: a.y + (b.y - a.y) / length * nudge))
                try? await self.pause(80)
                for i in 1...30 {
                    let linear = Double(i) / 30
                    let t = linear * linear * (3 - 2 * linear)
                    self.mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                    try? await self.pause(16)
                }
                try? await self.pause(200)
                self.mouse(.leftMouseUp, b)
            }
            await pointer?.move(to: b)
        case let .scroll(x, y, dx, dy):
            let p = point(x, y)
            await pointer?.move(to: p)
            try await borrowingCursor {
                self.mouse(.mouseMoved, p)
                try? await self.pause(30)
                CGEvent(scrollWheelEvent2Source: self.source, units: .pixel, wheelCount: 2,
                        wheel1: Int32(-dy / self.scale), wheel2: Int32(-dx / self.scale), wheel3: 0)?.post(tap: .cghidEventTap)
                try? await self.pause(60)
            }
        case .type(let text):
            try await typeText(text)
        case let .key(combo, times):
            for _ in 0..<min(max(times, 1), 50) {
                try Task.checkCancellation()
                try await requireFocus()
                try await press(combo)
            }
            // A shortcut may switch apps on purpose.
            if try Keys.parse(combo).1.contains(.maskCommand) {
                try? await pause(300)
                await retarget()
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
        let want = name.lowercased()
        let match = apps.first { $0.localizedName?.lowercased() == want }
            ?? apps.first { $0.localizedName?.lowercased().contains(want) == true }
        guard let match else { throw GlideError("\(name) is not running") }
        return match.processIdentifier
    }

    private func press(_ combo: String) async throws {
        let (code, flags) = try Keys.parse(combo)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
            try? await pause(20)
        }
    }

    private func typeText(_ text: String) async throws {
        // Long or non-ASCII text is pasted: web editors and Electron apps drop synthetic unicode keystrokes.
        if text.count > 30 || text.unicodeScalars.contains(where: { !$0.isASCII }) {
            let board = NSPasteboard.general
            // Every type, not just text: a copied image or file must survive Glide typing.
            let saved = (board.pasteboardItems ?? []).map { item in
                let copy = NSPasteboardItem()
                for type in item.types {
                    if let data = item.data(forType: type) { copy.setData(data, forType: type) }
                }
                return copy
            }
            board.clearContents()
            board.setString(text, forType: .string)
            defer {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
            }
            try await requireFocus()
            try await press("cmd+v")
            try? await pause(250)
            return
        }
        let lines = text.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            if i > 0 {
                try await requireFocus()
                // Shift+Return is a line break in chat apps, where a bare Return sends.
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: down)
                    e?.flags = .maskShift
                    e?.post(tap: .cghidEventTap)
                    try await pause(15)
                }
            }
            var units = Array(line.utf16)[...]
            while !units.isEmpty {
                try Task.checkCancellation()
                try await requireFocus()
                var n = min(16, units.count)
                if n < units.count, UTF16.isLeadSurrogate(units[units.startIndex + n - 1]) { n -= 1 }
                let chunk = Array(units.prefix(n))
                units = units.dropFirst(n)
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    e?.flags = []
                    e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    e?.post(tap: .cghidEventTap)
                }
                try await pause(12)
            }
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
            let ext = (real as NSString).pathExtension.lowercased()
            let runs = ["command", "sh", "tool", "terminal", "pkg", "scpt", "workflow"].contains(ext)
                || (ext == "app" && !real.hasPrefix("/Applications/") && !real.hasPrefix("/System/"))
                || (!isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: real))
            if runs { throw GlideError("\(target) would run a program. Use the Bash tool if that is really the task.") }
        }
        if target.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil {
            p.arguments = [target]
        } else if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) {
            p.arguments = [path]
        } else {
            p.arguments = ["-a", target]
        }
        if let app, p.arguments?.first != "-a" { p.arguments = ["-a", app] + (p.arguments ?? []) }
        let err = Pipe()
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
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
        for attempt in 0..<40 {
            let apps = await MainActor.run { NSWorkspace.shared.runningApplications }
            let match = apps.first {
                $0.activationPolicy == .regular
                    && ($0.localizedName?.lowercased() == want
                        || $0.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() == want)
            }
            if let match {
                if await frontmost()?.processIdentifier == match.processIdentifier {
                    lock.withLock {
                        keyTarget = match.processIdentifier
                        keysHeld = false
                    }
                    return
                }
                if attempt % 5 == 4, let root = AXAccess.application(match.processIdentifier, timeout: 0.6) {
                    AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                }
            }
            try await pause(100)
        }
        lock.withLock { keyTarget = nil }
        throw GlideError("opened \(target), but it did not come to the front. Look at the screen and click its window before typing anything.")
    }
}

enum Keys {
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

    /// Single characters go through the user's keyboard layout; named keys (return, arrows, F-keys) are the
    /// same physical key everywhere and use the table.
    static func parse(_ combo: String, layout: KeyboardLayout.Layout? = KeyboardLayout.current) throws -> (CGKeyCode, CGEventFlags) {
        var flags: CGEventFlags = []
        var key: String?
        for part in combo.lowercased().replacingOccurrences(of: "++", with: "+=").split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if let m = modifiers[part] {
                flags.insert(m)
            } else if key == nil, part.count == 1 || codes[part] != nil {
                key = part
            } else {
                throw GlideError("unknown key '\(part)' in '\(combo)'")
            }
        }
        guard let key else { throw GlideError("'\(combo)' has no key besides modifiers") }
        if key.count == 1, let c = key.first, let found = layout?.key(for: c, command: flags.contains(.maskCommand)) {
            if found.shift { flags.insert(.maskShift) }
            return (found.code, flags)
        }
        guard let code = codes[key] else { throw GlideError("unknown key '\(key)' in '\(combo)'") }
        return (code, flags)
    }
}
