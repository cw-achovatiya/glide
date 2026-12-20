import SwiftUI

/// The colour of switches and highlights, picked in Settings > General. Graphite uses no colour at all.
enum Theme: String, CaseIterable, Identifiable {
    case graphite, indigo, blue, teal, rose, amber

    static let key = "theme"
    static let standard = Theme.blue
    /// Status colour for "on" and "worked". The same in every theme.
    static let on = Color(red: 0.24, green: 0.78, blue: 0.48)

    var id: String { rawValue }
    var name: String { rawValue.capitalized }

    /// Nil for graphite, which draws in the system's text colour.
    var accent: Color? {
        switch self {
        case .graphite: return nil
        case .indigo: return Color(red: 0.55, green: 0.49, blue: 0.96)
        case .blue: return Color(red: 0.04, green: 0.52, blue: 1.00)
        case .teal: return Color(red: 0.07, green: 0.66, blue: 0.70)
        case .rose: return Color(red: 0.91, green: 0.36, blue: 0.56)
        case .amber: return Color(red: 0.93, green: 0.56, blue: 0.13)
        }
    }

    /// The saved theme, for AppKit code that cannot use @AppStorage.
    static var current: Theme { UserDefaults.standard.string(forKey: key).flatMap(Theme.init(rawValue:)) ?? standard }

    /// Bright and dark ends of the theme's gradient (pointer, waveform, primary buttons). Graphite is white to grey.
    var light: NSColor { shade(white: 0.95, mix: .white, by: 0.35) }
    var deep: NSColor { shade(white: 0.40, mix: .black, by: 0.30) }

    private func shade(white: CGFloat, mix: NSColor, by fraction: CGFloat) -> NSColor {
        guard let accent, let base = NSColor(accent).usingColorSpace(.sRGB) else { return NSColor(white: white, alpha: 1) }
        return base.blended(withFraction: fraction, of: mix) ?? base
    }

    var ink: Color { accent ?? .primary }
    /// What reads on top of `ink`.
    var onInk: Color { accent == nil ? Color(nsColor: .windowBackgroundColor) : .white }
}

extension NSWindow {
    /// Frosted window: a blur behind the content, or the plain window colour under Reduce Transparency.
    func makeTranslucent(_ material: NSVisualEffectView.Material) {
        guard let content = contentView else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            backgroundColor = .windowBackgroundColor
            return
        }
        isOpaque = false
        backgroundColor = .clear
        // The blur is the window's own content view and the SwiftUI view sits on it, never the other way round.
        let blur = NSVisualEffectView(frame: content.frame)
        blur.material = material
        blur.blendingMode = .behindWindow
        blur.state = .followsWindowActiveState
        contentView = blur
        content.frame = blur.bounds
        content.autoresizingMask = [.width, .height]
        blur.addSubview(content)
    }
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
                    Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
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
            let knob = isOn && theme.accent == nil && dark ? Color(white: 0.11) : !isOn && dark ? Color(white: 0.72) : .white
            // A button, so Tab and Space reach it like any other control.
            Button {
                withAnimation(Motion.knob(reduceMotion: reduceMotion)) { isOn.toggle() }
            } label: {
                Capsule()
                    .fill(isOn ? theme.ink.opacity(theme.accent == nil && !dark ? 0.88 : 1) : Color.primary.opacity(0.15))
                    .frame(width: 34, height: 20)
                    .overlay {
                        // The knob is 16 pt in a 34 pt track with 2 pt of room: it moves 14 pt, so 7 pt either side of centre.
                        Circle()
                            .fill(knob)
                            .shadow(color: .black.opacity(dark ? 0 : 0.18), radius: 1, y: 0.5)
                            .frame(width: 16, height: 16)
                            .offset(x: isOn ? 7 : -7)
                    }
                    .opacity(enabled ? 1 : 0.4)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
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
            Text("Colour")
            Text(theme == .graphite ? "Black and white" : theme.name)
        }
    }
}
