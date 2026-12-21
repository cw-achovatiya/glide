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
    static let muted = Color.white.opacity(0.56)
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

/// Dark tint over the window's blur plus a 1px inner hairline, shared by every panel.
private struct Chrome: ViewModifier {
    let radius: CGFloat
    let style: RoundedCornerStyle
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: style)
        let solid = Look.reduceTransparency
        content
            .background(shape.fill(Color(red: 0.07, green: 0.08, blue: 0.09).opacity(solid ? 0.96 : 0.28)))
            .background(shape.fill(LinearGradient(colors: [.white.opacity(solid ? 0 : 0.10), .clear], startPoint: .top, endPoint: .center)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.07)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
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
        TimelineView(.animation(paused: !running || still || done)) { context in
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
    /// Where the text (and the input field) starts inside the pill.
    static let textX: CGFloat = 64

    /// Fixed width, except a flash grows (up to 660) so a short answer is not cut off.
    static func size(for mode: PillMode, text: String = "") -> NSSize {
        if mode == .resting { return restingSize }
        if mode == .dictating {
            let label = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .medium)]).width
            return NSSize(width: text.isEmpty ? 92 : min(ceil(14 + 34 + 8 + label + 16), 360), height: dictatingHeight)
        }
        guard mode == .flash else { return NSSize(width: width, height: height) }
        let textWidth = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14.5, weight: .medium)]).width
        return NSSize(width: min(max(width, ceil(textX + textWidth + 26)), 660), height: height)
    }

    /// The bar's line when it comes back to work: the last step, and the bare word only before the first one.
    static func workingText(after lastStep: String) -> String { lastStep.isEmpty ? "Working" : lastStep }

    static func flashFits(_ text: String) -> Bool {
        let textWidth = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14.5, weight: .medium)]).width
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
                        Waveform(bars: 7, running: model.running && !model.busy && !model.done).frame(width: 34, height: 18)
                            .opacity(model.busy || model.done ? 0 : 1).scaleEffect(model.busy || model.done ? 0.6 : 1)
                        Spinner(running: model.running && model.busy && !model.done)
                            .opacity(model.busy && !model.done ? 1 : 0).scaleEffect(model.busy && !model.done ? 1 : 0.6)
                        Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Look.light)
                            .opacity(model.done ? 1 : 0).scaleEffect(model.done ? 1 : 0.5)
                    }
                    .frame(width: 34, height: 18)
                    if !model.text.isEmpty {
                        Text(model.text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Look.muted).lineLimit(1)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 14)
                .transition(.opacity)
            } else if resting {
                HStack(spacing: 8) {
                    let stop = PillModel.showsHandsFreeStop(mode: model.mode, handsFree: model.handsFree)
                    let start = PillModel.showsHandsFreeStart(mode: model.mode, handsFree: model.handsFree, offCapsule: model.offCapsule)
                    ZStack {
                        Waveform(bars: 5, running: model.running && model.handsFree).frame(width: 22, height: 14)
                            .opacity(model.handsFree ? 1 : 0)
                        HStack(spacing: 3) {
                            ForEach(0..<5, id: \.self) { _ in Capsule().fill(Look.muted).frame(width: 3, height: 3) }
                        }
                        .opacity(model.handsFree ? 0 : 0.7)
                    }
                    .frame(width: 22, height: 14)
                    Text(model.handsFree ? "Listening" : "Hands-free off").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Look.muted).lineLimit(1)
                    Spacer(minLength: 0)
                    ZStack {
                        HandsFreeStopButton { model.turnOffHandsFree() }
                            .opacity(stop ? 1 : 0)
                            .allowsHitTesting(stop)
                            .accessibilityHidden(!stop)
                        HandsFreeStartButton { model.turnOnHandsFree() }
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
                            Text(model.text)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(Look.ink)
                                .lineLimit(1)
                                .truncationMode(model.mode == .listening ? .head : .tail)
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
                            PillButton(title: "Stop", key: "esc esc", primary: true, help: "Stop the task (Esc twice, or ⌃⌥.)") { model.onStop?() }
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                    if model.mode == .paused {
                        HStack(spacing: 6) {
                            PillButton(title: "Resume", primary: true, help: "Carry on") { model.onResume?() }
                            PillButton(title: "Stop", key: "esc", primary: false, help: "Stop the task (Esc)") { model.onStop?() }
                        }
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
            Waveform(bars: 7, running: model.running).frame(width: 34, height: 22)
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
        Button(action: action) {
            (Text(title) + (key.isEmpty ? Text("") : Text("  " + key).font(.system(size: 11, weight: .medium)).foregroundColor(primary ? Color.black.opacity(0.55) : Look.muted)))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Capsule().fill(primary ? Color.white.opacity(hover.on ? 1 : 0.92) : Color.white.opacity(hover.on ? 0.22 : 0.13)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(primary ? 0 : 0.14), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.press)
        .onHover { hover.on = $0 }
        .help(help)
        .accessibilityLabel(title)
        .accessibilityHint(key.isEmpty ? help : "Or press \(key)")
    }
}

/// The round stop button on the hands-free capsule: one click turns hands-free off.
private struct HandsFreeStopButton: View {
    let action: () -> Void
    @StateObject private var hover = HoverState()
    static let label = "Turn off hands-free"

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Look.ink)
                .frame(width: 7, height: 7)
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
        .help(Self.label)
        .accessibilityLabel(Self.label)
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

/// The round play button on the switched-off capsule: one click turns hands-free back on.
private struct HandsFreeStartButton: View {
    let action: () -> Void
    @StateObject private var hover = HoverState()
    static let label = "Turn on hands-free"

    var body: some View {
        Button(action: action) {
            Image(systemName: "play.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(Look.ink)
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
        .help(Self.label)
        .accessibilityLabel(Self.label)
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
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
            Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(Color.white.opacity(hover.on ? 0.9 : 0.55))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(hover.on ? 0.14 : 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.press)
        .onHover { hover.on = $0 }
        .accessibilityLabel("Close")
    }
}

/// What the model wrote, with its bold and code marks drawn instead of printed.
func markdown(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
}

struct CardView: View {
    let text: String
    let textHeight: CGFloat
    let overflows: Bool
    let onClose: () -> Void
    static let width: CGFloat = 380
    static let textWidth: CGFloat = width - 18 - 16 - 12 - 22 - 16 - 14

    static func bodyText(_ text: String) -> some View {
        Text(markdown(text)).font(.system(size: 14)).lineSpacing(3).foregroundStyle(Look.ink)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Orb(size: 8).frame(height: 18)
            ScrollView {
                Self.bodyText(text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Room to scroll the last line clear of the fade.
                    .padding(.bottom, overflows ? 24 : 0)
            }
            // A Mac set to always show scroll bars draws a heavy track here; the fade says there is more.
            .scrollIndicators(.never)
            .frame(height: textHeight)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(overflows ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: min(24, textHeight))
                }
            }
            CloseButton(action: onClose)
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .glideChrome(radius: 18)
    }
}

struct ConfirmBody: View {
    let summary: String
    /// Capped height; a longer summary scrolls so all of it can be read before approving.
    let textHeight: CGFloat
    @ObservedObject var countdown: ConfirmCountdownModel
    static let width: CGFloat = 420
    static let textWidth: CGFloat = width - 20 - 30 - 12 - 20

    static func summaryText(_ summary: String) -> some View {
        Text(summary).font(.system(size: 14, weight: .medium)).lineSpacing(2.5).foregroundStyle(Look.ink)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Look.light)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Look.deep.opacity(0.28)))
                .overlay(Circle().strokeBorder(Look.light.opacity(0.25), lineWidth: 1))
            ScrollView {
                Self.summaryText(summary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: textHeight)
            .padding(.top, 5)
        }
        .padding(EdgeInsets(top: 18, leading: 20, bottom: 0, trailing: 20))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottomLeading) {
            if Look.reduceMotion {
                Text("Answers no in \(countdown.secondsLeft) s")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(Look.muted)
                    .padding(.leading, 20).padding(.bottom, 24)
            } else {
                GeometryReader { box in
                    Rectangle().fill(Look.light.opacity(0.4))
                        .frame(width: box.size.width * countdown.fraction, height: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .allowsHitTesting(false)
            }
        }
        .glideChrome(radius: 20)
        .accessibilityElement(children: .contain)
    }
}

/// AppKit button for the confirm card, so the approve guard can read the real click event.
/// No key equivalent: its answer key is caught globally by `ConfirmKeyCapture` instead.
final class GlideButton: NSButton {
    private let primary: Bool
    /// The answer key, drawn dimmer after the title.
    private let hint: String
    private var hovering = false { didSet { needsDisplay = true } }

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

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        if primary {
            let dim: CGFloat = isHighlighted ? 0.85 : (hovering ? 1.08 : 1)
            NSGradient(colors: [shade(Theme.current.light, dim), shade(Theme.current.deep, dim)])?.draw(in: shape, angle: -90)
            NSColor.white.withAlphaComponent(0.22).setStroke()
        } else {
            NSColor.white.withAlphaComponent(isHighlighted ? 0.16 : (hovering ? 0.13 : 0.08)).setFill()
            shape.fill()
            NSColor.white.withAlphaComponent(0.12).setStroke()
        }
        shape.lineWidth = 1
        shape.stroke()
        let color = primary ? NSColor(red: 0.02, green: 0.13, blue: 0.16, alpha: 1) : NSColor.white.withAlphaComponent(0.88)
        let label = NSMutableAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: color])
        if !hint.isEmpty {
            label.append(NSAttributedString(string: "  " + hint, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: color.withAlphaComponent(0.6)]))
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
    override var canBecomeKey: Bool { wantsKey }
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
        host.layer?.backgroundColor = NSColor(red: 0.07, green: 0.08, blue: 0.09, alpha: 0.96).cgColor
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
    NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0]
}

/// Top of the usable area: below the menu bar, and below the notch when the menu bar hides.
private func topEdge(of screen: NSScreen) -> CGFloat {
    min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
}

@MainActor
private func fadeIn(_ panel: NSWindow, to frame: NSRect, grow: Bool = false) {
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
    /// While paused, steps from the agent must not replace the Resume bar.
    private(set) var isPaused = false
    /// Hands-free listening: when nothing else shows, a small "Listening" capsule rests at the bottom.
    var onTurnOffHandsFree: (() -> Void)? {
        didSet { model.onTurnOffHandsFree = { [weak self] in self?.onTurnOffHandsFree?() } }
    }
    var onTurnOnHandsFree: (() -> Void)? {
        didSet { model.onTurnOnHandsFree = { [weak self] in self?.onTurnOnHandsFree?() } }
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

    /// The assistant itself went off: the switched-off capsule has nothing left to start.
    func dropOffCapsule() {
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
    private let model = PillModel()
    private let field = NSTextField()
    private var card: KeyPanel?
    private var cardTimer: Timer?
    private var marks: [(window: NSWindow, target: CGRect)] = []
    private var markTimer: Timer?
    private var confirmPanel: KeyPanel?
    private let confirmKeys = ConfirmKeyCapture()
    private var confirmation: CheckedContinuation<Bool, Never>?
    private var confirmTimer: Timer?
    private var waitingShown = false
    private static let waitingText = "Waiting for your answer"
    private var countdown = ConfirmCountdown(now: Date())
    private let countdownModel = ConfirmCountdownModel()
    private var announcer = StateAnnouncer()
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
    /// Text left in the bar when it was closed with Esc; kept until it is sent.
    private var draft = ""
    private var passThrough = false
    /// Bumped on every show or hide, so a stale fade-out never hides a newer state.
    private var generation = 0
    private var pillHiding = false

    init(desktop: MacDesktop) {
        self.desktop = desktop
        let (panel, glass) = makePanel(radius: PillModel.height / 2)
        pill = panel
        pillHost = glass
        super.init()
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
    }

    /// Swaps the bar's glass, blur or solid fill, keeping its content and frame.
    private func rebuildPillBackdrop() {
        let (root, host) = makeBackdrop()
        host.setFrameSize(pillHost.bounds.size)
        for view in pillHost.subviews { host.addSubview(view) }
        pill.contentView = root
        pillHost = host
        round(root, radius: pill.frame.height / 2)
    }

    /// Pill content: SwiftUI visuals with the AppKit input field laid over the text slot.
    static func buildPill(into glass: NSView, model: PillModel, field: NSTextField) {
        let host = DragHost(rootView: PillView(model: model))
        host.onDoubleClick = { if model.mayResetPosition() { model.onResetPosition?() } }
        fill(glass, with: host)
        field.font = .systemFont(ofSize: 15)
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
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.white.withAlphaComponent(0.38),
        ])
    }

    /// Where the bar sits when the user has not moved it.
    private func homeFrame(size: NSSize, on screen: NSScreen) -> NSRect {
        let area = screen.visibleFrame
        let y = Prefs.barAtBottom ? area.minY + 14 : topEdge(of: screen) - size.height - 8
        return NSRect(x: (area.midX - size.width / 2).rounded(), y: y, width: size.width, height: size.height)
    }

    private func pillFrame(for mode: PillMode, text: String) -> NSRect {
        let size = PillModel.size(for: mode, text: text)
        let screen = (pill.isVisible ? pill.screen : nil) ?? activeScreen()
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
        frame.origin.y = min(max(frame.origin.y, area.minY + 4), max(area.minY + 4, area.maxY - size.height - 4))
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
        let target = pillFrame(for: mode, text: text)
        model.fadeStep = PillMotion.fadesStep(mode: mode, confirmOpen: confirmPanel != nil, reduceMotion: Look.reduceMotion)
        model.mode = mode
        model.text = text
        if let words = mode.spoken { announce(words) }
        if mode != .dictating { model.busy = false }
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
                ctx.duration = Look.reduceMotion ? 0 : 0.3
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
            pill.makeKey()
            pill.makeFirstResponder(field)
            (field.currentEditor() as? NSTextView)?.insertionPointColor = Theme.current.light
        }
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
        field.stringValue = draft
        setPlaceholder(isWorking ? "Add or change something" : "What should Glide do?")
        present(.input, input: true)
    }

    func toggleInput(working: Bool) {
        if pill.isVisible, !pillHiding, !field.isHidden { restore(working: working) } else { showInput() }
    }

    /// The user is writing in Glide's own input field.
    var typingInField: Bool { model.mode == .input && pill.isVisible && !pillHiding }

    func showListening(_ text: String) {
        present(.listening, text: text)
    }

    /// Voice typing: a small capsule with live bars, and a spinner while the words are being turned into text.
    func showDictating(_ label: String = "", busy: Bool = false) {
        model.busy = busy
        model.done = false
        present(.dictating, text: label)
    }

    /// The text has landed: a check mark for a moment, then the capsule shrinks away.
    func dictationDone(working: Bool) {
        model.busy = true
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
        present(.paused, text: text)
    }

    func showWorking(_ text: String) {
        isWorking = true
        if isPaused { return }
        guard field.isHidden || !pill.isVisible || !pill.isKeyWindow else { return }
        lastStep = text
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
        if isPaused { return }
        if working {
            present(.working, text: PillModel.workingText(after: lastStep))
        } else {
            hide()
        }
    }

    func hide() {
        isWorking = false
        lastStep = ""
        isPaused = false
        dismissPill()
    }

    func flash(_ text: String, seconds: Double) {
        // The bar is busy with the user's own typing; the message goes to a card instead.
        if typingInField { return showCard(text) }
        // Too long for one line of the widest bar: a card shows all of it.
        if !PillModel.flashFits(text) {
            dismissPill()
            return showCard(text)
        }
        present(.flash, text: text)
        announce(text)
        flashTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissPill() }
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
    }

    private func clearMarks() {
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
        isWorking = false
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ends = { [self] (notice: String?) in showEnding(text, notice: notice) }
        if DoneMoment.eligible(mode: model.mode, shown: pill.isVisible && !pillHiding, paused: isPaused, confirmOpen: confirmPanel != nil,
                               cancelled: cancelled, isQuestion: text.hasSuffix("?"), showsContent: !text.isEmpty) {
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
        } else if text.hasSuffix("?") || (!shownThisTask && shown.count > 70) {
            // A question stays up as a card: a four-second flash is gone before it can be answered.
            hide()
            showCard(shown, persistent: text.hasSuffix("?"))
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
        field.isHidden = true
        pill.orderOut(nil)
        model.running = false
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = field.stringValue
            draft = ""
            leaveInput()
            onSubmit?(text)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            draft = field.stringValue
            leaveInput()
            if isWorking { restore(working: true) } else if handsFree || model.offCapsule { showResting() }
            return true
        default:
            return false
        }
    }

    // MARK: Presenter

    func show(_ text: String) async {
        shownThisTask = true
        showCard(text)
    }

    static func cardContent(_ text: String, onClose: @escaping () -> Void) -> (NSView, NSSize) {
        let full = measure(CardView.bodyText(text), width: CardView.textWidth)
        // Small screens: the card plus its margins and the bar must still fit.
        let textHeight = min(full, 520, activeScreen().visibleFrame.height - 32 - 74)
        let size = NSSize(width: CardView.width, height: max(textHeight, 22) + 32)
        let view = ClickHost(rootView: CardView(text: text, textHeight: textHeight, overflows: full > textHeight, onClose: onClose))
        return (view, size)
    }

    func showCard(_ text: String, persistent: Bool = false) {
        cardTimer?.invalidate()
        card?.orderOut(nil)
        let (panel, glass) = makePanel(radius: 18)
        let (content, size) = Self.cardContent(text) { [weak self] in self?.closeCard() }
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

    private func closeCard() {
        cardTimer?.invalidate()
        guard let panel = card else { return }
        card = nil
        fadeOut(panel) { panel.orderOut(nil) }
    }

    func highlight(x: Double, y: Double, width: Double, height: Double, label text: String) async {
        shownThisTask = true
        guard let target = desktop.screenRect(x: x, y: y, width: width, height: height),
              let primary = NSScreen.screens.first
        else { return }
        markTimer?.invalidate()
        marks.removeAll { mark in
            guard Self.sameSpot(mark.target, target) else { return false }
            mark.window.orderOut(nil)
            return true
        }
        let box = NSRect(x: target.minX, y: primary.frame.height - target.maxY, width: target.width, height: target.height).insetBy(dx: -6, dy: -6)
        let labelHeight: CGFloat = text.isEmpty ? 0 : 32
        // The label sits under the box, or above it when under would be off the bottom of the screen.
        let screenBottom = (NSScreen.screens.first { $0.frame.intersects(box) } ?? primary).frame.minY
        let labelAbove = box.minY - labelHeight < screenBottom
        let frame = NSRect(x: box.minX, y: labelAbove ? box.minY : box.minY - labelHeight, width: max(box.width, 240), height: box.height + labelHeight)
        let ringY: CGFloat = labelAbove ? 0 : labelHeight
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .statusBar
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let ring = NSView(frame: NSRect(x: 0, y: ringY, width: box.width, height: box.height).insetBy(dx: 4, dy: 4))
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
        if !text.isEmpty {
            let tag = NSTextField(labelWithString: "   \(text)   ")
            tag.font = .systemFont(ofSize: 12, weight: .semibold)
            tag.textColor = .white
            tag.lineBreakMode = .byTruncatingTail
            tag.sizeToFit()
            // A text field draws from the top of its frame, so it is centred inside the pill at its own height.
            let pill = NSView(frame: NSRect(x: 4, y: labelAbove ? box.height + 6 : 4, width: min(tag.frame.width, frame.width - 4), height: 22))
            pill.wantsLayer = true
            pill.layer?.backgroundColor = Theme.current.deep.cgColor
            pill.layer?.cornerRadius = 11
            pill.layer?.cornerCurve = .continuous
            tag.frame = NSRect(x: 0, y: (pill.frame.height - tag.frame.height) / 2, width: pill.frame.width, height: tag.frame.height)
            pill.addSubview(tag)
            view.addSubview(pill)
        }
        window.contentView = view
        fadeIn(window, to: frame)
        marks.append((window, target))
        markTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.clearMarks() }
        }
    }

    static func confirmContent(_ summary: String, countdown: ConfirmCountdownModel = ConfirmCountdownModel(), target: AnyObject, allow: Selector, deny: Selector) -> (NSView, NSSize) {
        let width = ConfirmBody.width
        let textHeight = min(measure(ConfirmBody.summaryText(summary), width: ConfirmBody.textWidth), 300)
        let size = NSSize(width: width, height: max(textHeight + 5, 30) + 18 + 18 + 32 + 16)
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        fill(root, with: ClickHost(rootView: ConfirmBody(summary: summary, textHeight: textHeight, countdown: countdown)))
        let allowButton = GlideButton(title: "Do it", hint: Prefs.confirmYesKey.glyph, keyName: Prefs.confirmYesKey.label, primary: true, target: target, action: allow)
        allowButton.frame = NSRect(x: width - 16 - 112, y: 16, width: 112, height: 32)
        let denyButton = GlideButton(title: "Not now", hint: Prefs.confirmNoKey.glyph, keyName: Prefs.confirmNoKey.label, primary: false, target: target, action: deny)
        denyButton.frame = NSRect(x: width - 16 - 112 - 8 - 112, y: 16, width: 112, height: 32)
        root.addSubview(denyButton)
        root.addSubview(allowButton)
        return (root, size)
    }

    func confirm(_ summary: String) async -> Bool {
        cancelConfirm()
        let card = ConfirmCard()
        // A tool call that is given up on must not leave a live "Do it" behind.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                confirmation = c
                let (panel, glass) = makePanel(radius: 20)
                countdown = ConfirmCountdown(now: Date())
                countdownModel.show(countdown)
                let (content, size) = Self.confirmContent(summary, countdown: countdownModel, target: self, allow: #selector(allowPressed), deny: #selector(denyPressed))
                let screen = activeScreen()
                let area = screen.visibleFrame
                // Beside the bar wherever it is: below it when it is in the upper half of the screen, above it otherwise.
                let bar = pill.isVisible ? pill.frame : pillFrame(for: .working, text: "")
                let below = bar.midY > area.midY
                let y = below ? bar.minY - size.height - 10 : bar.maxY + 10
                let x = min(max(bar.midX - size.width / 2, area.minX + 8), max(area.minX + 8, area.maxX - size.width - 8))
                let frame = NSRect(x: x, y: min(max(y, area.minY + 8), max(area.minY + 8, area.maxY - size.height - 8)), width: size.width, height: size.height)
                panel.setFrame(frame, display: false)
                fill(glass, with: content)
                fadeIn(panel, to: frame)
                confirmPanel = panel
                card.panel = panel
                confirmKeys.start(yes: Prefs.confirmYesKey, no: Prefs.confirmNoKey,
                                  fullyShown: { [weak panel] in panel.map { $0.isVisible && $0.alphaValue > 0.99 } ?? false },
                                  onAnswer: { [weak self, weak panel] value in
                                      // A late answer must not land on a newer card.
                                      guard let self, let panel, self.confirmPanel === panel else { return }
                                      self.answer(value)
                                  })
                NSSound(named: "Glass")?.play()
                announce("Glide needs your answer. \(String(summary.prefix(200))) Press \(Prefs.confirmYesKey.label) to do it, or \(Prefs.confirmNoKey.label) for not now.")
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
                if Task.isCancelled { answer(false) }
            }
        } onCancel: {
            // The hop to the main actor is late: by then a newer card may be showing, and its answer is not this one's to give.
            Task { @MainActor [weak self] in
                guard let self, ConfirmCard.owns(current: self.confirmPanel, card: card.panel) else { return }
                self.answer(false)
            }
        }
    }

    func cancelConfirm() { answer(false) }

    var confirming: Bool { confirmation != nil }

    /// Time is up: exactly what pressing "no" does, so a question nobody answered is never taken as a yes.
    private func countdownTick(_ panel: NSWindow) {
        let pointer = NSEvent.mouseLocation
        let expired = countdown.tick(now: Date(), pointerInside: panel.frame.contains(pointer), pointer: pointer)
        countdownModel.show(countdown)
        guard expired else { return }
        StateAnnouncer.post("Not done. You did not answer.")
        answer(false)
    }

    func answer(_ value: Bool) {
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
        confirmation?.resume(returning: value)
        confirmation = nil
    }

    @objc private func allowPressed() {
        // Only a real click approves, never one Glide posted itself.
        if NSApp.currentEvent?.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) { return }
        answer(true)
    }
    @objc private func denyPressed() { answer(false) }
}
