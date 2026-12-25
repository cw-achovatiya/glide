import SwiftUI

/// Glide's design system: every size and colour the windows share. Colours follow light and dark mode live.
/// Text and status colours read at 4.5:1 or more on every surface here and on their own chip fill (ThemeTests).
enum DS {
    enum Space {
        static let xxs: CGFloat = 2, xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12
        static let l: CGFloat = 16, xl: CGFloat = 20, xxl: CGFloat = 24, xxxl: CGFloat = 32
    }

    /// Always with the `.continuous` corner style.
    enum Radius {
        static let control: CGFloat = 6, card: CGFloat = 10, tile: CGFloat = 14, panel: CGFloat = 20
    }

    enum Size {
        static let control: CGFloat = 28, smallControl: CGFloat = 22, iconButton: CGFloat = 28
        static let row: CGFloat = 40, sidebarRow: CGFloat = 30, sidebar: CGFloat = 208
        /// Settings content stays this wide and centres in a wider window.
        static let content: CGFloat = 560
    }

    enum Font {
        static let title = SwiftUI.Font.system(size: 20, weight: .semibold)
        static let heading = SwiftUI.Font.system(size: 13, weight: .semibold)
        static let body = SwiftUI.Font.system(size: 13)
        static let label = SwiftUI.Font.system(size: 12)
        static let caption = SwiftUI.Font.system(size: 11)
        static let micro = SwiftUI.Font.system(size: 10, weight: .medium)
    }

    static let window = dynamic(hex(0xF4F4F5), hex(0x1E1E20))
    static let sidebar = dynamic(hex(0xEBEBED), hex(0x19191B))
    static let card = dynamic(hex(0xFFFFFF), hex(0x2A2A2C))
    /// Flat fill for tiles on a surface that is already a material, such as the menu panel.
    static let tile = dynamic(black(0.05), white(0.08))
    static let button = dynamic(hex(0xFFFFFF), hex(0x3A3A3D))

    static let stroke = dynamic(black(0.08), white(0.08), contrast: 0.45)
    static let controlStroke = dynamic(black(0.16), white(0.10), contrast: 0.60)
    static let hover = dynamic(black(0.04), white(0.06))
    static let selected = dynamic(black(0.08), white(0.10))

    static let text = dynamic(hex(0x1C1C1E), hex(0xF2F2F4))
    static let secondary = dynamic(hex(0x636369), hex(0xA8A8B0))
    /// Only for text that is switched off: too faint for anything the user must read.
    static let disabled = dynamic(hex(0x8A8A90), hex(0x7C7C84))

    static let ok = dynamic(hex(0x15703B), hex(0x4CD68A))
    static let warn = dynamic(hex(0x8F5300), hex(0xFFB340))
    static let error = dynamic(hex(0xC0261C), hex(0xFF857D))
    static let okFill = dynamic(hex(0x15703B, 0.08), hex(0x4CD68A, 0.12))
    static let warnFill = dynamic(hex(0x8F5300, 0.08), hex(0xFFB340, 0.12))
    static let errorFill = dynamic(hex(0xC0261C, 0.08), hex(0xFF857D, 0.12))
    /// Behind white text, in both modes.
    static let errorSolid = Color(nsColor: hex(0xC0261C))

    /// `contrast` replaces the opacity while Increase Contrast is on.
    static func dynamic(_ light: NSColor, _ dark: NSColor, contrast: CGFloat? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) {
            let match = $0.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            let colour = match == .darkAqua || match == .accessibilityHighContrastDarkAqua ? dark : light
            guard let contrast, match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua else { return colour }
            return colour.withAlphaComponent(contrast)
        })
    }

    static func hex(_ rgb: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }

    private static func black(_ alpha: CGFloat) -> NSColor { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: alpha) }
    private static func white(_ alpha: CGFloat) -> NSColor { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha) }
}

/// The colour of switches and highlights, picked in Settings > General. Graphite uses no colour at all.
enum Theme: String, CaseIterable, Identifiable {
    case graphite, indigo, blue, teal, rose, amber

    static let key = "theme"
    static let standard = Theme.blue
    /// Status colour for "on" and "worked". The same in every theme.
    static let on = DS.ok
    static let warn = DS.warn
    /// Text about something that failed.
    static let bad = DS.error

    var id: String { rawValue }
    var name: String { rawValue.capitalized }

    /// The bright colour, for dark surfaces such as the bar and the pointer.
    private var bright: NSColor? {
        switch self {
        case .graphite: return nil
        case .indigo: return NSColor(srgbRed: 0.55, green: 0.49, blue: 0.96, alpha: 1)
        case .blue: return NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1)
        case .teal: return NSColor(srgbRed: 0.07, green: 0.66, blue: 0.70, alpha: 1)
        case .rose: return NSColor(srgbRed: 0.91, green: 0.36, blue: 0.56, alpha: 1)
        case .amber: return NSColor(srgbRed: 0.93, green: 0.56, blue: 0.13, alpha: 1)
        }
    }

    /// The deeper colour that white text reads on.
    private var strong: NSColor? {
        switch self {
        case .graphite: return nil
        case .indigo: return DS.hex(0x5B4FD6)
        case .blue: return DS.hex(0x0A66D6)
        case .teal: return DS.hex(0x0A7C82)
        case .rose: return DS.hex(0xC23A6A)
        case .amber: return DS.hex(0xA85A00)
        }
    }

    /// For icons, rings and switches: deeper in light mode so it does not wash out.
    /// Nil for graphite, which draws in the system's text colour.
    var accent: Color? {
        guard let bright, let strong else { return nil }
        return DS.dynamic(strong, bright)
    }

    /// Behind text in `onInk`, in both modes.
    var fill: Color { strong.map { Color(nsColor: $0) } ?? .primary }

    /// The saved theme, for AppKit code that cannot use @AppStorage.
    static var current: Theme { UserDefaults.standard.string(forKey: key).flatMap(Theme.init(rawValue:)) ?? standard }

    /// Bright and dark ends of the theme's gradient (pointer, waveform, primary buttons). Graphite is white to grey.
    var light: NSColor { shade(white: 0.95, mix: .white, by: 0.35) }
    var deep: NSColor { shade(white: 0.40, mix: .black, by: 0.30) }

    private func shade(white: CGFloat, mix: NSColor, by fraction: CGFloat) -> NSColor {
        guard let base = bright else { return NSColor(white: white, alpha: 1) }
        return base.blended(withFraction: fraction, of: mix) ?? base
    }

    var ink: Color { accent ?? .primary }
    /// What reads on top of `fill`.
    var onInk: Color { accent == nil ? Color(nsColor: .windowBackgroundColor) : .white }
}

extension NSWindow {
    /// Plain window in the design system's background colour, so text never depends on the wallpaper.
    func makeSolid() { backgroundColor = NSColor(DS.window) }
}

/// How a pressed control answers the click, in one place so every custom button feels the same.
enum Press {
    static let scale: CGFloat = 0.96
    /// Under Reduce Motion a pressed control dims instead of shrinking.
    static let reducedOpacity = 0.8
    static let darkened = 0.9

    static func look(pressed: Bool, reduceMotion: Bool) -> (scale: CGFloat, opacity: Double) {
        guard pressed else { return (1, 1) }
        return reduceMotion ? (1, reducedOpacity) : (scale, darkened)
    }

    /// In fast and out with a small bounce; a plain short ease under Reduce Motion.
    static func animation(pressed: Bool, reduceMotion: Bool) -> Animation {
        if reduceMotion || pressed { return .easeOut(duration: 0.09) }
        return .spring(response: 0.30, dampingFraction: 0.65)
    }
}

struct PressFeedback: ViewModifier {
    let pressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let look = Press.look(pressed: pressed, reduceMotion: reduceMotion)
        content
            .scaleEffect(look.scale)
            .opacity(look.opacity)
            .animation(Press.animation(pressed: pressed, reduceMotion: reduceMotion), value: pressed)
    }
}

extension View {
    /// For a custom button style that draws its own fill: adds the shared press response on top.
    func pressFeedback(_ pressed: Bool) -> some View { modifier(PressFeedback(pressed: pressed)) }
}

/// The shared press style for custom buttons that draw their own look (circle buttons, close buttons, chips).
struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.pressFeedback(configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressScaleStyle {
    static var press: PressScaleStyle { PressScaleStyle() }
}

/// A switch in the current theme's colour.
struct ThemedSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            Track(isOn: configuration.$isOn)
                .accessibilityRepresentation {
                    Toggle(isOn: configuration.$isOn) { configuration.label.environment(\.spokenLabel, true) }.toggleStyle(.switch)
                }
        } label: {
            configuration.label
        }
    }

    private struct Track: View {
        @Binding var isOn: Bool
        @AppStorage(Theme.key) private var theme = Theme.standard
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorScheme) private var scheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let dark = scheme == .dark
            // On a white track a white knob would disappear.
            let knob = isOn && theme.accent == nil && dark ? Color(white: 0.11) : .white
            // Not a `Capsule`, whose edge is drawn with small ticks where its ends meet the straight sides.
            let shape = RoundedRectangle(cornerRadius: 11, style: .circular)
            // A button, so Tab and Space reach it like any other control.
            Button {
                withAnimation(Motion.knob(reduceMotion: reduceMotion)) { isOn.toggle() }
            } label: {
                shape
                    .fill(isOn ? theme.ink.opacity(theme.accent == nil && !dark ? 0.88 : 1) : Color.primary.opacity(dark ? 0.22 : 0.18))
                    .opacity(enabled ? 1 : 0.4)
                    // Without an edge a switched-off track disappears on a grey row.
                    .overlay(shape.strokeBorder(DS.controlStroke).opacity(enabled ? 0 : 1))
                    .frame(width: 38, height: 22)
                    .overlay {
                        // The knob is 18 pt in a 38 pt track with 2 pt of room: it moves 16 pt, so 8 pt either side of centre.
                        Circle()
                            .fill(knob)
                            .shadow(color: .black.opacity(dark ? 0 : 0.18), radius: 1, y: 0.5)
                            .frame(width: 18, height: 18)
                            .opacity(enabled ? 1 : dark ? 0.4 : 0.85)
                            .offset(x: isOn ? 8 : -8)
                    }
                    .contentShape(shape)
            }
            // Not `.plain`, which fades a switched-off control a second time.
            .buttonStyle(.press)
        }
    }
}

struct ThemePicker: View {
    @AppStorage(Theme.key) private var theme = Theme.standard

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                ForEach(Theme.allCases) { option in
                    Button {
                        theme = option
                    } label: {
                        Circle()
                            .fill(option.ink)
                            .frame(width: 20, height: 20)
                            .padding(3)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(theme == option ? 0.8 : 0), lineWidth: 1.5))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(option.name)
                    .accessibilityLabel(option.name)
                    .accessibilityAddTraits(theme == option ? .isSelected : [])
                }
            }
        } label: {
            SettingsLabel("Colour", detail: theme == .graphite ? "Black and white" : theme.name)
        }
    }
}
