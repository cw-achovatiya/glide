import AppKit
import SwiftUI

// MARK: Visual system

enum Look {
    /// The saved theme's bright and dark ends, read each time so a change shows on the next draw.
    static var light: Color { Color(nsColor: Theme.current.light) }
    static var deep: Color { Color(nsColor: Theme.current.deep) }
    static var accent: LinearGradient { LinearGradient(colors: [light, deep], startPoint: .top, endPoint: .bottom) }
    static var reduceTransparency: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    static let ink = Color.white.opacity(0.92)
    static let mutedOpacity: CGFloat = 0.68
    static let muted = Color.white.opacity(mutedOpacity)
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var increaseContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    /// The bar and cards are dark in both modes. This much of the fill keeps the white text readable over a white page.
    static let surface = DS.hex(0x1C1C1E)
    static let surfaceOpacity: CGFloat = 0.82
    static let solidOpacity: CGFloat = 0.96
}

/// Dark fill over the window's blur plus a 1px inner hairline, shared by every panel.
private struct Chrome: ViewModifier {
    let radius: CGFloat
    let style: RoundedCornerStyle
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: style)
        let contrast = Look.increaseContrast
        let solid = Look.reduceTransparency || contrast
        content
            .background(shape.fill(LinearGradient(colors: [.white.opacity(solid ? 0 : 0.05), .clear], startPoint: .top, endPoint: .center)))
            .background(shape.fill(Color(nsColor: Look.surface).opacity(solid ? Look.solidOpacity : Look.surfaceOpacity)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(contrast ? 0.5 : 0.26), .white.opacity(contrast ? 0.5 : 0.10)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .clipShape(shape)
    }
}

extension View {
    /// The bar passes `.circular`: the window's own clip, blur and shadow are true circular arcs, and a squircle would not meet them at the ends.
    func glideChrome(radius: CGFloat, style: RoundedCornerStyle = .continuous) -> some View { modifier(Chrome(radius: radius, style: style)) }
}

/// Glide's mark: a small glowing teal orb.
struct Orb: View {
    var size: CGFloat = 9
    var body: some View {
        Circle().fill(Look.accent)
            .frame(width: size, height: size)
            .shadow(color: Look.light.opacity(0.55), radius: 5)
            .accessibilityElement()
            .accessibilityLabel("Glide")
    }
}

final class LevelSmoother: ObservableObject {
    var value: CGFloat = 0
    var pace = WaveformPace()
    var quiet = false
    func wake() {
        pace.reset()
        quiet = false
    }
    func next(_ target: CGFloat) -> CGFloat {
        value += (target - value) * (target > value ? 0.45 : 0.12)
        return value
    }
}

/// Live microphone waveform. Paused when `running` is false, so a hidden pill costs nothing, and after a second of
/// silence, until `AudioLevel.woke` says sound is back.
struct Waveform: View {
    let bars: Int
    let running: Bool
    @StateObject private var smoother = LevelSmoother()
    @State private var asleep = false

    var body: some View {
        let still = Look.reduceMotion
        let gradient = Gradient(colors: [Look.light, Look.deep])
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !running || asleep)) { context in
            Canvas { g, size in
                let t = context.date.timeIntervalSinceReferenceDate
                let level = smoother.next(AudioLevel.current)
                smoother.quiet = smoother.pace.isQuiet(level: level, now: t)
                let barWidth: CGFloat = 3
                let gap = (size.width - barWidth * CGFloat(bars)) / CGFloat(max(bars - 1, 1))
                let middle = Double(bars - 1) / 2
                for i in 0..<bars {
                    let centre = 1 - abs(Double(i) - middle) / max(middle, 1)
                    let envelope = 0.4 + 0.6 * centre
                    let wobble = still ? 1 : 0.7 + 0.3 * sin(t * 7.5 + Double(i) * 1.4)
                    let idle = still ? 0 : 0.05 * (1 + sin(t * 2.4 + Double(i) * 0.8))
                    let fraction = 0.16 + idle + 0.84 * Double(level) * envelope * wobble
                    let h = max(barWidth, size.height * CGFloat(min(fraction, 1)))
                    let rect = CGRect(x: CGFloat(i) * (barWidth + gap), y: (size.height - h) / 2, width: barWidth, height: h)
                    g.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2),
                           with: .linearGradient(gradient,
                                                 startPoint: CGPoint(x: 0, y: rect.minY), endPoint: CGPoint(x: 0, y: rect.maxY)))
                }
            }
            .onChange(of: context.date) { _, _ in
                if smoother.quiet, AudioLevel.current < WaveformPace.quietLevel { asleep = true }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AudioLevel.woke)) { _ in
            smoother.wake()
            asleep = false
        }
        .onChange(of: running) { _, on in
            if on {
                smoother.wake()
                asleep = false
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Listening")
    }
}

/// A thin teal arc turning slowly while Glide works. Static under Reduce Motion.
struct Spinner: View {
    let running: Bool
    /// The task ended well: the arc closes into a ring and a check draws.
    var done = false
    @State private var began: Date?

    var body: some View {
        let still = Look.reduceMotion
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !running || still || done)) { context in
            let turns = PillMotion.spinnerTurns(elapsed: began.map { context.date.timeIntervalSince($0) } ?? 0)
            ZStack {
                Circle().stroke(Color.white.opacity(0.1), lineWidth: 2)
                Circle().trim(from: 0, to: 0.7)
                    .stroke(AngularGradient(colors: [Look.deep.opacity(0), Look.light], center: .center, startAngle: .zero, endAngle: .degrees(252)),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(still ? -90 : -90 + turns * 360))
                    .opacity(done ? 0 : 1)
                    .animation(doneAnimation(PillMotion.ringClose), value: done)
                Circle().trim(from: 0, to: done ? 1 : 0)
                    .stroke(Look.light, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(doneAnimation(PillMotion.ringClose), value: done)
                DoneCheck().trim(from: 0, to: done ? 1 : 0)
                    .stroke(Look.light, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .animation(doneAnimation(PillMotion.checkDraw, delay: PillMotion.ringClose), value: done)
            }
            .frame(width: 16, height: 16)
        }
        .onAppear { if running { began = Date() } }
        .onChange(of: running) { _, on in began = on ? Date() : nil }
        .accessibilityElement()
        .accessibilityLabel("Working")
    }

    /// Drawing is animated; going back to spinning, and Reduce Motion, are instant.
    private func doneAnimation(_ duration: Double, delay: Double = 0) -> Animation? {
        done && !Look.reduceMotion ? .easeOut(duration: duration).delay(delay) : nil
    }
}

/// The check mark, drawn in the spinner's 16 pt square so a trim can draw it on.
private struct DoneCheck: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.28, y: rect.minY + rect.height * 0.54))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.44, y: rect.minY + rect.height * 0.69))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.72, y: rect.minY + rect.height * 0.35))
        return path
    }
}

// MARK: Pill

enum PillMode { case input, listening, working, paused, dictating, flash, resting, speaking }

final class PillModel: ObservableObject {
    @Published var mode: PillMode = .flash
    @Published var text = ""
    @Published var running = false
    /// Voice typing is turning speech into text: the bars give way to a spinner.
    @Published var busy = false
    /// The words have been typed: a check mark before the bar goes away.
    @Published var done = false
    /// The task ended well: the spinner draws its check before the bar's usual ending.
    @Published var finishing = false
    /// A new step line fades in; false while a question is open, when the text must change at once.
    var fadeStep = false
    var onStop: (() -> Void)?
    var onPause: (() -> Void)?
    var onResume: (() -> Void)?
    var onSkipSpeech: (() -> Void)?
    var onStopSpeech: (() -> Void)?
    var onResetPosition: (() -> Void)?
    var onTurnOffHandsFree: (() -> Void)?
    /// Hands-free is on; the resting capsule shows its stop button only then.
    @Published var handsFree = false

    /// The round stop button sits on the idle hands-free capsule only: not while talking, working, asking or flashing.
    static func showsHandsFreeStop(mode: PillMode, handsFree: Bool) -> Bool { mode == .resting && handsFree }

    /// A click on the stop button, and the moment it was made: the double-click that may follow must not reset the bar's place.
    private(set) var stopTappedAt = Date.distantPast
    static let stopDoubleClickGap: TimeInterval = 0.5

    var onFinishDictation: (() -> Void)?
    var onDiscardDictation: (() -> Void)?
    /// Voice typing goes on without the key held, so the capsule carries its own Finish and Discard buttons.
    @Published var dictationLocked = false
    /// The microphone is open but has given no sound yet: the bars stand still and dim.
    @Published var arming = false

    var onTurnOnHandsFree: (() -> Void)?
    /// The user stopped hands-free from the capsule: it stays, switched off, so one click starts it again.
    @Published var offCapsule = false

    /// The play button sits on the capsule only while it is showing hands-free as off.
    static func showsHandsFreeStart(mode: PillMode, handsFree: Bool, offCapsule: Bool) -> Bool {
        mode == .resting && !handsFree && offCapsule
    }

    func turnOffHandsFree(now: Date = Date()) {
        guard handsFree else { return }
        handsFree = false
        offCapsule = true
        stopTappedAt = now
        onTurnOffHandsFree?()
    }

    func turnOnHandsFree(now: Date = Date()) {
        guard !handsFree, offCapsule else { return }
        stopTappedAt = now
        onTurnOnHandsFree?()
    }

    func mayResetPosition(now: Date = Date()) -> Bool {
        now.timeIntervalSince(stopTappedAt) > Self.stopDoubleClickGap
    }

    static let height: CGFloat = 52
    static let width: CGFloat = 500
    /// Room for the waveform, the word and the 24 pt stop slot, kept even after the button goes so nothing moves while the capsule hides.
    static let restingSize = NSSize(width: 184, height: 28)
    static let dictatingHeight: CGFloat = 34
    /// The same for every label and state, so nothing moves while the user speaks.
    static let lockedWidth: CGFloat = 268
    /// Where the text (and the input field) starts inside the pill.
    static let textX: CGFloat = 64
    private static let textFont = NSFont.systemFont(ofSize: 14, weight: .medium)
    private static let labelFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    /// Fixed width, except a flash grows (up to 660) so a short answer is not cut off.
    static func size(for mode: PillMode, text: String = "", locked: Bool = false) -> NSSize {
        if mode == .resting { return restingSize }
        if mode == .dictating {
            if locked { return NSSize(width: lockedWidth, height: dictatingHeight) }
            let label = (text as NSString).size(withAttributes: [.font: labelFont]).width
            return NSSize(width: text.isEmpty ? 92 : min(ceil(14 + 34 + 8 + label + 16), 360), height: dictatingHeight)
        }
        guard mode == .flash else { return NSSize(width: width, height: height) }
        let textWidth = (text as NSString).size(withAttributes: [.font: textFont]).width
        return NSSize(width: min(max(width, ceil(textX + textWidth + 26)), 660), height: height)
    }

    static let hoverHold: TimeInterval = 1.5
    static let longestHold: TimeInterval = 30

    /// How much longer a message whose time is up stays, or nil when it may go: a pointer on it is someone reading,
    /// until it has been there so long that it was only left there.
    static func flashHold(mode: PillMode, pointerInside: Bool, held: TimeInterval) -> TimeInterval? {
        mode == .flash && pointerInside && held < longestHold ? hoverHold : nil
    }

    /// The bar's line when it comes back to work: the last step, and the bare word only before the first one.
    static func workingText(after lastStep: String) -> String { lastStep.isEmpty ? "Working" : lastStep }

    static func flashFits(_ text: String) -> Bool {
        let textWidth = (text as NSString).size(withAttributes: [.font: textFont]).width
        return !text.contains("\n") && ceil(textX + textWidth + 26) <= 660
    }
}

struct PillView: View {
    @ObservedObject var model: PillModel

    var body: some View {
        let resting = model.mode == .resting
        Group {
            if model.mode == .dictating {
                HStack(spacing: 8) {
                    ZStack {
                        Waveform(bars: 7, running: model.running && !model.busy && !model.done && !model.arming).frame(width: 34, height: 18)
                            .opacity(model.busy || model.done ? 0 : model.arming ? 0.4 : 1).scaleEffect(model.busy || model.done ? 0.6 : 1)
                        Spinner(running: model.running && model.busy && !model.done)
                            .opacity(model.busy && !model.done ? 1 : 0).scaleEffect(model.busy && !model.done ? 1 : 0.6)
                        Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Look.light)
                            .opacity(model.done ? 1 : 0).scaleEffect(model.done ? 1 : 0.5)
                    }
                    .frame(width: 34, height: 18)
                    if !model.text.isEmpty {
                        Text(model.text).font(DS.Font.label.weight(.medium)).foregroundStyle(Look.muted).lineLimit(1)
                            .transition(.opacity)
                    }
                    if model.dictationLocked {
                        Spacer(minLength: 0)
                        HStack(spacing: 2) {
                            CapsuleButton(label: "Discard", symbol: "xmark") { model.onDiscardDictation?() }
                            CapsuleButton(label: "Finish", symbol: "checkmark") { model.onFinishDictation?() }
                        }
                        .transition(.opacity)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, model.dictationLocked ? 6 : 14)
                .transition(.opacity)
            } else if resting {
                HStack(spacing: 8) {
                    let stop = PillModel.showsHandsFreeStop(mode: model.mode, handsFree: model.handsFree)
                    let start = PillModel.showsHandsFreeStart(mode: model.mode, handsFree: model.handsFree, offCapsule: model.offCapsule)
                    ZStack {
                        Waveform(bars: 5, running: model.running && model.handsFree).frame(width: 22, height: 14)
                            .opacity(model.handsFree ? 1 : 0)
                        // As wide as the bars, so the word starts at the same place.
                        HStack(spacing: 1.75) {
                            ForEach(0..<5, id: \.self) { _ in Capsule().fill(Look.muted).frame(width: 3, height: 3) }
                        }
                        .opacity(model.handsFree ? 0 : 0.7)
                    }
                    .frame(width: 22, height: 14)
                    Text(model.handsFree ? "Listening" : "Hands-free off").font(DS.Font.caption.weight(.medium)).foregroundStyle(Look.muted).lineLimit(1)
                    Spacer(minLength: 0)
                    ZStack {
                        CapsuleButton(label: "Turn off hands-free", symbol: "stop.fill") { model.turnOffHandsFree() }
                            .opacity(stop ? 1 : 0)
                            .allowsHitTesting(stop)
                            .accessibilityHidden(!stop)
                        CapsuleButton(label: "Turn on hands-free", symbol: "play.fill") { model.turnOnHandsFree() }
                            .opacity(start ? 1 : 0)
                            .allowsHitTesting(start)
                            .accessibilityHidden(!start)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 2)
                .transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    leading.frame(width: 36).frame(width: PillModel.textX - 16, alignment: .leading)
                    if model.mode != .input {
                        ZStack(alignment: .leading) {
                            // The tick would otherwise stand beside a step that reads as still going on.
                            Text(model.finishing ? "Done" : model.text)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Look.ink)
                                .lineLimit(model.mode == .speaking ? 2 : 1)
                                .truncationMode(model.mode == .listening ? .head : .tail)
                                .help(model.text)
                                .id(model.mode == .working ? model.text : "")
                                .transition(.opacity)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .animation(model.fadeStep ? .easeOut(duration: PillMotion.stepFade) : nil, value: model.text)
                    }
                    Spacer(minLength: 0)
                    if model.mode == .working {
                        HStack(spacing: 6) {
                            PillButton(title: "Pause", key: "esc", primary: false, help: "Pause and take over (Esc)") { model.onPause?() }
                            PillButton(title: "Stop", key: "esc esc", primary: true,
                                       help: "Stop the task (Esc twice\(Shortcuts.label(.stopTask).map { ", or \($0)" } ?? ""))") { model.onStop?() }
                        }
                        // Kept in place beside the tick, where there is nothing left to pause or stop.
                        .disabled(model.finishing)
                        .opacity(model.finishing ? 0.45 : 1)
                        .padding(.leading, 8)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                    if model.mode == .paused {
                        HStack(spacing: 6) {
                            PillButton(title: "Resume", primary: true, help: "Carry on") { model.onResume?() }
                            PillButton(title: "Stop", key: "esc", primary: false, help: "Stop the task (Esc)") { model.onStop?() }
                        }
                        .padding(.leading, 8)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                    if model.mode == .speaking {
                        HStack(spacing: 6) {
                            PillButton(title: "Skip", primary: false, help: "Skip to the next sentence") { model.onSkipSpeech?() }
                            PillButton(title: "Stop", primary: true, help: "Stop Glide talking") { model.onStopSpeech?() }
                        }
                        .padding(.leading, 8)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, [.working, .paused, .speaking].contains(model.mode) ? 11 : 22)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glideChrome(radius: (resting ? PillModel.restingSize.height : model.mode == .dictating ? PillModel.dictatingHeight : PillModel.height) / 2, style: .circular)
        .animation(Look.reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.86), value: model.mode)
        .animation(Look.reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: model.busy)
        .animation(Look.reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.7), value: model.done)
    }

    @ViewBuilder private var leading: some View {
        switch model.mode {
        case .listening:
            Waveform(bars: 7, running: model.running && !model.arming).frame(width: 34, height: 22)
                .opacity(model.arming ? 0.4 : 1)
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
        case .working:
            Spinner(running: model.running, done: model.finishing)
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
        case .paused:
            Image(systemName: "pause.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.ink)
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
        case .speaking:
            Image(systemName: "speaker.wave.2.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.ink)
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
        default:
            Orb().transition(.opacity)
        }
    }
}

/// A labelled button for the bar: words, never an icon alone.
private struct PillButton: View {
    let title: String
    /// The key that does the same, shown dimmer after the word.
    var key = ""
    let primary: Bool
    let help: String
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        let ink = primary ? Color.black.opacity(0.85) : Look.ink
        // Not a `Capsule`, whose edge is drawn with small ticks where its ends meet the straight sides.
        let shape = RoundedRectangle(cornerRadius: DS.Size.control / 2, style: .circular)
        Button(action: action) {
            (Text(title) + (key.isEmpty ? Text("") : Text("  " + key).font(.system(size: 11, weight: .medium)).foregroundColor(primary ? Color.black.opacity(0.55) : Look.muted)))
                .font(DS.Font.label.weight(.semibold))
                .foregroundStyle(ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: DS.Size.control)
                .background(shape.fill(primary ? Color.white.opacity(hover.on ? 1 : 0.92) : Color.white.opacity(hover.on ? 0.22 : 0.13)))
                .overlay(shape.strokeBorder(Color.white.opacity(primary ? 0 : 0.14), lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(.press)
        .onHover { hover.on = $0 }
        .help(help)
        .accessibilityLabel(title)
        .accessibilityHint(key.isEmpty ? help : "Or press \(key)")
    }
}

/// A round button on one of the small capsules.
private struct CapsuleButton: View {
    let label: String
    let symbol: String
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(Look.ink)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.white.opacity(hover.on ? 0.22 : 0.13)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .onHover { inside in
            guard inside != hover.on else { return }
            hover.on = inside
            PillCursor.hover(inside)
        }
        // A click can take the button away before the pointer has left it.
        .onDisappear { if hover.on { PillCursor.hover(false) } }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The bar's panel never becomes key, so macOS keeps picking the cursor of whatever is underneath, such as a text field.
/// The bar's host asks here on every move over it.
@MainActor enum PillCursor {
    private static var overButton = false

    static var current: NSCursor { overButton ? .pointingHand : .arrow }

    static func hover(_ inside: Bool) {
        overButton = inside
        current.set()
    }
}

final class HoverState: ObservableObject { @Published var on = false }

/// Hosting view that takes the first click even though the panel never becomes key.
final class ClickHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The bar's content: dragging anywhere that is not a button moves the bar; a double-click puts it back.
final class DragHost: NSHostingView<PillView> {
    var onDoubleClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() } else { super.mouseDown(with: event) }
    }

    private var tracking: NSTrackingArea?

    /// AppKit asks again on every change of size or place, and keeps each area until it is removed.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) { MainActor.assumeIsolated { PillCursor.current.set() } }

    override func mouseMoved(with event: NSEvent) { MainActor.assumeIsolated { PillCursor.current.set() } }
}

// MARK: Card and confirm

private struct CloseButton: View {
    let action: () -> Void
    @StateObject private var hover = HoverState()
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                .foregroundStyle(hover.on ? Look.ink : Look.muted)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(hover.on ? 0.22 : 0.13)))
                .contentShape(Circle())
        }
        .buttonStyle(.press)
        .onHover { hover.on = $0 }
        .accessibilityLabel("Close")
    }
}

/// What the model wrote, with its bold, code and heading marks drawn instead of printed.
func markdown(_ text: String) -> AttributedString {
    guard text.contains("```") || text.contains("#") else { return inlineMarkdown(text) }
    var blocks: [AttributedString] = []
    var lines: [Substring] = []
    var inFence = false
    func flush() {
        guard !lines.isEmpty else { return }
        let block = lines.joined(separator: "\n")
        lines = []
        // The inline parser joins the lines of a fence into one, so its body is never parsed.
        guard inFence else { return blocks.append(inlineMarkdown(block)) }
        var code = AttributedString(block)
        code.inlinePresentationIntent = .code
        blocks.append(code)
    }
    for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
        let trimmed = line.drop(while: \.isWhitespace)
        // "```ls```" on one line is inline code, not a fence.
        if trimmed.hasPrefix("```"), !trimmed.drop(while: { $0 == "`" }).contains("`") {
            flush()
            inFence.toggle()
        } else if !inFence, let mark = line.range(of: #"^#{1,6}\s+(?=\S)"#, options: .regularExpression) {
            flush()
            var heading = inlineMarkdown(String(line[mark.upperBound...]))
            heading.inlinePresentationIntent = .stronglyEmphasized
            blocks.append(heading)
        } else {
            lines.append(line)
        }
    }
    flush()
    return blocks.enumerated().reduce(into: AttributedString()) { out, block in
        if block.offset > 0 { out += AttributedString("\n") }
        out += block.element
    }
}

private func inlineMarkdown(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
}

private extension View {
    /// Fades the last lines of a scrolling text, to say there is more below.
    func fadesAtBottom(_ on: Bool, height: CGFloat) -> some View {
        mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(on ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: min(24, height))
            }
        }
    }
}

/// The button under a message that does what the message asks for.
struct CardAction {
    let title: String
    let run: () -> Void

    /// The page of Glide's Settings a message names, as in "Turn it on in Settings > Voice." macOS has a Settings too.
    static func settingsPage(in text: String) -> SettingsTab? {
        SettingsTab.allCases.first { text.range(of: #"(?<!System )Settings > \#($0.rawValue)\b"#, options: .regularExpression) != nil }
    }
}

struct CardView: View {
    let text: String
    let textHeight: CGFloat
    let overflows: Bool
    let onClose: () -> Void
    var onCopy: () -> Void = {}
    var action: CardAction?
    static let width: CGFloat = 380
    static let actionGap: CGFloat = DS.Space.m
    /// All the room between the dot and the two buttons.
    static let textWidth: CGFloat = width - 18 - 8 - 12 - 12 - 2 * DS.Size.smallControl - 4 - 14

    static func bodyText(_ text: String) -> some View {
        Text(markdown(text)).font(.system(size: 14)).lineSpacing(3).foregroundStyle(Look.ink)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.actionGap) {
            message
            // Under the first letter of the text.
            if let action { PillButton(title: action.title, primary: true, help: action.title, action: action.run).padding(.leading, 8 + 12) }
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .glideChrome(radius: DS.Radius.panel)
    }

    private var message: some View {
        // An answer of one line stands level with the buttons.
        HStack(alignment: textHeight <= DS.Size.smallControl ? .center : .top, spacing: 12) {
            Orb(size: 8).frame(height: 18)
            ScrollView {
                Self.bodyText(text)
                    .textSelection(.enabled)
                    .environment(\.openURL, ReplyLink.action)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Room to scroll the last line clear of the fade.
                    .padding(.bottom, overflows ? 24 : 0)
            }
            .overlayScrollbar()
            .frame(height: textHeight)
            .fadesAtBottom(overflows, height: textHeight)
            HStack(spacing: 4) {
                CopyIconButton(text: text, onCard: true, copied: onCopy)
                CloseButton(action: onClose)
            }
        }
    }
}

/// Whether a question too long for its card has been read to the end. Until then it cannot be approved.
@MainActor
final class ConfirmReading: ObservableObject {
    @Published private(set) var seenEnd = true
    private var seenAt: TimeInterval = 0
    var onSeen: () -> Void = {}

    func begin(overflows: Bool) {
        seenEnd = !overflows
        seenAt = 0
    }

    /// `text`: the whole text's frame inside the part of the card that shows it, `height` tall. A view that has not
    /// been laid out yet has no height, and that is not the end of the text.
    func moved(text: CGRect, height: CGFloat, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !seenEnd, text.height > height, text.maxY <= height + 12 else { return }
        seenEnd = true
        seenAt = now
        onSeen()
    }

    /// The press that reached the end must not be the one that approves, nor a second one already on its way.
    func mayApprove(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        seenEnd && now - seenAt >= ConfirmKey.settleTime
    }
}

struct ConfirmBody: View {
    let summary: String
    /// Capped height; a longer summary scrolls so all of it can be read before approving.
    let textHeight: CGFloat
    let overflows: Bool
    @ObservedObject var countdown: ConfirmCountdownModel
    @ObservedObject var reading: ConfirmReading
    static let width: CGFloat = 420
    static let textWidth: CGFloat = width - 20 - 30 - 12 - 20
    static let buttonHeight: CGFloat = 32
    static let noteHeight: CGFloat = 24
    private static let space = "question"

    /// The line above the buttons keeps its room from the start, so nothing moves when it goes.
    static func hasNote(overflows: Bool) -> Bool { overflows || Look.reduceMotion }

    static func summaryText(_ summary: String) -> some View {
        Text(summary).font(.system(size: 14, weight: .medium)).lineSpacing(2.5).foregroundStyle(Look.ink)
    }

    static func commandText(_ command: String) -> some View {
        Text(command).font(.system(size: 12, design: .monospaced)).lineSpacing(2.5).foregroundStyle(Look.ink)
    }

    /// Splits "…an app that can run it? “command”" so the command gets a box of its own. Any other question, or one with
    /// words after the command, stays whole: every word of it is always on the card.
    static func parts(_ summary: String) -> (heading: String, command: String?) {
        guard summary.hasSuffix("”"), let opens = summary.range(of: "an app that can run it? “") else { return (summary, nil) }
        let command = summary[opens.upperBound...].dropLast()
        guard !command.isEmpty else { return (summary, nil) }
        return (summary[..<opens.upperBound].dropLast(2).description, String(command))
    }

    static let boxPadding: CGFloat = DS.Space.s
    static let boxGap: CGFloat = DS.Space.s

    var body: some View {
        let parts = Self.parts(summary)
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Look.light)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Look.deep.opacity(0.28)))
                .overlay(Circle().strokeBorder(Look.light.opacity(0.25), lineWidth: 1))
            VStack(alignment: .leading, spacing: Self.boxGap) {
                if let command = parts.command {
                    Self.summaryText(parts.heading).fixedSize(horizontal: false, vertical: true)
                    scrolling(Self.commandText(command))
                        .padding(Self.boxPadding)
                        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                } else {
                    scrolling(Self.summaryText(summary))
                }
            }
            .padding(.top, 5)
        }
        .padding(EdgeInsets(top: 18, leading: 20, bottom: 0, trailing: 20))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) {
            if Self.hasNote(overflows: overflows) {
                HStack(spacing: 8) {
                    Text("Scroll to the end to approve").opacity(reading.seenEnd ? 0 : 1).accessibilityHidden(reading.seenEnd)
                    Spacer(minLength: 0)
                    if Look.reduceMotion { Text("Answers no in \(countdown.secondsLeft) s").monospacedDigit() }
                }
                .font(DS.Font.caption).foregroundStyle(Look.muted).lineLimit(1)
                .frame(height: Self.noteHeight)
                .padding(.horizontal, 20)
                .padding(.bottom, 16 + Self.buttonHeight + 2)
            }
        }
        .overlay(alignment: .bottom) {
            if !Look.reduceMotion {
                // On a track inside the card, so it reads as time running out and not as a border.
                Capsule().fill(Color.white.opacity(0.13))
                    .overlay(alignment: .leading) {
                        GeometryReader { box in Capsule().fill(Look.light).frame(width: box.size.width * countdown.fraction) }
                    }
                    .frame(height: 3)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 7)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .glideChrome(radius: DS.Radius.panel)
        .accessibilityElement(children: .contain)
    }

    private func scrolling(_ text: some View) -> some View {
        ScrollView {
            text
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, overflows ? 24 : 0)
                .background(GeometryReader { text in
                    let frame = text.frame(in: .named(Self.space))
                    Color.clear.onChange(of: frame, initial: true) { _, now in reading.moved(text: now, height: textHeight) }
                })
        }
        .overlayScrollbar()
        .coordinateSpace(name: Self.space)
        .frame(height: textHeight)
        .fadesAtBottom(overflows, height: textHeight)
    }
}

/// "Your turn": what the user has to do themselves. The buttons under it are AppKit's, as on the confirm card.
struct HandOverBody: View {
    let what: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.point.up.left.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Look.light)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Look.deep.opacity(0.28)))
                .overlay(Circle().strokeBorder(Look.light.opacity(0.25), lineWidth: 1))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Your turn").font(.system(size: 14, weight: .semibold)).foregroundStyle(Look.ink)
                Text(what).font(.system(size: 14)).lineSpacing(2.5).foregroundStyle(Look.ink)
                Text("Glide waits. Press Done when you have finished.").font(DS.Font.caption).foregroundStyle(Look.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(EdgeInsets(top: 18, leading: 20, bottom: 0, trailing: 20))
    }
}

/// AppKit button for the confirm card, so the approve guard can read the real click event.
/// No key equivalent: its answer key is caught globally by `ConfirmKeyCapture` instead.
final class GlideButton: NSButton {
    private let primary: Bool
    /// The answer key, drawn dimmer after the title.
    private let hint: String
    private var hovering = false { didSet { needsDisplay = true } }
    /// When the mouse button went down on this press, on the `systemUptime` clock. Nil for a press without a mouse.
    private(set) var pressedAt: TimeInterval?

    init(title: String, hint: String = "", keyName: String = "", primary: Bool, target: AnyObject, action: Selector) {
        self.primary = primary
        self.hint = hint
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        refusesFirstResponder = true
        keyEquivalent = ""
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        if !keyName.isEmpty { setAccessibilityHelp("Or press \(keyName)") }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    /// Returns once the mouse button is up again, after the action has run.
    override func mouseDown(with event: NSEvent) {
        pressedAt = event.timestamp
        super.mouseDown(with: event)
        pressedAt = nil
    }

    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.45 } }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        if primary {
            let dim: CGFloat = isHighlighted ? 0.85 : (hovering ? 1.08 : 1)
            // One flat bright fill: over the gradient's deep end the dark label and key hint were too faint to read.
            shade(Theme.current.light, dim).setFill()
            shape.fill()
            NSColor.white.withAlphaComponent(0.22).setStroke()
        } else {
            NSColor.white.withAlphaComponent(isHighlighted ? 0.26 : (hovering ? 0.22 : 0.13)).setFill()
            shape.fill()
            NSColor.white.withAlphaComponent(0.14).setStroke()
        }
        shape.lineWidth = 1
        shape.stroke()
        let color = primary ? NSColor(red: 0.02, green: 0.13, blue: 0.16, alpha: 1) : NSColor.white.withAlphaComponent(0.88)
        let label = NSMutableAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: color])
        if !hint.isEmpty {
            label.append(NSAttributedString(string: "  " + hint, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: color.withAlphaComponent(0.75)]))
        }
        let size = label.size()
        label.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }

    private func shade(_ color: NSColor, _ k: CGFloat) -> NSColor {
        let c = color.usingColorSpace(.sRGB) ?? color
        return NSColor(red: min(1, c.redComponent * k), green: min(1, c.greenComponent * k), blue: min(1, c.blueComponent * k), alpha: 1)
    }
}

/// Height a SwiftUI text block needs at a fixed width.
@MainActor
private func measure(_ view: some View, width: CGFloat) -> CGFloat {
    ceil(NSHostingController(rootView: view.frame(width: width)).sizeThatFits(in: CGSize(width: width, height: 10_000)).height)
}

// MARK: Panels

private final class KeyPanel: NSPanel {
    var wantsKey = false
    /// Esc that no view in the panel took.
    var onCancel: (() -> Void)?
    /// For tests: the panel remembers that it is shown or hidden and never reaches the screen or takes the keyboard.
    var headless = false
    private var shownHeadless = false

    override var canBecomeKey: Bool { wantsKey }
    override var isVisible: Bool { headless ? shownHeadless : super.isVisible }

    override func orderFrontRegardless() {
        if headless { shownHeadless = true } else { super.orderFrontRegardless() }
    }

    override func orderOut(_ sender: Any?) {
        if headless { shownHeadless = false } else { super.orderOut(sender) }
    }

    override func makeKey() {
        if !headless { super.makeKey() }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let onCancel { onCancel() } else { super.keyDown(with: event) }
    }
}

/// Returns the panel and the view to put content in. macOS 26 uses real glass, older systems a blur,
/// and Reduce Transparency a solid fill.
private func makePanel(radius: CGFloat) -> (KeyPanel, NSView) {
    let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.level = .statusBar
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.appearance = NSAppearance(named: .vibrantDark)
    let (root, host) = makeBackdrop()
    panel.contentView = root
    round(panel.contentView, radius: radius)
    return (panel, host)
}

/// The panel's root view and the view to put content in.
private func makeBackdrop() -> (root: NSView, host: NSView) {
    let root: NSView
    let host: NSView
    if Look.reduceTransparency {
        host = NSView()
        host.wantsLayer = true
        host.layer?.backgroundColor = Look.surface.withAlphaComponent(Look.solidOpacity).cgColor
        root = host
    } else if let glass = glassBackdrop() {
        root = glass.root
        host = glass.host
    } else {
        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        host = blur
        root = blur
    }
    host.wantsLayer = true
    host.layer?.cornerCurve = .continuous
    host.layer?.masksToBounds = true
    return (root, host)
}

/// Real glass needs the macOS 26 SDK to compile, and macOS 26 to run.
private func glassBackdrop() -> (root: NSView, host: NSView)? {
    #if compiler(>=6.2)
    if #available(macOS 26, *) {
        let glass = NSGlassEffectView()
        glass.tintColor = NSColor.black.withAlphaComponent(0.12)
        let host = NSView()
        glass.contentView = host
        return (glass, host)
    }
    #endif
    return nil
}

/// A layer's corner radius does not clip behind-window blur, or the window shadow; the mask image does.
private func round(_ view: NSView?, radius: CGFloat) {
    guard let view else { return }
    #if compiler(>=6.2)
    if #available(macOS 26, *), let glass = view as? NSGlassEffectView {
        glass.cornerRadius = radius
        glass.window?.invalidateShadow()
        return
    }
    #endif
    view.layer?.cornerRadius = radius
    guard let glass = view as? NSVisualEffectView else { return }
    let side = radius * 2 + 1
    let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        return true
    }
    mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    mask.resizingMode = .stretch
    glass.maskImage = mask
    glass.window?.invalidateShadow()
}

private func fill(_ glass: NSView, with content: NSView) {
    content.frame = glass.bounds
    content.autoresizingMask = [.width, .height]
    glass.addSubview(content)
}

private func activeScreen() -> NSScreen {
    // A Mac whose only display was just unplugged has no screens for a moment.
    NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first ?? NSScreen()
}

/// Top of the usable area: below the menu bar, and below the notch when the menu bar hides.
private func topEdge(of screen: NSScreen) -> CGFloat {
    min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
}

@MainActor
private func fadeIn(_ panel: NSWindow, to frame: NSRect, grow: Bool = false) {
    if (panel as? KeyPanel)?.headless == true {
        panel.setFrame(frame, display: false)
        return panel.orderFrontRegardless()
    }
    panel.alphaValue = 0
    // The bar grows out of its own centre; cards and boxes rise a little.
    let start = grow ? frame.insetBy(dx: frame.width * 0.18, dy: frame.height * 0.3) : frame.offsetBy(dx: 0, dy: -8)
    panel.setFrame(Look.reduceMotion ? frame : start, display: true)
    panel.orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = grow ? 0.32 : 0.22
        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
        panel.animator().alphaValue = 1
        panel.animator().setFrame(frame, display: true)
    }
}

@MainActor
private func fadeOut(_ panel: NSWindow, shrink: Bool = false, done: @escaping @MainActor () -> Void) {
    NSAnimationContext.runAnimationGroup({ ctx in
        ctx.duration = shrink ? 0.22 : 0.16
        ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
        panel.animator().alphaValue = 0
        if shrink, !Look.reduceMotion {
            panel.animator().setFrame(panel.frame.insetBy(dx: panel.frame.width * 0.12, dy: panel.frame.height * 0.2), display: true)
        }
    }, completionHandler: { MainActor.assumeIsolated { done() } })
}

/// One confirmation card, so a late answer meant for it can tell whether it is still the card on screen.
@MainActor
final class ConfirmCard {
    weak var panel: AnyObject?

    nonisolated static func owns(current: AnyObject?, card: AnyObject?) -> Bool {
        guard let current, let card else { return false }
        return current === card
    }
}

/// Everything Glide draws: the pill (type, listening, working, resting), answer cards, highlights and confirmations.
@MainActor
final class ScreenUI: NSObject, Presenter, NSTextFieldDelegate {
    var onSubmit: ((String) -> Void)?
    var onStop: (() -> Void)? {
        didSet { model.onStop = { [weak self] in self?.onStop?() } }
    }
    var onPause: (() -> Void)? {
        didSet { model.onPause = { [weak self] in self?.onPause?() } }
    }
    var onResume: (() -> Void)? {
        didSet { model.onResume = { [weak self] in self?.onResume?() } }
    }
    var onSkipSpeech: (() -> Void)? {
        didSet { model.onSkipSpeech = { [weak self] in self?.onSkipSpeech?() } }
    }
    var onStopSpeech: (() -> Void)? {
        didSet { model.onStopSpeech = { [weak self] in self?.onStopSpeech?() } }
    }
    /// Set by the app; without it messages have no button to Settings.
    var onOpenSettings: ((SettingsTab) -> Void)?
    /// While paused, steps from the agent must not replace the Resume bar.
    private(set) var isPaused = false
    /// Hands-free listening: when nothing else shows, a small "Listening" capsule rests at the bottom.
    var onTurnOffHandsFree: (() -> Void)? {
        didSet { model.onTurnOffHandsFree = { [weak self] in self?.onTurnOffHandsFree?() } }
    }
    var onTurnOnHandsFree: (() -> Void)? {
        didSet { model.onTurnOnHandsFree = { [weak self] in self?.onTurnOnHandsFree?() } }
    }
    /// The buttons on the capsule while voice typing is locked on.
    var onFinishDictation: (() -> Void)? {
        didSet { model.onFinishDictation = { [weak self] in self?.onFinishDictation?() } }
    }
    var onDiscardDictation: (() -> Void)? {
        didSet { model.onDiscardDictation = { [weak self] in self?.onDiscardDictation?() } }
    }
    var handsFree = false {
        didSet {
            guard handsFree != oldValue else { return }
            model.handsFree = handsFree
            if handsFree { model.offCapsule = false }
            if handsFree, !pill.isVisible || pillHiding { showResting() }
            if !handsFree, model.mode == .resting, !model.offCapsule { hide() }
        }
    }

    /// The assistant itself went off: the switched-off capsule has nothing left to start, and nobody is there to answer.
    func dropOffCapsule() {
        closeInput()
        closeCard()
        clearMarks()
        guard model.offCapsule else { return }
        model.offCapsule = false
        if model.mode == .resting { hide() }
    }

    private let desktop: MacDesktop
    private let pill: KeyPanel
    /// The view inside the bar that holds its content.
    private var pillHost: NSView
    private var draggingUntil = Date.distantPast
    private var savePositionTimer: Timer?
    let model = PillModel()
    let field = NSTextField()
    private var clickMonitors: [Any] = []
    private var inputOpenedAt = Date.distantPast
    private var card: KeyPanel?
    private var cardTimer: Timer?
    private var marks: [(window: NSWindow, target: CGRect)] = []
    private var markTimer: Timer?
    private var confirmPanel: KeyPanel?
    let confirmKeys = ConfirmKeyCapture()
    private var confirmation: CheckedContinuation<ConfirmAnswer, Never>?
    private var confirmTimer: Timer?
    /// Around what the open question is about.
    private(set) var askRing: NSWindow?
    private var handedOver: CheckedContinuation<HandOver, Never>?
    private var handOverPanel: KeyPanel?
    private var handOverTimer: Timer?
    private var confirmShownAt = TimeInterval.infinity
    private(set) var reading = ConfirmReading()
    /// The input box was opened with the card's "Change…" button: what is typed there is a change, never a yes.
    private(set) var changing = false
    private var waitingShown = false
    private static let waitingText = "Waiting for your answer"
    private var countdown = ConfirmCountdown(now: Date())
    private let countdownModel = ConfirmCountdownModel()
    private(set) var announcer = StateAnnouncer()
    /// The last step the bar showed, so it comes back after a question instead of the bare word "Working".
    private var lastStep = ""
    private var flashTimer: Timer?
    private var doneTimer: Timer?
    private var doneMoment = DoneMoment()
    private var doneEnding: ((_ notice: String?) -> Void)?
    /// The answer the bar is flashing right now, so a notice after it joins it instead of replacing it.
    private var answerFlash: String?
    private var shownThisTask = false
    private var isWorking = false
    private var pausedText = ""
    /// Text left in the bar when it was closed without sending; kept until it is sent.
    private var draft = ""
    private var recall = RequestRecall()
    /// For the Up arrow, newest first. They come from the chat, so what the user deletes there is gone here too.
    var earlierRequests: () -> [String] = { RequestRecall.requests(in: ChatLog.shared.turns) }
    private var passThrough = false
    /// Bumped on every show or hide, so a stale fade-out never hides a newer state.
    private var generation = 0
    private var pillHiding = false

    /// `headless` is for tests: the bar keeps its state but never shows.
    init(desktop: MacDesktop, headless: Bool = false) {
        self.desktop = desktop
        let (panel, glass) = makePanel(radius: PillModel.height / 2)
        pill = panel
        pillHost = glass
        super.init()
        pill.headless = headless
        pill.onCancel = { [weak self] in self?.closeInput() }
        Self.buildPill(into: glass, model: model, field: field)
        model.onResetPosition = { [weak self] in self?.resetPosition() }
        pill.isMovableByWindowBackground = true
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: pill, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pillMoved() }
        }
        field.delegate = self
        // Reduce Transparency switched while Glide runs: the bar follows at once.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildPillBackdrop() }
        }
        // The input box floats over every app and Space, so it must close when the user goes elsewhere.
        // One turn later: the keyboard may only be passing between windows.
        let lostKey: @Sendable (Notification) -> Void = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.inputLostKey() } }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: pill, queue: .main, using: lostKey)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main, using: lostKey)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeInput() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.pill.isVisible, !self.pillHiding else { return }
                self.pill.setFrame(self.pillFrame(for: self.model.mode, text: self.model.text), display: true)
            }
        }
    }

    /// Swaps the bar's glass, blur or solid fill, keeping its content and frame.
    private func rebuildPillBackdrop() {
        let (root, host) = makeBackdrop()
        host.setFrameSize(pillHost.bounds.size)
        for view in pillHost.subviews { host.addSubview(view) }
        pill.contentView = root
        pillHost = host
        round(root, radius: pill.frame.height / 2)
        // Moving the field to a new parent took the cursor out of it.
        if typingInField { focusField() }
    }

    /// Pill content: SwiftUI visuals with the AppKit input field laid over the text slot.
    static func buildPill(into glass: NSView, model: PillModel, field: NSTextField) {
        let host = DragHost(rootView: PillView(model: model))
        host.onDoubleClick = { if model.mayResetPosition() { model.onResetPosition?() } }
        fill(glass, with: host)
        field.font = .systemFont(ofSize: 14)
        field.textColor = NSColor.white.withAlphaComponent(0.92)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.lineBreakMode = .byTruncatingTail
        field.isHidden = true
        field.frame = NSRect(x: PillModel.textX, y: (PillModel.height - 22) / 2, width: PillModel.width - PillModel.textX - 20, height: 22)
        field.autoresizingMask = [.width]
        glass.addSubview(field)
    }

    private func setPlaceholder(_ text: String) {
        field.placeholderAttributedString = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.white.withAlphaComponent(0.62),
        ])
    }

    /// Where the bar sits when the user has not moved it.
    private func homeFrame(size: NSSize, on screen: NSScreen) -> NSRect {
        let area = screen.visibleFrame
        let y = Prefs.barAtBottom ? area.minY + 14 : topEdge(of: screen) - size.height - 8
        return NSRect(x: (area.midX - size.width / 2).rounded(), y: y, width: size.width, height: size.height)
    }

    private func pillFrame(for mode: PillMode, text: String) -> NSRect {
        let size = PillModel.size(for: mode, text: text, locked: model.dictationLocked)
        // A bar the user is about to look at opens where they are, not on the display the last one was left on.
        let opening = (mode == .input && model.mode != .input) || (model.mode == .resting && mode != .resting)
        let screen = (pill.isVisible && !opening ? pill.screen : nil) ?? activeScreen()
        let area = screen.visibleFrame
        var frame = homeFrame(size: size, on: screen)
        if Date() < draggingUntil {
            // The user has hold of the bar: it grows and shrinks around where it is.
            frame.origin = NSPoint(x: pill.frame.midX - size.width / 2, y: pill.frame.minY)
        } else {
            let moved = Prefs.barOffset
            frame.origin.x += moved.dx
            frame.origin.y += moved.dy
        }
        // Never off the screen, however it was left (a display may have been unplugged).
        frame.origin.x = min(max(frame.origin.x, area.minX + 4), max(area.minX + 4, area.maxX - size.width - 4))
        frame.origin.y = min(max(frame.origin.y, area.minY + 4), max(area.minY + 4, topEdge(of: screen) - size.height - 4))
        return frame
    }

    private func pillMoved() {
        // Only a hand on the mouse counts; the bar's own animations also move the window.
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return }
        draggingUntil = Date().addingTimeInterval(0.6)
        savePositionTimer?.invalidate()
        savePositionTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.savePosition() }
        }
    }

    private func savePosition() {
        guard pill.isVisible, let screen = pill.screen else { return }
        let home = homeFrame(size: pill.frame.size, on: screen)
        Prefs.barOffset = (pill.frame.midX - home.midX, pill.frame.minY - home.minY)
        draggingUntil = .distantPast
    }

    /// Back to the standard place, with a short glide.
    func resetPosition() {
        Prefs.barOffset = (0, 0)
        draggingUntil = .distantPast
        guard pill.isVisible, !pillHiding else { return }
        let target = pillFrame(for: model.mode, text: model.text)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Look.reduceMotion ? 0 : 0.35
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 1.1, 0.4, 1)
            pill.animator().setFrame(target, display: true)
        }
    }

    private func present(_ mode: PillMode, text: String = "", input: Bool = false) {
        // Never take the field away from someone who is typing in it.
        if !input, typingInField { return }
        // First: an ending it runs may start a flash, whose timer this state then replaces.
        cancelDone(by: mode)
        flashTimer?.invalidate()
        answerFlash = nil
        generation += 1
        pillHiding = false
        let wasShown = pill.isVisible && pill.alphaValue > 0
        let wasTyping = typingInField
        let target = pillFrame(for: mode, text: text)
        let changesDisplay = pill.screen.map { !$0.frame.intersects(target) } ?? false
        model.fadeStep = PillMotion.fadesStep(mode: mode, confirmOpen: confirmPanel != nil, reduceMotion: Look.reduceMotion)
        model.mode = mode
        model.text = text
        if let words = mode.spoken { announce(words) }
        if mode != .dictating {
            model.busy = false
            model.dictationLocked = false
        }
        if !(mode == .dictating && model.done) { model.done = false }
        model.running = true
        field.isHidden = !input
        pill.wantsKey = input
        pill.ignoresMouseEvents = passThrough
        if !input, pill.isKeyWindow {
            // Give the keyboard back to the app underneath before anything is typed.
            pill.orderOut(nil)
        }
        round(pill.contentView, radius: target.height / 2)
        if pill.isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Look.reduceMotion || changesDisplay ? 0 : 0.3
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 1.1, 0.4, 1)
                pill.animator().setFrame(target, display: true)
                pill.animator().alphaValue = 1
            }
        } else if wasShown {
            pill.setFrame(target, display: true)
            pill.alphaValue = 1
            pill.orderFrontRegardless()
        } else {
            fadeIn(pill, to: target, grow: true)
        }
        if input {
            if !wasTyping { pill.makeFirstResponder(field) }
            focusField()
        }
    }

    /// Gives the box the keyboard. The cursor stays where it is: making the field first responder again would
    /// select what is typed, and the next key would replace it.
    private func focusField() {
        pill.makeKey()
        if field.currentEditor() == nil { pill.makeFirstResponder(field) }
        (field.currentEditor() as? NSTextView)?.insertionPointColor = Theme.current.light
    }

    private func showResting() { present(.resting) }

    private func announce(_ text: String) {
        if let words = announcer.next(text) { StateAnnouncer.post(words) }
    }

    /// Fades the pill away, or back to the resting capsule in hands-free mode.
    private func dismissPill() {
        if typingInField { return }
        flashTimer?.invalidate()
        answerFlash = nil
        cancelDone()
        announcer.reset()
        if handsFree || model.offCapsule { showResting(); return }
        guard pill.isVisible, !pillHiding else { return }
        generation += 1
        pillHiding = true
        pill.ignoresMouseEvents = true
        let mine = generation
        VoiceLog.add("clicks: bar fading out, ignores clicks until it is gone")
        fadeOut(pill, shrink: true) { [weak self] in
            guard let self, self.generation == mine else { return }
            VoiceLog.add("clicks: bar gone")
            self.pill.orderOut(nil)
            self.pillHiding = false
            self.model.running = false
        }
    }

    func showInput() {
        openInput(changing: false)
    }

    private var inputPrompt: String {
        changing ? "What should change?" : isWorking ? "Add or change something" : "What should Glide do?"
    }

    private func openInput(changing change: Bool) {
        if !typingInField {
            field.stringValue = change ? "" : draft
            inputOpenedAt = Date()
            changing = change
        }
        setPlaceholder(inputPrompt)
        present(.input, input: true)
        watchOutsideClicks()
    }

    func toggleInput(working: Bool) {
        guard typingInField else { return showInput() }
        isWorking = working
        closeInput()
    }

    /// The input box is open. It may have lost the keyboard; `inputLostKey` then closes it.
    var typingInField: Bool { model.mode == .input && pill.isVisible && !pillHiding }

    /// Closes the input box and keeps what was typed for next time. Safe to call at any time.
    func closeInput() {
        guard typingInField else { return }
        // An empty "Change…" box leaves the older draft alone.
        if !changing || !field.stringValue.isEmpty { draft = field.stringValue }
        endInput()
    }

    /// The box goes, and the bar it covered comes back.
    private func endInput() {
        changing = false
        leaveInput()
        if isPaused || isWorking { restore(working: true) } else if handsFree || model.offCapsule { showResting() }
    }

    static let openingGrace: TimeInterval = 0.5

    /// A box without the keyboard would float over everything and not hear Esc.
    func inputLostKey(now: Date = Date()) {
        guard typingInField, !pill.isKeyWindow else { return }
        guard now.timeIntervalSince(inputOpenedAt) < Self.openingGrace else { return closeInput() }
        // The menu that opened the box hands the keyboard to the app in front as it closes: take it back, then look again.
        focusField()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.openingGrace) { [weak self] in
            MainActor.assumeIsolated { self?.inputLostKey() }
        }
    }

    private func watchOutsideClicks() {
        // In a test the user's own clicks must not reach the box under test.
        guard clickMonitors.isEmpty, !pill.headless else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            // Glide's own clicks while it works are not the user leaving the box.
            guard event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
            MainActor.assumeIsolated {
                // A click on an input method's list of candidates belongs to the word being typed.
                guard let self, (self.field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
                self.closeInput()
            }
        }) { clickMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window !== self.pill else { return }
                self.closeInput()
            }
            return event
        }) { clickMonitors.append(local) }
    }

    /// The user is holding the key to talk, so an open input box makes way.
    func showListening(_ text: String, arming: Bool = false) {
        closeInput()
        model.arming = arming
        present(.listening, text: text)
    }

    /// Voice typing: a small capsule with live bars, and a spinner while the words are being turned into text.
    /// `locked`: recording goes on with the key up, so the capsule shows Finish and Discard.
    func showDictating(_ label: String = "", busy: Bool = false, locked: Bool = false, arming: Bool = false) {
        model.arming = arming
        model.busy = busy
        model.done = false
        model.dictationLocked = locked && !busy
        present(.dictating, text: label)
    }

    /// The text has landed: a check mark for a moment, then the capsule shrinks away.
    func dictationDone(working: Bool) {
        model.busy = true
        model.dictationLocked = false
        present(.dictating)
        model.done = true
        flashTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.done = false
                self.restore(working: working)
            }
        }
    }

    func showPaused(_ text: String) {
        isWorking = true
        isPaused = true
        pausedText = text
        present(.paused, text: text)
    }

    func showWorking(_ text: String) {
        isWorking = true
        lastStep = text
        if isPaused {
            if model.mode != .paused || !pill.isVisible { restore(working: true) }
            return
        }
        present(.working, text: text)
    }

    func resumeWorking(_ text: String) {
        isPaused = false
        lastStep = text
        present(.working, text: text)
    }

    /// The sentence Glide is saying, with Skip and Stop. Never over a task, typing, listening or voice typing.
    func showSpeaking(_ text: String) {
        guard !isWorking, !isPaused else { return }
        if pill.isVisible, !pillHiding, [.input, .listening, .dictating].contains(model.mode) { return }
        present(.speaking, text: text)
    }

    func endSpeaking() {
        guard model.mode == .speaking, pill.isVisible, !pillHiding else { return }
        dismissPill()
    }

    func restore(working: Bool) {
        guard working else { return hide() }
        // A held task must always show its Resume and Stop.
        if isPaused { return present(.paused, text: pausedText) }
        present(.working, text: waitingShown ? Self.waitingText : PillModel.workingText(after: lastStep))
    }

    /// A message has had its time: the bar goes back to the task, or away when there is none.
    func messageEnded() {
        if isPaused || isWorking { restore(working: true) } else { dismissPill() }
    }

    func hide() {
        isWorking = false
        lastStep = ""
        isPaused = false
        dismissPill()
    }

    func flash(_ text: String, seconds: Double) {
        let action = settingsAction(for: text)
        // The bar is busy with the user's own typing; the message goes to a card instead.
        if typingInField { return showCard(text, action: action) }
        // Too long for one line of the widest bar, or with a button: a card shows all of it.
        if action != nil || !PillModel.flashFits(text) {
            messageEnded()
            return showCard(text, action: action)
        }
        present(.flash, text: text)
        announce(text)
        scheduleFlashEnd(after: seconds, held: 0)
    }

    /// Opens the page of Settings that a message sends the user to.
    func settingsAction(for text: String) -> CardAction? {
        guard let onOpenSettings, let page = CardAction.settingsPage(in: text) else { return nil }
        return CardAction(title: "Open Settings") { onOpenSettings(page) }
    }

    private func scheduleFlashEnd(after seconds: TimeInterval, held: TimeInterval) {
        flashTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let inside = self.pill.isVisible && !self.pillHiding && self.pill.frame.contains(NSEvent.mouseLocation)
                guard let more = PillModel.flashHold(mode: self.model.mode, pointerInside: inside, held: held) else { return self.messageEnded() }
                self.scheduleFlashEnd(after: more, held: held + more)
            }
        }
    }

    /// A message that can land just as a task ends: it goes under the answer instead of hiding it.
    func notice(_ text: String, seconds: Double) {
        if doneMoment.pending, let ending = doneEnding {
            cancelDone()
            return ending(text)
        }
        if let answer = answerFlash, model.mode == .flash, pill.isVisible, !pillHiding {
            return flash(DoneMoment.withNotice(answer, text), seconds: seconds)
        }
        flash(text, seconds: seconds)
    }

    func beginTask() {
        isPaused = false
        shownThisTask = false
        lastStep = ""
        closeCard()
        clearMarks()
        endHandOver(.noAnswer)
    }

    func clearMarks() {
        markTimer?.invalidate()
        for (window, _) in marks {
            fadeOut(window) { window.orderOut(nil) }
        }
        marks = []
    }

    /// A box drawn again on nearly the same spot is a correction of the first one, not a second highlight.
    private static func sameSpot(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = a.intersection(b)
        guard !overlap.isNull else { return false }
        let shared = overlap.width * overlap.height
        return shared > 0.5 * (a.width * a.height + b.width * b.height - shared)
    }

    private func cancelDone(by mode: PillMode? = nil) {
        doneTimer?.invalidate()
        doneTimer = nil
        let ending = doneEnding
        doneEnding = nil
        if model.finishing { model.finishing = false }
        if doneMoment.cancel(by: mode) { ending?(nil) }
    }

    /// Draws the check on the spinner, then runs the bar's usual ending. A newer state cancels it.
    private func playDone(then ending: @escaping (_ notice: String?) -> Void) {
        doneTimer?.invalidate()
        let mine = doneMoment.begin()
        doneEnding = ending
        model.finishing = true
        doneTimer = Timer.scheduledTimer(withTimeInterval: PillMotion.doneDuration(reduceMotion: Look.reduceMotion), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.doneMoment.complete(mine) else { return }
                self.doneTimer = nil
                self.doneEnding = nil
                self.model.finishing = false
                ending(nil)
            }
        }
    }

    /// `cancelled`: the user stopped the task, so there is nothing to celebrate.
    func finishTask(_ text: String, cancelled: Bool = false) {
        let wasPaused = isPaused
        isWorking = false
        isPaused = false
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ends = { [self] (notice: String?) in showEnding(text, notice: notice) }
        if DoneMoment.eligible(mode: model.mode, shown: pill.isVisible && !pillHiding, paused: wasPaused, confirmOpen: confirmPanel != nil,
                               cancelled: cancelled, isQuestion: text.endsInQuestion, showsContent: !text.isEmpty) {
            playDone(then: ends)
        } else {
            ends(nil)
        }
    }

    private func showEnding(_ text: String, notice: String? = nil) {
        let shown = DoneMoment.withNotice(text, notice)
        if shown.isEmpty {
            hide()
            announce("Glide is done")
        } else if text.endsInQuestion || (!shownThisTask && shown.count > 70) {
            // A question stays up as a card: a four-second flash is gone before it can be answered.
            hide()
            showCard(shown, persistent: text.endsInQuestion)
        } else {
            flash(shown, seconds: 4)
            answerFlash = shown
        }
    }

    func setPassThrough(_ on: Bool) {
        if on != passThrough { VoiceLog.add("clicks: Glide's windows \(on ? "ignore clicks while Glide acts" : "take clicks again")") }
        passThrough = on
        pill.ignoresMouseEvents = on
        card?.ignoresMouseEvents = on
    }

    /// Leaves input with the keyboard handed back at once; the next state comes from the caller.
    private func leaveInput() {
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
        field.isHidden = true
        pill.orderOut(nil)
        model.running = false
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = field.stringValue
            if changing {
                // Nothing to change, or a "yes" to "What should change?": the card stays, and only its own button approves.
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || ConfirmReply(text) == .yes {
                    endInput()
                    return true
                }
            } else {
                draft = ""
            }
            endInput()
            onSubmit?(text)
            return true
        case #selector(NSResponder.moveUp(_:)):
            // While a Japanese or Chinese word is being picked, the arrows belong to the list of candidates.
            guard !textView.hasMarkedText(), let text = recall.older(than: field.stringValue, in: earlierRequests) else { return false }
            fillField(text)
            return true
        case #selector(NSResponder.moveDown(_:)):
            guard !textView.hasMarkedText(), let text = recall.newer(than: field.stringValue) else { return false }
            fillField(text)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            closeInput()
            return true
        default:
            return false
        }
    }

    private func fillField(_ text: String) {
        field.stringValue = text
        field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    // MARK: Presenter

    func show(_ text: String) async {
        shownThisTask = true
        showCard(text)
    }

    static func cardContent(_ text: String, action: CardAction? = nil, onCopy: @escaping () -> Void = {}, onClose: @escaping () -> Void) -> (NSView, NSSize) {
        let full = measure(CardView.bodyText(text), width: CardView.textWidth)
        let below = action == nil ? 0 : CardView.actionGap + DS.Size.control
        // Small screens: the card plus its margins and the bar must still fit.
        let textHeight = max(DS.Size.smallControl, min(full, 520, activeScreen().visibleFrame.height - 32 - 74 - below))
        let size = NSSize(width: CardView.width, height: textHeight + 32 + below)
        let view = ClickHost(rootView: CardView(text: text, textHeight: min(full, textHeight), overflows: full > textHeight, onClose: onClose, onCopy: onCopy,
                                                action: action))
        return (view, size)
    }

    /// `action`: a button under the text, which also closes the card.
    func showCard(_ text: String, persistent: Bool = false, action: CardAction? = nil) {
        cardTimer?.invalidate()
        card?.orderOut(nil)
        let (panel, glass) = makePanel(radius: DS.Radius.panel)
        let copied = { [weak self] in
            guard let self, !persistent else { return }
            self.cardTimer?.invalidate()
            self.scheduleCardDismiss(after: 4)
        }
        let closing = action.map { action in
            CardAction(title: action.title) { [weak self] in
                self?.closeCard()
                action.run()
            }
        }
        let (content, size) = Self.cardContent(text, action: closing, onCopy: copied) { [weak self] in self?.closeCard() }
        let screen = activeScreen()
        let area = screen.visibleFrame
        let y = Prefs.barAtBottom ? area.minY + 62 : topEdge(of: screen) - size.height - 12
        panel.setFrame(NSRect(x: area.maxX - size.width - 16, y: y, width: size.width, height: size.height), display: false)
        fill(glass, with: content)
        panel.ignoresMouseEvents = passThrough
        fadeIn(panel, to: panel.frame)
        card = panel
        announce(String(text.prefix(200)))
        if !persistent { scheduleCardDismiss(after: max(10, Double(text.count) / 9)) }
    }

    private func scheduleCardDismiss(after seconds: Double) {
        cardTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let card = self.card else { return }
                if card.frame.contains(NSEvent.mouseLocation) {
                    self.scheduleCardDismiss(after: 4)
                } else {
                    self.closeCard()
                }
            }
        }
    }

    func closeCard() {
        cardTimer?.invalidate()
        guard let panel = card else { return }
        card = nil
        fadeOut(panel) { panel.orderOut(nil) }
    }

    /// Where a highlight's window and label go, in screen coordinates. The label sits under the box, above it when
    /// under would be off the screen, and inside its top when neither fits; it never runs off a side.
    nonisolated static func markLayout(box: NSRect, labelWidth: CGFloat?, on screen: NSRect) -> (window: NSRect, label: NSRect?) {
        guard let labelWidth else { return (box, nil) }
        let width = min(labelWidth, max(box.width, 240) - 4, screen.width - 8)
        let x = max(screen.minX + 4, min(box.minX + 4, screen.maxX - width - 4))
        let y: CGFloat
        if box.minY - 32 >= screen.minY {
            y = box.minY - 28
        } else if box.maxY + 32 <= screen.maxY {
            y = box.maxY + 6
        } else {
            y = min(box.maxY, screen.maxY) - 32
        }
        let label = NSRect(x: x, y: y, width: width, height: 22)
        return (box.union(label), label)
    }

    func highlight(x: Double, y: Double, width: Double, height: Double, label text: String) async {
        await highlight(x: x, y: y, width: width, height: height, label: text, seconds: 6)
    }

    func highlight(x: Double, y: Double, width: Double, height: Double, label text: String, seconds: Double) async {
        shownThisTask = true
        guard let target = desktop.screenRect(x: x, y: y, width: width, height: height) else { return }
        markTimer?.invalidate()
        marks.removeAll { mark in
            guard Self.sameSpot(mark.target, target) else { return false }
            mark.window.orderOut(nil)
            return true
        }
        guard let window = ring(around: target, label: text) else { return }
        marks.append((window, target))
        markTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.clearMarks() }
        }
    }

    func clearHighlight() async { clearMarks() }

    /// Shows a ring around `target` (global points, top-left origin). Whoever asks for it takes it away again.
    private func ring(around target: CGRect, label text: String) -> NSWindow? {
        guard let primary = NSScreen.screens.first else { return nil }
        let box = NSRect(x: target.minX, y: primary.frame.height - target.maxY, width: target.width, height: target.height).insetBy(dx: -6, dy: -6)
        let tag = NSTextField(labelWithString: "   \(text)   ")
        tag.font = .systemFont(ofSize: 12, weight: .semibold)
        tag.textColor = .white
        tag.lineBreakMode = .byTruncatingTail
        tag.sizeToFit()
        let screen = (NSScreen.screens.first { $0.frame.contains(NSPoint(x: box.midX, y: box.midY)) } ?? primary).frame
        let (frame, label) = Self.markLayout(box: box, labelWidth: text.isEmpty ? nil : tag.frame.width, on: screen)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .statusBar
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let ring = NSView(frame: box.offsetBy(dx: -frame.minX, dy: -frame.minY).insetBy(dx: 4, dy: 4))
        ring.wantsLayer = true
        // Deep border with a light glow, so a white theme still shows on a light page.
        ring.layer?.borderColor = Theme.current.deep.cgColor
        ring.layer?.borderWidth = 2.5
        ring.layer?.cornerRadius = 10
        ring.layer?.cornerCurve = .continuous
        ring.layer?.shadowColor = Theme.current.light.cgColor
        ring.layer?.shadowOpacity = 0.7
        ring.layer?.shadowRadius = 6
        ring.layer?.shadowOffset = .zero
        view.addSubview(ring)
        if let label {
            // A text field draws from the top of its frame, so it is centred inside the pill at its own height.
            let pill = NSView(frame: label.offsetBy(dx: -frame.minX, dy: -frame.minY))
            pill.wantsLayer = true
            pill.layer?.backgroundColor = Theme.current.deep.cgColor
            pill.layer?.cornerRadius = 11
            pill.layer?.cornerCurve = .continuous
            tag.frame = NSRect(x: 0, y: (pill.frame.height - tag.frame.height) / 2, width: pill.frame.width, height: tag.frame.height)
            pill.addSubview(tag)
            view.addSubview(pill)
        }
        window.contentView = view
        if !pill.headless { fadeIn(window, to: frame) }
        return window
    }

    /// `change`: what the "Change…" button does; without it the card has no such button.
    static func confirmContent(_ summary: String, countdown: ConfirmCountdownModel = ConfirmCountdownModel(), reading: ConfirmReading? = nil,
                               target: AnyObject, allow: Selector, deny: Selector, change: Selector? = nil) -> (NSView, NSSize) {
        let reading = reading ?? ConfirmReading()
        let width = ConfirmBody.width, buttonHeight = ConfirmBody.buttonHeight
        let parts = ConfirmBody.parts(summary)
        let above = parts.command == nil ? 0
            : measure(ConfirmBody.summaryText(parts.heading), width: ConfirmBody.textWidth) + ConfirmBody.boxGap + 2 * ConfirmBody.boxPadding
        let full = parts.command.map { measure(ConfirmBody.commandText($0), width: ConfirmBody.textWidth - 2 * ConfirmBody.boxPadding) }
            ?? measure(ConfirmBody.summaryText(summary), width: ConfirmBody.textWidth)
        let textHeight = min(full, max(100, 300 - above))
        let overflows = full > textHeight
        let note = ConfirmBody.hasNote(overflows: overflows) ? ConfirmBody.noteHeight : 0
        let size = NSSize(width: width, height: max(above + textHeight + 5, 30) + 18 + 18 + note + buttonHeight + 16)
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        reading.begin(overflows: overflows)
        fill(root, with: ClickHost(rootView: ConfirmBody(summary: summary, textHeight: textHeight, overflows: overflows, countdown: countdown, reading: reading)))
        let allowButton = GlideButton(title: "Do it", hint: Prefs.confirmYesKey.glyph, keyName: Prefs.confirmYesKey.label, primary: true, target: target, action: allow)
        allowButton.frame = NSRect(x: width - 16 - 112, y: 16, width: 112, height: buttonHeight)
        allowButton.isEnabled = reading.seenEnd
        reading.onSeen = { [weak allowButton] in allowButton?.isEnabled = true }
        let denyButton = GlideButton(title: "Not now", hint: Prefs.confirmNoKey.glyph, keyName: Prefs.confirmNoKey.label, primary: false, target: target, action: deny)
        denyButton.frame = NSRect(x: width - 16 - 112 - 8 - 112, y: 16, width: 112, height: buttonHeight)
        if let change {
            let changeButton = GlideButton(title: "Change…", primary: false, target: target, action: change)
            changeButton.frame = NSRect(x: 16, y: 16, width: 92, height: buttonHeight)
            root.addSubview(changeButton)
        }
        root.addSubview(denyButton)
        root.addSubview(allowButton)
        return (root, size)
    }

    /// One screen further down a question that is longer than its card. AppKit's own scroll view is moved, because the
    /// card never has the keyboard.
    @discardableResult
    static func readOn(in card: NSView?) -> Bool {
        func find(in view: NSView?) -> NSScrollView? {
            guard let view else { return nil }
            return view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first
        }
        guard let scroll = find(in: card), let text = scroll.documentView else { return false }
        let clip = scroll.contentView
        let furthest = max(0, text.frame.height - clip.bounds.height)
        let down = clip.bounds.height - 40
        let y = text.isFlipped ? min(furthest, clip.bounds.minY + down) : max(0, clip.bounds.minY - down)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
        return true
    }

    func confirm(_ summary: String) async -> ConfirmAnswer { await confirm(summary, canChange: true) }

    /// `canChange`: false for a card whose words the user wrote, such as a saved task's own command.
    func confirm(_ summary: String, canChange: Bool) async -> ConfirmAnswer {
        let about = SafetyGate.askingAbout
        answer(.noAnswer)
        let card = ConfirmCard()
        // A tool call that is given up on must not leave a live "Do it" behind.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                confirmation = c
                question = summary
                let (panel, glass) = makePanel(radius: DS.Radius.panel)
                panel.headless = pill.headless
                countdown = ConfirmCountdown(now: Date())
                countdownModel.show(countdown)
                reading = ConfirmReading()
                let (content, size) = Self.confirmContent(summary, countdown: countdownModel, reading: reading, target: self,
                                                          allow: #selector(allowPressed(_:)), deny: #selector(denyPressed),
                                                          change: canChange ? #selector(changePressed) : nil)
                let screen = (pill.isVisible ? pill.screen : nil) ?? activeScreen()
                let asked = about.flatMap { Self.askedBox($0, screens: NSScreen.screens.map(\.frame)) }
                if let about, asked != nil { askRing = ring(around: about, label: "") }
                let frame = Self.clear(of: asked, frame: questionFrame(size, on: screen), in: screen.visibleFrame)
                panel.setFrame(frame, display: false)
                fill(glass, with: content)
                fadeIn(panel, to: frame)
                confirmShownAt = ProcessInfo.processInfo.systemUptime
                confirmPanel = panel
                card.panel = panel
                confirmKeys.start(yes: Prefs.confirmYesKey, no: Prefs.confirmNoKey, watching: !pill.headless,
                                  fullyShown: { [weak panel] in panel.map(Self.fullyShown) ?? false },
                                  // The keys belong to the box while the user types a change.
                                  suspended: { [weak self] in self?.changing == true },
                                  mayApprove: { [weak self] in self?.reading.mayApprove() == true },
                                  onUnread: { [weak panel] in Self.readOn(in: panel?.contentView) },
                                  onAnswer: { [weak self, weak panel] value in
                                      // A late answer must not land on a newer card.
                                      guard let self, let panel, self.confirmPanel === panel else { return }
                                      self.answer(value ? .yes : .no)
                                  })
                if !pill.headless { NSSound(named: "Glass")?.play() }
                let yes = Prefs.confirmYesKey.label
                // The whole question: what is left out could be the part that matters. The same one asked again is said again.
                announcer.reset()
                announce("Glide needs your answer. \(summary) "
                    + (reading.seenEnd ? "Press \(yes) to do it" : "Press \(yes) to read on, and again at the end to do it") + ", or \(Prefs.confirmNoKey.label) for not now.")
                if pill.isVisible, !pillHiding, model.mode == .working {
                    model.fadeStep = false
                    model.text = Self.waitingText
                    waitingShown = true
                }
                confirmTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self, weak panel] _ in
                    MainActor.assumeIsolated {
                        guard let self, let panel, self.confirmPanel === panel else { return }
                        self.countdownTick(panel)
                    }
                }
                if Task.isCancelled { answer(.noAnswer) }
            }
        } onCancel: {
            // The hop to the main actor is late: by then a newer card may be showing, and its answer is not this one's to give.
            Task { @MainActor [weak self] in
                guard let self, ConfirmCard.owns(current: self.confirmPanel, card: card.panel) else { return }
                self.answer(.noAnswer)
            }
        }
    }

    /// Beside the bar wherever it is: below it when it is in the upper half of the screen, above it otherwise.
    private func questionFrame(_ size: NSSize, on screen: NSScreen) -> NSRect {
        let area = screen.visibleFrame
        let bar = pill.isVisible ? pill.frame : pillFrame(for: .working, text: "")
        let below = bar.midY > area.midY
        let y = below ? bar.minY - size.height - 10 : bar.maxY + 10
        let x = min(max(bar.midX - size.width / 2, area.minX + 8), max(area.minX + 8, area.maxX - size.width - 8))
        return NSRect(x: x, y: min(max(y, area.minY + 8), max(area.minY + 8, area.maxY - size.height - 8)), width: size.width, height: size.height)
    }

    /// What a question is about (global points, top-left origin) in screen coordinates. Nil when it is on no screen, or
    /// so large that a ring around it would point at nothing.
    nonisolated static func askedBox(_ target: CGRect, screens: [NSRect]) -> NSRect? {
        guard let primary = screens.first, target.width > 0, target.height > 0 else { return nil }
        let box = NSRect(x: target.minX, y: primary.height - target.maxY, width: target.width, height: target.height)
        guard let screen = screens.first(where: { $0.contains(NSPoint(x: box.midX, y: box.midY)) }) else { return nil }
        return box.width * box.height < screen.width * screen.height * 0.6 ? box : nil
    }

    /// `frame` moved so that it does not cover `box`, when there is room for that in `area`.
    nonisolated static func clear(of box: NSRect?, frame: NSRect, in area: NSRect) -> NSRect {
        guard let box = box?.insetBy(dx: -14, dy: -14), box.intersects(frame) else { return frame }
        return [frame.offsetBy(dx: 0, dy: box.minY - frame.maxY), frame.offsetBy(dx: 0, dy: box.maxY - frame.minY),
                frame.offsetBy(dx: box.minX - frame.maxX, dy: 0), frame.offsetBy(dx: box.maxX - frame.minX, dy: 0)]
            .first(where: area.contains) ?? frame
    }

    func cancelConfirm() {
        endHandOver(.noAnswer)
        answer(.replaced)
    }

    var confirming: Bool { confirmation != nil }

    /// What the open card asks.
    private(set) var question = ""

    /// The open card is on another display than the pointer, so the user may not see it.
    var asksElsewhere: Bool {
        guard let screen = (confirmPanel ?? handOverPanel)?.screen else { return false }
        return !NSMouseInRect(NSEvent.mouseLocation, screen.frame, false)
    }

    // MARK: A step only the user can do

    nonisolated var canHandOver: Bool { true }

    var handingOver: Bool { handedOver != nil }

    /// The text the card is about, in its own size: at most a few lines, so nothing scrolls.
    static func handOverContent(_ what: String, target: AnyObject, done: Selector, stop: Selector) -> (NSView, NSSize) {
        let body = HandOverBody(what: what)
        let height = measure(body, width: ConfirmBody.width) + ConfirmBody.buttonHeight + 16 + 16
        let size = NSSize(width: ConfirmBody.width, height: height)
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        fill(root, with: ClickHost(rootView: body.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).glideChrome(radius: DS.Radius.panel)))
        let doneButton = GlideButton(title: "Done", primary: true, target: target, action: done)
        doneButton.frame = NSRect(x: size.width - 16 - 112, y: 16, width: 112, height: ConfirmBody.buttonHeight)
        let stopButton = GlideButton(title: "Stop", primary: false, target: target, action: stop)
        stopButton.frame = NSRect(x: size.width - 16 - 112 - 8 - 112, y: 16, width: 112, height: ConfirmBody.buttonHeight)
        root.addSubview(stopButton)
        root.addSubview(doneButton)
        return (root, size)
    }

    /// Has no answer keys, and a spoken yes does not reach it: the user is typing somewhere else while it is open.
    func handOver(_ what: String, seconds: Double) async -> HandOver {
        endHandOver(.noAnswer)
        let card = ConfirmCard()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                handedOver = c
                let (panel, glass) = makePanel(radius: DS.Radius.panel)
                panel.headless = pill.headless
                let (content, size) = Self.handOverContent(what, target: self, done: #selector(handOverDone), stop: #selector(handOverStopped))
                let frame = questionFrame(size, on: (pill.isVisible ? pill.screen : nil) ?? activeScreen())
                panel.setFrame(frame, display: false)
                fill(glass, with: content)
                fadeIn(panel, to: frame)
                handOverPanel = panel
                card.panel = panel
                if !pill.headless { NSSound(named: "Glass")?.play() }
                announce("Your turn. \(what)")
                handOverTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.endHandOver(.noAnswer) }
                }
                if Task.isCancelled { endHandOver(.noAnswer) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, ConfirmCard.owns(current: self.handOverPanel, card: card.panel) else { return }
                self.endHandOver(.noAnswer)
            }
        }
    }

    private func endHandOver(_ value: HandOver) {
        handOverTimer?.invalidate()
        handOverTimer = nil
        if let panel = handOverPanel {
            panel.ignoresMouseEvents = true
            fadeOut(panel) { panel.orderOut(nil) }
        }
        handOverPanel = nil
        handedOver?.resume(returning: value)
        handedOver = nil
    }

    /// Never a click Glide posted itself.
    private static var clickedByGlide: Bool { NSApp?.currentEvent?.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) }

    @objc func handOverDone() {
        if !Self.clickedByGlide { endHandOver(.done) }
    }

    @objc func handOverStopped() {
        guard !Self.clickedByGlide, handingOver else { return }
        endHandOver(.stopped)
        onStop?()
    }

    /// Time is up: the step is refused as it is by "no", so a question nobody answered is never taken as a yes.
    private func countdownTick(_ panel: NSWindow) {
        // Someone typing what to change is answering. A box that was only left open does not hold the card.
        if changing, CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) < ConfirmCountdown.idleAfter {
            countdown = ConfirmCountdown(now: Date())
            return countdownModel.show(countdown)
        }
        let pointer = NSEvent.mouseLocation
        let expired = countdown.tick(now: Date(), pointerInside: panel.frame.contains(pointer), pointer: pointer)
        countdownModel.show(countdown)
        guard expired else { return }
        answer(.noAnswer)
        flash("Not done. You did not answer.", seconds: 4)
    }

    /// A yes said or typed. `since`: when the user began to say it. Words begun before the card settled were meant
    /// for something else.
    func answerYes(since: TimeInterval) -> Bool {
        guard let confirmPanel, Self.mayApprove(shownAt: confirmShownAt, pressedAt: since, fullyShown: Self.fullyShown(confirmPanel)) else { return false }
        answer(.yes)
        return true
    }

    func answer(_ value: ConfirmAnswer) {
        // A spoken or typed yes also waits until the whole question has been on screen.
        if value == .yes, confirming, !reading.seenEnd {
            return flash("Scroll to the end of the question first", seconds: 4)
        }
        if changing {
            // The card is gone but the box is still open: what is typed is an ordinary message now.
            changing = false
            setPlaceholder(inputPrompt)
        }
        confirmTimer?.invalidate()
        confirmTimer = nil
        if waitingShown {
            waitingShown = false
            if model.text == Self.waitingText { model.text = PillModel.workingText(after: lastStep) }
        }
        confirmKeys.stop()
        if let panel = confirmPanel {
            panel.ignoresMouseEvents = true
            fadeOut(panel) { panel.orderOut(nil) }
        }
        confirmPanel = nil
        if let ring = askRing { fadeOut(ring) { ring.orderOut(nil) } }
        askRing = nil
        confirmation?.resume(returning: value)
        confirmation = nil
    }

    private static func fullyShown(_ panel: NSWindow) -> Bool { panel.isVisible && panel.alphaValue > 0.99 }

    /// `pressedAt`: when the mouse button went down, or now for a press without a mouse, such as VoiceOver's. A click
    /// that was already on its way when the card appeared was meant for something else.
    nonisolated static func mayApprove(shownAt: TimeInterval, pressedAt: TimeInterval, fullyShown: Bool) -> Bool {
        fullyShown && pressedAt - shownAt >= ConfirmKey.settleTime
    }

    @objc func allowPressed(_ sender: Any?) {
        // Only a real click approves, never one Glide posted itself.
        if Self.clickedByGlide { return }
        let pressedAt = (sender as? GlideButton)?.pressedAt ?? ProcessInfo.processInfo.systemUptime
        guard let confirmPanel, Self.mayApprove(shownAt: confirmShownAt, pressedAt: pressedAt, fullyShown: Self.fullyShown(confirmPanel)),
              reading.mayApprove(now: pressedAt)
        else { return }
        answer(.yes)
    }
    @objc private func denyPressed() { answer(.no) }

    /// The question stays open until the change is sent: new words close it as "new directions", which approves nothing.
    /// Closing the box without a change leaves the card to be answered.
    @objc func changePressed() {
        guard confirming else { return }
        closeInput()
        openInput(changing: true)
    }
}
