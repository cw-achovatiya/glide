import AppKit
import SwiftUI

/// Timings and decisions behind Glide's motion, kept apart from the views so they can be tested.
/// Every function takes Reduce Motion and falls back to nothing or a short fade.
enum Motion {
    static func knob(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.10) : .spring(response: 0.28, dampingFraction: 0.80)
    }

    static func tileColour(reduceMotion: Bool) -> Animation { .easeOut(duration: reduceMotion ? 0.10 : 0.18) }

    static func bubble(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.10) : .spring(response: 0.35, dampingFraction: 0.85)
    }

    static func row(reduceMotion: Bool) -> Animation { .easeOut(duration: reduceMotion ? 0.10 : 0.18) }

    static func scroll(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .easeOut(duration: 0.20) }

    static func disclosure(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .easeInOut(duration: 0.20) }

    static func guideStep(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.40, dampingFraction: 0.90)
    }

    static func guideDots(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .easeOut(duration: 0.20) }

    static func bubbleTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.96, anchor: .bottomTrailing).combined(with: .opacity)
    }

    static func rowTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6))
    }

    static func guideTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(x: 16)),
                                              removal: .opacity.combined(with: .offset(x: -16)))
    }
}

/// The counter beside "Working": whole seconds, then minutes, then hours.
enum Elapsed {
    static func label(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds)) : 0
        if total < 60 { return "\(total) s" }
        if total < 3600 { return "\(total / 60) min " + String(format: "%02d", total % 60) + " s" }
        return "\(total / 3600) h " + String(format: "%02d", total % 3600 / 60) + " min"
    }
}

/// The light band over the thinking placeholder: moves for 80% of each 1.6 s cycle, then rests.
enum Sheen {
    static let period: TimeInterval = 1.6
    static let moving = 0.8

    /// How far across the bar the band is, 0 to 1, or nil while it rests.
    static func position(at elapsed: TimeInterval) -> Double? {
        guard elapsed.isFinite else { return nil }
        let t = elapsed.truncatingRemainder(dividingBy: period) / period
        guard t >= 0, t < moving else { return nil }
        let u = t / moving
        return u * u * (3 - 2 * u)
    }
}

/// Whether the chat should follow a growing reply. The user's own scrolling always wins.
enum ChatFollow {
    /// How far above the end still counts as being at the bottom.
    static let slack: CGFloat = 40
    static let interval: TimeInterval = 0.2

    static func atBottom(distance: CGFloat) -> Bool { distance <= slack }

    static func mayFollow(now: Date, last: Date?) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= interval
    }
}

/// Where the chat list is scrolled, read from AppKit's own live-scroll events: only the user scrolls that way, so a
/// reply growing (or Glide's own scroll) never counts as the user leaving the bottom.
@MainActor
final class ScrollPin {
    private(set) var attached = false
    private(set) var pinned = true
    var lastFollow: Date?
    var trailing = false
    private weak var scroll: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private var wheel: Any?

    var shouldFollow: Bool { attached && pinned }

    func pin() { pinned = true }

    func attach(to view: NSScrollView?) {
        guard view !== scroll else { return }
        detach()
        guard let view else { return }
        scroll = view
        attached = true
        for name in [NSScrollView.didLiveScrollNotification, NSScrollView.didEndLiveScrollNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        // A mouse wheel without a trackpad phase is not always a live scroll.
        wheel = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            DispatchQueue.main.async { MainActor.assumeIsolated { if event.window === self?.scroll?.window { self?.refresh() } } }
            return event
        }
    }

    func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let wheel { NSEvent.removeMonitor(wheel) }
        wheel = nil
        scroll = nil
        attached = false
    }

    private func refresh() {
        guard let scroll, let doc = scroll.documentView else { return }
        let clip = scroll.contentView.bounds
        let distance = doc.isFlipped ? doc.frame.height - clip.maxY : clip.minY - doc.frame.minY
        pinned = ChatFollow.atBottom(distance: distance)
    }
}

/// Put in the background of the chat list's content to let `ScrollPin` find the scroll view around it.
struct ScrollWatcher: NSViewRepresentable {
    let pin: ScrollPin

    final class Probe: NSView {
        var pin: ScrollPin?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { pin?.detach() } else { pin?.attach(to: enclosingScrollView) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.pin = pin
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {}

    static func dismantleNSView(_ probe: Probe, coordinator: ()) { probe.pin?.detach() }
}

/// An SF Symbol that swaps with the system replace effect and bounces once when `key` changes. Plain under Reduce Motion.
struct StateSymbol<Key: Hashable>: View {
    let name: String
    let key: Key
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: name)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? nil : key)
    }
}

extension View {
    /// The outline around the steps of a task, and around the placeholder they replace.
    func activityBox() -> some View {
        padding(.horizontal, DS.Space.m)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous).strokeBorder(DS.stroke).allowsHitTesting(false))
    }
}

/// The shape of one step, an icon and a short line, with a light band sweeping over it, shown while Glide thinks and
/// nothing has arrived. The clock only ticks while `animating` is true and the view exists; under Reduce Motion it is still.
struct ThinkingPlaceholder: View {
    let animating: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bars: some View {
        // The hidden text gives it the height of a step's line.
        Text(" ").font(DS.Font.caption).hidden().frame(width: 173, alignment: .leading).overlay {
            HStack(spacing: 9) {
                Circle().frame(width: 12, height: 12)
                RoundedRectangle(cornerRadius: 4.5, style: .continuous).frame(height: 9)
            }
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animating || reduceMotion)) { context in
            bars
                .foregroundStyle(Color.primary.opacity(0.10))
                .overlay {
                    if animating, !reduceMotion, let p = Sheen.position(at: context.date.timeIntervalSinceReferenceDate) {
                        GeometryReader { g in
                            LinearGradient(colors: [.clear, Color.primary.opacity(0.16), .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: g.size.width * 0.4)
                                .offset(x: -g.size.width * 0.4 + p * g.size.width * 1.4)
                        }
                        .mask(bars)
                    }
                }
        }
        .activityBox()
        .accessibilityHidden(true)
    }
}
