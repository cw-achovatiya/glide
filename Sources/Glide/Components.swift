import AppKit
import SwiftUI

// The shared pieces of Settings, Chat, the guide and the menu panel. Sizes and colours come from `DS` in Theme.swift.

// MARK: - Cards and rows

extension View {
    /// A solid card with a hairline edge. `DS.Radius.tile` for panels such as the chat box.
    func cardSurface(radius: CGFloat = DS.Radius.card) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(DS.card, in: shape).overlay(shape.strokeBorder(DS.stroke).allowsHitTesting(false))
    }
}

/// A titled group of rows. Any `LabeledContent` or themed `Toggle` inside lays out as a settings row.
struct SettingsCard<Content: View>: View {
    var title: String?
    var footer: String?
    let content: Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if let title {
                Text(title).font(DS.Font.heading).foregroundStyle(DS.text)
                    .padding(.horizontal, DS.Space.m)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .labeledContentStyle(SettingsRowLayout())
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface()
            if let footer {
                Text(footer).font(DS.Font.caption).foregroundStyle(DS.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DS.Space.m)
            }
        }
    }
}

/// The line between two rows of a `SettingsCard`.
struct CardDivider: View {
    var body: some View {
        Rectangle().fill(DS.stroke).frame(height: 1).padding(.leading, DS.Space.m).padding(.trailing, 1)
    }
}

struct SettingsRowLayout: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: DS.Space.l) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            configuration.content.fixedSize(horizontal: true, vertical: false)
        }
        .font(DS.Font.body)
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
        .frame(minHeight: DS.Size.row)
    }
}

/// Title, a short line under it, and an info button for the full text. Use it as the label of a `Toggle` or
/// `LabeledContent`. A cut-off line shows in full as a tooltip.
struct SettingsLabel: View {
    let title: String
    var detail: String?
    var more: String?
    var icon: String?
    var detailLines = 1
    @Environment(\.spokenLabel) private var spoken

    init(_ title: String, detail: String? = nil, more: String? = nil, icon: String? = nil, detailLines: Int = 1) {
        self.title = title
        self.detail = detail
        self.more = more
        self.icon = icon
        self.detailLines = detailLines
    }

    var body: some View {
        HStack(spacing: DS.Space.m) {
            if let icon {
                Image(systemName: icon).font(.system(size: 14)).foregroundStyle(DS.secondary)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                HStack(spacing: DS.Space.xs) {
                    Text(title).font(DS.Font.body).foregroundStyle(DS.text).lineLimit(1).truncationMode(.tail)
                    if let more, !spoken { InfoButton(title: title, text: more) }
                }
                if let detail {
                    Text(detail).font(DS.Font.caption).foregroundStyle(DS.secondary)
                        .lineLimit(detailLines).truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .help(detail)
                }
            }
        }
    }
}

/// A row whose control is not a switch: a picker, a button, a chip or plain text.
struct SettingsRow<Control: View>: View {
    let label: SettingsLabel
    let control: Control

    init(_ title: String, detail: String? = nil, more: String? = nil, icon: String? = nil, detailLines: Int = 1,
         @ViewBuilder control: () -> Control) {
        label = SettingsLabel(title, detail: detail, more: more, icon: icon, detailLines: detailLines)
        self.control = control()
    }

    var body: some View {
        LabeledContent { control } label: { label }
    }
}

/// Opens the full text of a setting in a popover.
struct InfoButton: View {
    let title: String
    let text: String
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: 12)).foregroundStyle(DS.secondary)
                .frame(width: 20, height: 16)
                .contentShape(Rectangle().inset(by: -DS.Space.xs))
        }
        .buttonStyle(.press)
        .help("More about this")
        .accessibilityLabel("More about \(title)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(title).font(DS.Font.heading).foregroundStyle(DS.text)
                Text(markdown(text)).font(DS.Font.label).foregroundStyle(DS.text).lineSpacing(2)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 280, alignment: .leading)
            .padding(DS.Space.l)
        }
    }
}

private struct SpokenLabelKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True where a label only names a switch for VoiceOver, so the info button inside it is left out.
    var spokenLabel: Bool {
        get { self[SpokenLabelKey.self] }
        set { self[SpokenLabelKey.self] = newValue }
    }
}

// MARK: - Status chip

/// One status, always a symbol and a word. The width is fixed, so a changing status never moves its neighbours.
struct StatusChip: View {
    enum Kind: CaseIterable {
        case ok, warn, error, neutral, busy

        var icon: String {
            switch self {
            case .ok: return "checkmark.circle.fill"
            case .warn: return "exclamationmark.triangle.fill"
            case .error: return "xmark.circle.fill"
            case .neutral, .busy: return "minus.circle"
            }
        }

        var colour: Color {
            switch self {
            case .ok: return DS.ok
            case .warn: return DS.warn
            case .error: return DS.error
            case .neutral, .busy: return DS.secondary
            }
        }

        var fill: Color {
            switch self {
            case .ok: return DS.okFill
            case .warn: return DS.warnFill
            case .error: return DS.errorFill
            case .neutral, .busy: return DS.hover
            }
        }
    }

    let kind: Kind
    let text: String
    var width: CGFloat

    init(_ kind: Kind, _ text: String, width: CGFloat = 120) {
        self.kind = kind
        self.text = text
        self.width = width
    }

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            Group {
                if kind == .busy {
                    ProgressView().controlSize(.mini).scaleEffect(0.8)
                } else {
                    Image(systemName: kind.icon).font(.system(size: 10, weight: .medium))
                }
            }
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
            Text(text).font(DS.Font.caption.weight(.medium)).lineLimit(1).truncationMode(.tail)
        }
        .foregroundStyle(kind.colour)
        .padding(.horizontal, DS.Space.s)
        .frame(width: width, height: 20)
        .background(kind.fill, in: Capsule())
        .help(text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

// MARK: - Buttons

/// 28 pt high, 22 with `.controlSize(.small)`. A destructive button turns red.
struct GlideButtonStyle: ButtonStyle {
    let primary: Bool
    var minWidth: CGFloat = 72

    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration, primary: primary, minWidth: minWidth)
    }

    private struct Look: View {
        let configuration: ButtonStyleConfiguration
        let primary: Bool
        let minWidth: CGFloat
        @AppStorage(Theme.key) private var theme = Theme.standard
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var size
        @Environment(\.busyButton) private var busy
        @Environment(\.colorScheme) private var scheme
        @StateObject private var hover = HoverState()

        private var small: Bool { size == .small || size == .mini }
        private var destructive: Bool { configuration.role == .destructive }
        /// Every primary fill is dark, except graphite's in dark mode.
        private var spinner: ColorScheme? {
            guard primary else { return nil }
            return theme.accent == nil && !destructive && scheme == .dark ? .light : .dark
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
            configuration.label
                .environment(\.spinnerScheme, spinner)
                .font(small ? DS.Font.caption.weight(.medium) : DS.Font.label.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(primary ? (destructive ? .white : theme.onInk) : destructive ? DS.error : DS.text)
                .padding(.horizontal, small ? DS.Space.s : DS.Space.m)
                .frame(minWidth: small ? 0 : minWidth)
                .frame(height: small ? DS.Size.smallControl : DS.Size.control)
                .background {
                    shape.fill(primary ? (destructive ? DS.errorSolid : theme.fill) : DS.button)
                    if enabled, hover.on { shape.fill(primary ? Color.white.opacity(0.10) : DS.hover) }
                }
                .overlay { if !primary { shape.strokeBorder(DS.controlStroke) } }
                .opacity(enabled || busy ? 1 : 0.45)
                .contentShape([.interaction, .focusEffect], shape)
                .pressFeedback(configuration.isPressed)
                .onHover { hover.on = $0 }
        }
    }
}

extension ButtonStyle where Self == GlideButtonStyle {
    /// The one main action of a screen or card.
    static var glidePrimary: GlideButtonStyle { GlideButtonStyle(primary: true) }
    static var glideSecondary: GlideButtonStyle { GlideButtonStyle(primary: false) }
    static func glidePrimary(minWidth: CGFloat) -> GlideButtonStyle { GlideButtonStyle(primary: true, minWidth: minWidth) }
    static func glideSecondary(minWidth: CGFloat) -> GlideButtonStyle { GlideButtonStyle(primary: false, minWidth: minWidth) }
}

/// A button that shows a spinner in place of its text, at the same size and switched off, while its action runs.
struct BusyButton: View {
    let title: String
    let busy: Bool
    let action: () -> Void

    init(_ title: String, busy: Bool, action: @escaping () -> Void) {
        self.title = title
        self.busy = busy
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .opacity(busy ? 0 : 1)
                .overlay { if busy { Spinner() } }
                .accessibilityLabel(busy ? "\(title), working" : title)
        }
        .environment(\.busyButton, busy)
        .disabled(busy)
    }

    private struct Spinner: View {
        @Environment(\.colorScheme) private var scheme
        @Environment(\.spinnerScheme) private var onFill

        var body: some View {
            ProgressView().controlSize(.small).scaleEffect(0.8).environment(\.colorScheme, onFill ?? scheme)
        }
    }
}

private struct SpinnerSchemeKey: EnvironmentKey { static let defaultValue: ColorScheme? = nil }

private struct BusyButtonKey: EnvironmentKey { static let defaultValue = false }

private extension EnvironmentValues {
    /// Keeps the spinner of a switched-off `BusyButton` from fading with it.
    var busyButton: Bool {
        get { self[BusyButtonKey.self] }
        set { self[BusyButtonKey.self] = newValue }
    }

    /// The system spinner is grey for light or dark, so on a coloured fill it must be told which one reads.
    var spinnerScheme: ColorScheme? {
        get { self[SpinnerSchemeKey.self] }
        set { self[SpinnerSchemeKey.self] = newValue }
    }
}

// MARK: - Sidebar

struct SidebarItem: View {
    let title: String
    let icon: String
    let selected: Bool
    let action: () -> Void
    @AppStorage(Theme.key) private var theme = Theme.standard
    @StateObject private var hover = HoverState()

    init(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.selected = selected
        self.action = action
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: icon).font(.system(size: 13))
                    .foregroundStyle(selected ? theme.ink : DS.secondary)
                    .frame(width: 22, height: 20)
                Text(title).font(DS.Font.body.weight(selected ? .medium : .regular)).foregroundStyle(DS.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.s)
            .frame(height: DS.Size.sidebarRow)
            .background(selected ? DS.selected : hover.on ? DS.hover : .clear, in: shape)
            .contentShape([.interaction, .focusEffect], shape)
        }
        .buttonStyle(.plain)
        .onHover { hover.on = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The only see-through surface: the system sidebar material, or a solid colour under Reduce Transparency.
struct SidebarBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        Group { if solid { DS.sidebar } else { Material() } }.ignoresSafeArea()
    }

    private struct Material: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .sidebar
            view.blendingMode = .behindWindow
            view.state = .followsWindowActiveState
            return view
        }

        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}

// MARK: - Scroll bar

extension View {
    /// Thin scroll bar that floats over the content and hides itself, even when the Mac always shows scroll bars.
    /// Put it straight on the `Form` or `ScrollView`, before any `.id` that rebuilds it.
    func overlayScrollbar() -> some View { background(OverlayScrollbar().accessibilityHidden(true)) }
}

struct OverlayScrollbar: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ probe: Probe, context: Context) { probe.applySoon() }

    /// Sits behind the scroll view with the same frame, which is how it finds the right one.
    final class Probe: NSView {
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observer.map(NotificationCenter.default.removeObserver)
            observer = nil
            guard window != nil else { return }
            observer = NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applySoon() }
            }
            applySoon()
        }

        deinit { observer.map(NotificationCenter.default.removeObserver) }

        override func layout() {
            super.layout()
            applySoon()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Next turn of the main queue: SwiftUI may still be adding the scroll view, and AppKit resets it on a style change.
        func applySoon() { DispatchQueue.main.async { [weak self] in self?.apply() } }

        func apply() {
            guard let scroll = target() else { return }
            if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
            if !scroll.autohidesScrollers { scroll.autohidesScrollers = true }
        }

        private func target() -> NSScrollView? {
            guard bounds.width > 0, bounds.height > 0 else { return nil }
            var root = superview
            while let here = root {
                if let found = scrollView(in: here) { return found }
                root = here.superview
            }
            return nil
        }

        /// Breadth first, so a text box inside the page is never taken for the page.
        private func scrollView(in root: NSView) -> NSScrollView? {
            let mine = convert(bounds, to: nil)
            var level = root.subviews
            while !level.isEmpty {
                for case let scroll as NSScrollView in level {
                    let shared = scroll.convert(scroll.bounds, to: nil).intersection(mine)
                    if !shared.isNull, shared.width * shared.height > mine.width * mine.height * 0.8 { return scroll }
                }
                level = level.flatMap(\.subviews)
            }
            return nil
        }
    }
}
