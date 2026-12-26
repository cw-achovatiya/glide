import CoreGraphics
import Foundation
import ImageIO

/// Every action Glide takes for the current request, with how it went. The journal collects these.
final class ActionLog {
    static let shared = ActionLog()
    private let lock = NSLock()
    private var entries: [[String: Any]] = []
    /// Pictures and element-list lines handed to the model, to compare tasks with and without element control.
    private var sent = (frames: 0, tableLines: 0)

    func sent(frames: Int, tableLines: Int) {
        lock.withLock {
            sent.frames += frames
            sent.tableLines += tableLines
        }
    }

    func drainSent() -> (frames: Int, tableLines: Int) {
        lock.withLock {
            defer { sent = (0, 0) }
            return sent
        }
    }

    func add(_ action: String, ok: Bool, since start: Date, note: String?) {
        var entry: [String: Any] = ["action": action, "ok": ok, "ms": Int(Date().timeIntervalSince(start) * 1000)]
        if let note { entry["note"] = String(note.prefix(300)) }
        lock.withLock {
            if entries.count < 300 { entries.append(entry) }
        }
    }

    func drain() -> [[String: Any]] {
        lock.withLock {
            defer { entries = [] }
            return entries
        }
    }
}

/// A frame reduced to brightness values, for asking "did anything change?" and "where is the nearest edge?".
struct Raster {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init(jpeg: Data, width: Int? = nil, height: Int? = nil) throws {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw GlideError("could not read the frame") }
        let w = width ?? image.width, h = height ?? image.height
        var buffer = [UInt8](repeating: 0, count: w * h)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw GlideError("could not read the frame") }
        self.width = w
        self.height = h
        pixels = buffer
    }

    func changedCells(from other: Raster) -> Int {
        guard pixels.count == other.pixels.count else { return pixels.count }
        return zip(pixels, other.pixels).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 14 ? 1 : 0) }
    }

    /// Whether something a person would notice differs: a blinking caret is one or two pixels wide, and the first
    /// `top` rows can be left out for the menu bar's clock.
    func looksChanged(from other: Raster, skippingTop top: Int = 0) -> Bool {
        guard width == other.width, height == other.height else { return true }
        var columns = Set<Int>()
        for i in (min(max(top, 0), height) * width)..<pixels.count where abs(Int(pixels[i]) - Int(other.pixels[i])) > 14 {
            columns.insert(i % width)
            if columns.count > 2 { return true }
        }
        return false
    }

    /// The share of a small square around `point` that differs. 0 for frames of different sizes, which cannot be compared.
    func changedShare(from other: Raster, around point: CGPoint, reach: Int = 20) -> Double {
        guard width == other.width, height == other.height,
              CGRect(x: 0, y: 0, width: width, height: height).contains(point) else { return 0 }
        let xs = max(0, Int(point.x) - reach)..<min(width, Int(point.x) + reach)
        let ys = max(0, Int(point.y) - reach)..<min(height, Int(point.y) + reach)
        var changed = 0
        for y in ys {
            for x in xs where abs(Int(pixels[y * width + x]) - Int(other.pixels[y * width + x])) > 14 { changed += 1 }
        }
        return Double(changed) / Double(xs.count * ys.count)
    }

    /// Offsets (from the top or left) of the strongest lines crossing this image, strongest first.
    func edges(horizontal: Bool) -> [Int] {
        let along = horizontal ? height : width, across = horizontal ? width : height
        guard along > 2, across > 0 else { return [] }
        func at(_ i: Int, _ j: Int) -> Int { Int(horizontal ? pixels[i * width + j] : pixels[j * width + i]) }
        var strength = [Int](repeating: 0, count: along)
        for i in 1..<(along - 1) {
            var sum = 0
            for j in 0..<across { sum += abs(at(i + 1, j) - at(i - 1, j)) }
            strength[i] = sum / across
        }
        var found: [Int] = []
        for i in strength.indices.sorted(by: { strength[$0] > strength[$1] }) where strength[i] >= 6 {
            if found.allSatisfy({ abs($0 - i) > 2 }) { found.append(i) }
            if found.count == 3 { break }
        }
        return found
    }
}

/// Sits between the agent and any platform's `Desktop`. Precise gestures are verified and retried,
/// typing is refused when the thing it was meant for never appeared, and every action is recorded.
final class CarefulDesktop: Desktop {
    private let base: Desktop
    private let lock = NSLock()
    /// The shortcut that was expected to open or focus something and visibly did nothing.
    private var deadShortcut: String?
    /// Whether anything has been done since the agent last saw the screen.
    private var actedSinceFrame = false
    /// The last action that failed, and how many times in a row it has.
    private var failing: (action: String, times: Int, at: Date)?
    /// The last click or typed text, the screen before it, and how many times in a row it has been done to no effect.
    private var repeated: (action: Action, before: Raster?, times: Int, at: Date)?
    private let userIsTalking: () -> Bool

    init(_ base: Desktop, userIsTalking: @escaping () -> Bool = { SpeechActivity.shared.isTalking() }) {
        self.base = base
        self.userIsTalking = userIsTalking
    }

    func frame() async throws -> Data {
        lock.withLock { actedSinceFrame = false }
        return try await base.frame()
    }
    func capture() async throws -> Data { try await base.capture() }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data {
        try await base.zoom(x: x, y: y, width: width, height: height)
    }
    func settle() async { await base.settle() }
    func context() async -> String { await base.context() }
    func use(display number: Int) async throws { try await base.use(display: number) }
    func elements() async -> ElementTable? { await base.elements() }
    func blocker(of id: Int, listed: UIElement) async -> String? { await base.blocker(of: id, listed: listed) }
    func frameBounds() -> CGRect? { base.frameBounds() }
    func refusal(for action: Action) async -> String? { await base.refusal(for: action) }
    func focusLanded(x: Double, y: Double) async -> Bool { await base.focusLanded(x: x, y: y) }
    func fieldValue(of id: Int) async -> String? { await base.fieldValue(of: id) }
    func select(_ range: NSRange, in id: Int) async throws {
        try await logged("select text") { try await base.select(range, in: id) }
    }
    func menu(_ path: [String], check: (_ titles: [String], _ spot: Action) async throws -> Void) async throws {
        try await logged("menu \(path.joined(separator: " > ").prefix(80))") { try await base.menu(path, check: check) }
    }

    /// For what is not an `Action`: recorded all the same, and it ends a run of repeats like any other step.
    private func logged(_ name: String, _ body: () async throws -> Void) async throws {
        let start = Date()
        lock.withLock {
            actedSinceFrame = true
            deadShortcut = nil
            repeated = nil
        }
        // A replay of the recorded steps would leave this one out.
        Routines.shared.spoil()
        do {
            try await body()
            ActionLog.shared.add(name, ok: true, since: start, note: nil)
        } catch {
            ActionLog.shared.add(name, ok: false, since: start, note: error is CancellationError ? "stopped" : error.localizedDescription)
            throw error
        }
    }

    func perform(_ action: Action) async throws {
        let start = Date()
        let name = Self.describe(action)
        let exact = String(describing: action)
        do {
            // Only for a while: the same step in a later task deserves a fresh try.
            if let f = lock.withLock({ failing }), f.action == exact, f.times >= 2, Date().timeIntervalSince(f.at) < 60 {
                throw GlideError("This exact step has already failed twice in a row, so it was not tried again. Get there a different way, or tell the user what is blocking you.")
            }
            let (before, times) = try await repeats(of: action)
            let note = try await run(action)
            lock.withLock {
                failing = nil
                switch action {
                case .wait, .move: break
                case .click, .type: repeated = (action, before, times + 1, Date())
                default: repeated = nil
                }
            }
            Routines.shared.performed(action, ok: true)
            ActionLog.shared.add(name, ok: true, since: start, note: note)
        } catch {
            Routines.shared.performed(action, ok: false)
            if !(error is CancellationError) {
                lock.withLock { failing = (exact, failing?.action == exact ? (failing?.times ?? 0) + 1 : 1, Date()) }
            }
            ActionLog.shared.add(name, ok: false, since: start, note: error is CancellationError ? "stopped" : error.localizedDescription)
            throw error
        }
    }

    /// The same click, give or take a few pixels, or the same text.
    static func isSame(_ a: Action, _ b: Action) -> Bool {
        switch (a, b) {
        case let (.click(x, y, button, count, flags), .click(x2, y2, button2, count2, flags2)):
            return button == button2 && count == count2 && flags == flags2 && hypot(x - x2, y - y2) < 8
        case let (.type(text), .type(text2)):
            return text == text2
        default:
            return false
        }
    }

    /// The screen before a click, and how often in a row this step has already been done to no effect. Throws once
    /// that is twice. The second click must stay allowed: it is the one made with the real mouse.
    private func repeats(of action: Action) async throws -> (before: Raster?, times: Int) {
        let last = lock.withLock { repeated }.flatMap { Self.isSame($0.action, action) && Date().timeIntervalSince($0.at) < 60 ? $0 : nil }
        switch action {
        case .type(let text):
            guard let last, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (nil, 0) }
            guard last.times < 2 else { throw GlideError("This text was just typed twice, so it was not typed again. Look at what the field holds, then try another way or tell the user.") }
            return (nil, last.times)
        case let .click(_, y, _, _, _):
            let now = try? await fullFrame()
            guard let last, let before = last.before, let now else { return (now, 0) }
            let clock = y < Double(now.height) / 25 ? 0 : now.height / 25
            if now.looksChanged(from: before, skippingTop: clock) { return (now, 0) }
            guard last.times >= 2 else { return (now, last.times) }
            // A slow page may only now be reacting.
            await base.settle()
            if let later = try? await fullFrame(), later.looksChanged(from: before, skippingTop: clock) { return (later, 0) }
            throw GlideError("This was done twice and nothing changed, so it was not done again. Try another way, or tell the user.")
        default:
            return (nil, 0)
        }
    }

    private func fullFrame() async throws -> Raster { try Raster(jpeg: try await base.capture()) }

    /// Return sends things. While the user is still speaking, what they want sent may not be finished.
    private func waitUntilUserIsQuiet() async throws {
        let start = Date()
        while userIsTalking() {
            guard Date().timeIntervalSince(start) < 8 else {
                throw GlideError("The user is still talking, so Return was not pressed: they may not have finished what they want sent. Leave it unsent and wait for their next words.")
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    static func submits(_ combo: String) -> Bool {
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        guard let key = parts.last, ["return", "enter"].contains(key) else { return false }
        return !parts.contains("shift")
    }

    private func run(_ action: Action) async throws -> String? {
        if case .wait(let seconds) = action { return try await wait(upTo: seconds) }
        if case let .key(combo, _) = action, Self.submits(combo) { try await waitUntilUserIsQuiet() }
        lock.withLock { actedSinceFrame = true }
        switch action {
        case let .drag(x, y, toX, toY):
            return try await drag(from: CGPoint(x: x, y: y), to: CGPoint(x: toX, y: toY))
        case let .key(combo, _) where Self.shouldOpenSomething(combo):
            let before = try? await snapshot()
            try await base.perform(action)
            guard let before else { return nil }
            let changed = await changes(since: before, within: 0.9)
            lock.withLock { deadShortcut = changed ? nil : combo }
            return changed ? nil : "nothing changed on screen"
        case let .key(combo, _) where Self.entersText(combo):
            try refuseIfNothingOpened()
            try await base.perform(action)
        case .type:
            try refuseIfNothingOpened()
            try await base.perform(action)
        case .click, .open, .window, .moveWindow:
            lock.withLock { deadShortcut = nil }
            try await base.perform(action)
        default:
            try await base.perform(action)
        }
        return nil
    }

    /// The requested time is a ceiling. After an action, this returns as soon as the screen has been still for a
    /// moment. A wait on its own means the agent saw something unfinished, so it first waits for that to change.
    private func wait(upTo seconds: Double) async throws -> String? {
        let limit = min(max(seconds, 0), 15)
        let start = Date()
        guard var previous = try? await snapshot() else {
            try await base.perform(.wait(limit))
            return nil
        }
        let acted = lock.withLock { actedSinceFrame }
        var changed = false
        var stillSince = Date()
        while Date().timeIntervalSince(start) < limit {
            try await Task.sleep(nanoseconds: 120_000_000)
            guard let now = try? await snapshot() else { continue }
            if now.changedCells(from: previous) >= 4 {
                changed = true
                stillSince = Date()
            }
            previous = now
            // After an action whose effect has not shown yet, give it longer before believing nothing will.
            if changed ? Date().timeIntervalSince(stillSince) >= 0.45 : acted && Date().timeIntervalSince(start) >= 1.3 {
                return "ready after \(String(format: "%.1f", Date().timeIntervalSince(start)))s of \(String(format: "%.1f", limit))s"
            }
        }
        return nil
    }

    private func refuseIfNothingOpened() throws {
        // Refused once: the agent is told and sees the screen. Refusing on would block typing into the next task.
        let dead = lock.withLock {
            defer { deadShortcut = nil }
            return deadShortcut
        }
        guard let combo = dead else { return }
        throw GlideError("Nothing changed on screen after \(combo), so whatever it was meant to open did not open. Nothing was typed, because it would have gone somewhere else. Look at the screen, then click the field you want or get there another way.")
    }

    /// Shortcuts normally followed by typing into whatever they bring up. Editing and saving shortcuts are not.
    static func shouldOpenSomething(_ combo: String) -> Bool {
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        guard parts.contains(where: { ["cmd", "command", "meta", "ctrl", "control"].contains($0) }), let key = parts.last else { return false }
        return !["a", "c", "v", "x", "z", "s", "return", "enter", "delete", "backspace", "left", "right", "up", "down"].contains(key)
    }

    /// Keys without cmd or ctrl put text in, or submit it.
    static func entersText(_ combo: String) -> Bool {
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        if parts.contains(where: { ["cmd", "command", "meta", "ctrl", "control"].contains($0) }) { return false }
        guard let key = parts.last else { return false }
        return key.count == 1 || ["return", "enter", "space"].contains(key)
    }

    private func snapshot() async throws -> Raster {
        try Raster(jpeg: try await base.capture(), width: 160, height: 100)
    }

    /// True as soon as more than a blinking cursor's worth of the screen differs from `before`.
    private func changes(since before: Raster, within seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if let now = try? await snapshot(), now.changedCells(from: before) >= 4 { return true }
        } while Date() < deadline
        return false
    }

    private func drag(from: CGPoint, to: CGPoint) async throws -> String? {
        var grabs = [from]
        var tried = 0
        var index = 0
        while index < grabs.count, tried < 5 {
            try Task.checkCancellation()
            let grab = grabs[index]
            index += 1
            tried += 1
            let before = try await snapshot()
            try await base.perform(.drag(x: grab.x, y: grab.y, toX: to.x, toY: to.y))
            if await changes(since: before, within: 0.7) {
                return tried == 1 ? nil : "worked on try \(tried), grabbed at \(Int(grab.x)),\(Int(grab.y))"
            }
            // A short move, like a slider's, is too small for the screen comparison to see. Repeating it would move it twice.
            if hypot(to.x - from.x, to.y - from.y) < 40 {
                throw GlideError("The screen barely changed after this short drag. It may still have moved: look or zoom in before dragging again.")
            }
            // Only look for alternatives once the plain drag has missed.
            if tried == 1 { grabs += await alternatives(near: from, to: to) }
        }
        throw GlideError("dragged \(tried) times, from the given point and from the nearest edges to it, and nothing moved. Zoom in to find the real handle or border, or use another way to do this.")
    }

    /// Other places to grab: the strongest edges near the point, across the direction of the drag, then small offsets.
    private func alternatives(near point: CGPoint, to: CGPoint) async -> [CGPoint] {
        let vertical = abs(to.y - point.y) >= abs(to.x - point.x)
        let reach = 16.0, span = 60.0
        let origin = vertical ? CGPoint(x: max(0, point.x - span / 2), y: max(0, point.y - reach))
                              : CGPoint(x: max(0, point.x - reach), y: max(0, point.y - span / 2))
        let size = vertical ? CGSize(width: span, height: reach * 2) : CGSize(width: reach * 2, height: span)
        var out: [CGPoint] = []
        if let data = try? await base.zoom(x: origin.x, y: origin.y, width: size.width, height: size.height),
           let raster = try? Raster(jpeg: data, width: Int(size.width), height: Int(size.height)) {
            let edges = raster.edges(horizontal: vertical).map(Double.init).sorted()
            // A thin border shows up as two edges close together; the place to grab is between them.
            let lines = zip(edges, edges.dropFirst()).filter { $1 - $0 <= 9 }.map { ($0 + $1) / 2 }
            let nearest = { (a: Double, b: Double) in abs(a - reach) < abs(b - reach) }
            for offset in lines.sorted(by: nearest) + edges.sorted(by: nearest) {
                out.append(vertical ? CGPoint(x: point.x, y: origin.y + offset) : CGPoint(x: origin.x + offset, y: point.y))
            }
        }
        for nudge in [-3.0, 3.0] {
            out.append(vertical ? CGPoint(x: point.x, y: point.y + nudge) : CGPoint(x: point.x + nudge, y: point.y))
        }
        return out
    }

    /// For the log. Typed text is never recorded, only its length.
    static func describe(_ action: Action) -> String {
        switch action {
        case let .click(x, y, button, count, _):
            return "\(button == "right" ? "right-click" : count > 1 ? "double-click" : "click") \(Int(x)),\(Int(y))"
        case let .move(x, y): return "move \(Int(x)),\(Int(y))"
        case let .drag(x, y, toX, toY): return "drag \(Int(x)),\(Int(y)) → \(Int(toX)),\(Int(toY))"
        case let .scroll(_, _, _, dy): return "scroll \(dy < 0 ? "up" : "down")"
        case let .type(text): return "type \(text.count) characters"
        case let .key(combo, times): return times > 1 ? "press \(combo) ×\(times)" : "press \(combo)"
        case let .open(target, _): return "open \(String(target.prefix(80)))"
        case let .wait(seconds): return "wait \(seconds)s"
        case let .window(goal, _): return "window → \(goal.rawValue)"
        case let .moveWindow(display, _): return "window → display \(display)"
        }
    }
}
