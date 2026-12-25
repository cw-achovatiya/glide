import AppKit
import Carbon.HIToolbox
import Foundation

enum AutoScrollCommand: Equatable, Sendable {
    case start(up: Bool)
    case faster
    case slower
    case stop
}

/// The frontmost ordinary window, by owner and window number. A change of either ends a slow scroll.
struct FrontWindow: Equatable, Sendable {
    let pid: pid_t
    let number: Int
}

enum StopReason: Equatable, Sendable {
    /// Told to stop, replaced by a newer scroll, or cancelled.
    case stopped
    case userTouched
    case endOfPage
    case windowChanged
    case timeLimit
    case failed

    /// What to tell the user of an end they did not ask for and may not understand.
    var notice: String? {
        switch self {
        case .stopped, .userTouched, .endOfPage: return nil
        case .windowChanged: return "Scrolling stopped. Keep the pointer on the page while it scrolls."
        case .timeLimit: return "Scrolling stopped after 10 minutes. Say “scroll slowly” to go on."
        case .failed: return "Scrolling stopped because Glide couldn't scroll here. Say “scroll slowly” to try again."
        }
    }
}

/// The speed and the stop rules of one slow scroll. Pure: time and what is on screen come in as arguments.
struct AutoScrollPlan: Equatable, Sendable {
    /// Points per second, slowest to fastest.
    static let speeds: [Double] = [80, 120, 180, 260, 380, 560]
    static let startLevel = 1
    static let tick: TimeInterval = 0.5
    static let maxDuration: TimeInterval = 600
    /// Ticks in a row with the page not moving that count as the end of the page.
    static let stillTicksToStop = 4

    let up: Bool
    let startedAt: Date
    let startFront: FrontWindow
    private(set) var level = AutoScrollPlan.startLevel
    private(set) var stillTicks = 0

    init(up: Bool, startedAt: Date, front: FrontWindow) {
        self.up = up
        self.startedAt = startedAt
        startFront = front
    }

    /// Points to scroll in one tick; positive is down.
    var step: Double { (up ? -1 : 1) * Self.speeds[level] * Self.tick }

    mutating func faster() { level = min(level + 1, Self.speeds.count - 1) }
    mutating func slower() { level = max(level - 1, 0) }

    mutating func observe(moved: Bool) { stillTicks = moved ? 0 : stillTicks + 1 }

    /// A clock that moved backwards counts as the time limit: nothing can be trusted about how long this has run.
    func stopReason(now: Date, front: FrontWindow?) -> StopReason? {
        let age = now.timeIntervalSince(startedAt)
        if age < 0 || age >= Self.maxDuration { return .timeLimit }
        if front != startFront { return .windowChanged }
        if stillTicks >= Self.stillTicksToStop { return .endOfPage }
        return nil
    }
}

/// What one slow scroll needs from the Mac, so its loop can run on a fake in tests.
protocol AutoScrollEnvironment: Sendable {
    func now() -> Date
    func sleep(_ seconds: Double) async throws
    func front() async -> FrontWindow?
    /// One scroll step through the same checked path as "scroll down"; positive is down.
    func scroll(dy: Double) async throws
    /// Whether the screen differs from the last time this was asked. The first call says yes.
    func screenMoved() async throws -> Bool
    /// Called once when the loop ends, for whatever reason.
    func finished(_ reason: StopReason) async
}

/// The one slow scroll there can be. Starting another cancels the first; everything that ends one goes through `stop`.
final class AutoScroller: @unchecked Sendable {
    static let shared = AutoScroller()

    private struct Run {
        let id: Int
        var plan: AutoScrollPlan
        let task: Task<StopReason, Never>
    }

    private let lock = NSLock()
    private var current: Run?
    private var counter = 0

    var running: Bool { lock.withLock { current != nil } }

    /// Starts scrolling and returns the loop's task. Nil when no window is in front to scroll.
    @discardableResult
    func start(up: Bool, env: AutoScrollEnvironment) async -> Task<StopReason, Never>? {
        guard let front = await env.front() else { return nil }
        return lock.withLock {
            current?.task.cancel()
            counter += 1
            let id = counter
            let task = Task { await self.loop(id: id, env: env) }
            current = Run(id: id, plan: AutoScrollPlan(up: up, startedAt: env.now(), front: front), task: task)
            return task
        }
    }

    /// False when nothing is scrolling.
    @discardableResult
    func adjust(_ change: (inout AutoScrollPlan) -> Void) -> Bool {
        lock.withLock {
            guard current != nil else { return false }
            change(&current!.plan)
            return true
        }
    }

    func stop() {
        let run = lock.withLock { () -> Run? in
            defer { current = nil }
            return current
        }
        run?.task.cancel()
    }

    /// A key, click or scroll by the person at the Mac.
    func userTouched() {
        // Marked in the same lock that ends the run, so the loop never sees the end without the reason.
        let run = lock.withLock { () -> Run? in
            defer { current = nil }
            if let current { touched.insert(current.id) }
            return current
        }
        run?.task.cancel()
    }

    private var touched: Set<Int> = []

    private func loop(id: Int, env: AutoScrollEnvironment) async -> StopReason {
        var reason = StopReason.stopped
        while true {
            do { try await env.sleep(AutoScrollPlan.tick) } catch { break }
            guard let plan = lock.withLock({ current?.id == id ? current?.plan : nil }) else { break }
            if let why = plan.stopReason(now: env.now(), front: await env.front()) {
                reason = why
                break
            }
            do {
                try await env.scroll(dy: plan.step)
                let moved = try await env.screenMoved()
                lock.withLock { if current?.id == id { current?.plan.observe(moved: moved) } }
            } catch is CancellationError {
                break
            } catch {
                reason = .failed
                break
            }
        }
        lock.withLock {
            if touched.remove(id) != nil { reason = .userTouched }
            if current?.id == id { current = nil }
        }
        await env.finished(reason)
        return reason
    }
}

/// The real Mac behind a slow scroll. Scrolling, display checks and the Never-touch list are `Instant`'s and the desktop's own.
final class LiveAutoScroll: AutoScrollEnvironment, @unchecked Sendable {
    private let desktop: MacDesktop
    private let lock = NSLock()
    private var last: Data?
    private var monitor: Any?
    private var quit: NSObjectProtocol?
    /// Shows why a slow scroll ended by itself. Set once by the app.
    @MainActor static var onNotice: (String) -> Void = { _ in }

    init(desktop: MacDesktop) { self.desktop = desktop }

    func now() -> Date { Date() }

    func sleep(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    func front() async -> FrontWindow? {
        let clickThrough = await MainActor.run {
            Set(NSApp.windows.filter { $0.isVisible && $0.ignoresMouseEvents }.map(\.windowNumber))
        }
        // One snapshot for both lists: two reads can disagree about a window that moved or closed in between.
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Self.front(of: Self.appWindows(in: list), everything: Self.everythingOnScreen(in: list), pointer: CGEvent(source: nil)?.location,
                          clickThrough: clickThrough)
    }

    /// The same windows as `WindowPlacement.live()`, from a list already read.
    private static func appWindows(in list: [[String: Any]]) -> [PlacedWindow] {
        list.compactMap { w in
            guard w[kCGWindowLayer as String] as? Int == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(), !NeverTouch.blocks(pid: pid),
                  let number = w[kCGWindowNumber as String] as? Int,
                  let app = w[kCGWindowOwnerName as String] as? String,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict), frame.width > 120, frame.height > 80
            else { return nil }
            return PlacedWindow(pid: pid, number: number, app: app, frame: frame)
        }
    }

    /// Smaller than this, a window is a badge or a pointer ring, not something a scroll lands in.
    static let minOverlaySide: CGFloat = 40

    /// A scroll lands under the pointer, so the front window only counts while it is also the topmost thing there:
    /// a Glide card, a Never-touch app or a floating panel over it would take the scroll instead of, or hide, the window behind.
    /// `everything` is every visible window of any layer, front to back. `clickThrough` is Glide's own windows that let
    /// the mouse through (highlight rings); another app's click-through overlay cannot be told apart unless it is tiny.
    static func front(of windows: [PlacedWindow], everything: [PlacedWindow], pointer: CGPoint?, clickThrough: Set<Int> = []) -> FrontWindow? {
        guard let window = windows.first, let pointer, window.frame.contains(pointer) else { return nil }
        let top = everything.first {
            $0.frame.contains(pointer) && !clickThrough.contains($0.number)
                && $0.frame.width >= minOverlaySide && $0.frame.height >= minOverlaySide
        }
        guard top?.number == window.number else { return nil }
        return FrontWindow(pid: window.pid, number: window.number)
    }

    private static func everythingOnScreen(in list: [[String: Any]]) -> [PlacedWindow] {
        list.compactMap { w in
            guard (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let number = w[kCGWindowNumber as String] as? Int,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict), frame.width > 0, frame.height > 0
            else { return nil }
            return PlacedWindow(pid: pid, number: number, app: w[kCGWindowOwnerName as String] as? String ?? "", frame: frame)
        }
    }

    func scroll(dy: Double) async throws { try await Instant.scroll(dy: dy, on: desktop) }

    func screenMoved() async throws -> Bool {
        // The scroll animates for a moment after the event is posted.
        try await Task.sleep(nanoseconds: 150_000_000)
        let now = try await desktop.capture()
        let before = lock.withLock { () -> Data? in
            defer { last = now }
            return last
        }
        guard let before else { return true }
        return !Agent.sameScreen(before, now)
    }

    /// The same events that pause a task: a key, click or scroll that Glide did not make. The push-to-talk key is not one.
    @MainActor func begin() {
        let hotKey = Self.pushToTalkKey()
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            guard let cg = event.cgEvent, Takeover.isUserTouch(cg, ownPID: Int64(getpid()), hotKey: hotKey) else { return }
            AutoScroller.shared.userTouched()
        }
        quit = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            AutoScroller.shared.stop()
        }
    }

    func finished(_ reason: StopReason) async {
        await MainActor.run {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let quit { NotificationCenter.default.removeObserver(quit) }
            monitor = nil
            quit = nil
            if let notice = reason.notice { Self.onNotice(notice) }
        }
    }

    private static func pushToTalkKey() -> (CGKeyCode, CGEventFlags) {
        let d = UserDefaults.standard
        guard d.string(forKey: "shortcutLabel") != nil else { return Shortcut(code: UInt32(kVK_Space), modifiers: UInt32(optionKey), label: "").event }
        return Shortcut(code: UInt32(d.integer(forKey: "shortcutCode")), modifiers: UInt32(d.integer(forKey: "shortcutModifiers")), label: "").event
    }
}

extension NativeParser {
    // MARK: Slow scroll

    private static let startScroll: [String: AutoScrollCommand] = [
        "scroll slowly": .start(up: false), "scroll down slowly": .start(up: false), "scroll slowly down": .start(up: false),
        "slowly scroll": .start(up: false), "slowly scroll down": .start(up: false),
        "scroll up slowly": .start(up: true), "scroll slowly up": .start(up: true), "slowly scroll up": .start(up: true),
        "keep scrolling": .start(up: false), "keep scrolling down": .start(up: false), "keep scrolling up": .start(up: true),
        "start scrolling": .start(up: false), "start scrolling down": .start(up: false), "start scrolling up": .start(up: true),
        "start scrolling slowly": .start(up: false), "autoscroll": .start(up: false), "auto scroll": .start(up: false),
    ]
    private static let whileScrolling: [String: AutoScrollCommand] = [
        "faster": .faster, "scroll faster": .faster, "go faster": .faster, "a bit faster": .faster, "a little faster": .faster,
        "speed up": .faster, "slower": .slower, "scroll slower": .slower, "go slower": .slower, "a bit slower": .slower,
        "a little slower": .slower, "slow down": .slower,
        "stop": .stop, "stop scrolling": .stop, "pause": .stop, "enough": .stop, "thats enough": .stop, "that's enough": .stop,
    ]

    /// Starting needs the whole phrase. "faster" and "stop" only mean something while a scroll is running.
    static func autoScroll(_ words: [String], running: Bool) -> NativeAction? {
        let phrase = words.joined(separator: " ")
        if let start = startScroll[phrase] { return .autoScroll(start) }
        guard running else { return nil }
        return whileScrolling[phrase].map(NativeAction.autoScroll)
    }
}
