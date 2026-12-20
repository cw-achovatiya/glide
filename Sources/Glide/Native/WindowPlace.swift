import CoreGraphics
import Foundation

enum Side: Equatable, Sendable { case left, right, top, bottom }

/// Where on screen the window you mean sits. Choosing by place only ever brings a window to the front.
enum WindowPlace: Equatable, Sendable {
    /// "the window on the left": the nearest one on that side of the window in front.
    case sideOfFront(Side)
    /// "the left window": the one furthest toward that edge of the screens.
    case extreme(Side)
    /// "the app above Claude", "the window next to Chrome" (no side). The app is the spoken words.
    case beside(Side?, app: [String])
}

/// One ordinary window, from geometry only: no titles, so no Screen Recording permission is involved.
struct PlacedWindow: Equatable, Sendable {
    let pid: pid_t
    let number: Int
    let app: String
    let frame: CGRect
    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
}

enum WindowPlacement {
    /// How far past the reference a window's centre must be to count as on that side.
    static let margin: CGFloat = 20
    /// Two candidates this close to equally good are a tie, and a tie is not guessed.
    static let tie: CGFloat = 30

    /// The window `place` names among `windows` (front to back), or nil when nothing fits or two fit equally.
    static func resolve(_ place: WindowPlace, in windows: [PlacedWindow]) -> PlacedWindow? {
        guard windows.count >= 2 else { return nil }
        switch place {
        case .sideOfFront(let side):
            return nearest(to: windows[0], on: side, among: Array(windows.dropFirst()))
        case .extreme(let side):
            return furthest(toward: side, among: windows)
        case .beside(let side, let spoken):
            let names = Array(Set(windows.map(\.app)))
            guard let app = InstalledApps.match(spoken, in: names) else { return nil }
            let named = windows.filter { $0.app == app }
            guard named.count == 1, let reference = named.first else { return nil }
            let others = windows.filter { $0 != reference }
            return side.map { nearest(to: reference, on: $0, among: others) } ?? nearest(to: reference, among: others)
        }
    }

    /// Windows whose centre is on a display Glide may use. With no display known, none are kept.
    static func onAllowedDisplays(_ windows: [PlacedWindow], displays: [CGRect]) -> [PlacedWindow] {
        windows.filter { window in displays.contains { $0.contains(window.center) } }
    }

    private static func nearest(to reference: PlacedWindow, on side: Side? = nil, among others: [PlacedWindow]) -> PlacedWindow? {
        let c = reference.center
        let ranked = others.filter { other in
            let p = other.center
            switch side {
            case .left: return c.x - p.x > margin
            case .right: return p.x - c.x > margin
            case .top: return c.y - p.y > margin
            case .bottom: return p.y - c.y > margin
            case nil: return true
            }
        }
        .map { ($0, hypot($0.center.x - c.x, $0.center.y - c.y)) }
        .sorted { $0.1 < $1.1 }
        guard let best = ranked.first else { return nil }
        if ranked.count > 1, ranked[1].1 - best.1 < tie { return nil }
        return best.0
    }

    private static func furthest(toward side: Side, among windows: [PlacedWindow]) -> PlacedWindow? {
        func score(_ w: PlacedWindow) -> CGFloat {
            switch side {
            case .left: return -w.center.x
            case .right: return w.center.x
            case .top: return -w.center.y
            case .bottom: return w.center.y
            }
        }
        let ranked = windows.sorted { score($0) > score($1) }
        guard let best = ranked.first, score(best) - score(ranked[1]) >= tie else { return nil }
        return best
    }

    /// Ordinary windows on screen, front to back, without Glide's own and the apps Glide must never touch.
    static func live() -> [PlacedWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { w in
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
}

extension NativeParser {
    // MARK: Windows by place

    private static let sides: [String: Side] = ["left": .left, "right": .right, "top": .top, "bottom": .bottom]
    private static let windowNouns: Set<String> = ["window", "app", "application"]
    private static let focusVerbs: [[String]] = [["go", "to"], ["switch", "to"], ["focus", "on"], ["focus"], ["bring", "up"], ["raise"]]
    private static let relations: [([String], Side?)] = [
        (["above"], .top), (["below"], .bottom), (["under"], .bottom), (["beneath"], .bottom),
        (["to", "the", "left", "of"], .left), (["left", "of"], .left), (["to", "the", "right", "of"], .right), (["right", "of"], .right),
        (["next", "to"], nil), (["beside"], nil),
    ]

    /// "go to the window on the left", "the top window", "the app above Claude", "the window next to Chrome".
    /// Anything else, including any word about closing, is left to the model.
    static func windowByPlace(_ words: [String]) -> NativeAction? {
        var rest = words[...]
        let verb = focusVerbs.first(where: { rest.starts(with: $0) })
        if let verb { rest = rest.dropFirst(verb.count) }
        if rest.first == "the" { rest = rest.dropFirst() } else if verb == nil { return nil }
        let phrase = Array(rest)

        // "window on the left (side)"
        if phrase.count >= 4, windowNouns.contains(phrase[0]), phrase[1] == "on", phrase[2] == "the", let side = sides[phrase[3]],
           phrase.count == 4 || (phrase.count == 5 && phrase[4] == "side") {
            return .focusWindow(.sideOfFront(side))
        }
        // "left window"
        if phrase.count == 2, let side = sides[phrase[0]], windowNouns.contains(phrase[1]) {
            return .focusWindow(.extreme(side))
        }
        // "window above Claude", "app next to the Chrome window"
        guard let noun = phrase.first, windowNouns.contains(noun) else { return nil }
        let after = Array(phrase.dropFirst())
        for (relation, side) in relations where after.starts(with: relation) {
            var app = Array(after.dropFirst(relation.count))
            if app.first == "the" { app.removeFirst() }
            if let last = app.last, windowNouns.contains(last) { app.removeLast() }
            guard (1...3).contains(app.count), Set(app).isDisjoint(with: windowNouns.union(sides.keys)) else { return nil }
            return .focusWindow(.beside(side, app: app))
        }
        return nil
    }
}
