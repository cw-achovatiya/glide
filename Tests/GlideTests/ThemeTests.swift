import AppKit
import SwiftUI
import Testing
@testable import Glide

@MainActor
struct ThemeTests {
    private static let modes: [NSAppearance.Name] = [.aqua, .darkAqua]

    /// Red, green and blue as drawn in this mode, on top of `under` when the colour is see-through.
    private func rgb(_ colour: Color, _ mode: NSAppearance.Name, on under: [CGFloat] = [0, 0, 0]) -> [CGFloat] {
        var out: [CGFloat] = []
        NSAppearance(named: mode)?.performAsCurrentDrawingAppearance {
            guard let c = NSColor(colour).usingColorSpace(.sRGB) else { return }
            out = zip([c.redComponent, c.greenComponent, c.blueComponent], under).map { $0 * c.alphaComponent + $1 * (1 - c.alphaComponent) }
        }
        return out
    }

    private func contrast(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat {
        func luminance(_ c: [CGFloat]) -> CGFloat {
            zip(c, [0.2126, 0.7152, 0.0722]).map { v, weight in (v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) * weight }.reduce(0, +)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test func textReadsOnEverySurfaceInLightAndDark() {
        for mode in Self.modes {
            for surface in [DS.window, DS.card, DS.sidebar, DS.button] {
                for text in [DS.text, DS.secondary, DS.ok, DS.warn, DS.error] {
                    let found = contrast(rgb(text, mode), rgb(surface, mode))
                    #expect(found >= 4.5, "\(text) on \(surface) in \(mode.rawValue): \(found)")
                }
            }
        }
    }

    @Test func aStatusChipReadsOnItsOwnFill() {
        for mode in Self.modes {
            for surface in [DS.window, DS.card] {
                for kind in StatusChip.Kind.allCases {
                    let found = contrast(rgb(kind.colour, mode), rgb(kind.fill, mode, on: rgb(surface, mode)))
                    #expect(found >= 4.5, "\(kind) in \(mode.rawValue): \(found)")
                }
            }
        }
    }

    @Test func everyThemeReadsAsAFillAndAsAnIcon() {
        for mode in Self.modes {
            #expect(contrast([1, 1, 1], rgb(DS.errorSolid, mode)) >= 4.5)
            for theme in Theme.allCases where theme != .graphite {
                #expect(contrast([1, 1, 1], rgb(theme.fill, mode)) >= 4.5, "white on \(theme.name)")
                #expect(contrast(rgb(theme.ink, mode), rgb(DS.card, mode)) >= 3, "\(theme.name) icon in \(mode.rawValue)")
            }
        }
    }

    /// The bar and the pointer stay dark in light mode, so their colours must not follow the mode.
    @Test func theBarsColoursAreTheSameInBothModes() {
        for theme in Theme.allCases {
            #expect(rgb(Color(nsColor: theme.light), .aqua) == rgb(Color(nsColor: theme.light), .darkAqua))
            var made: [NSColor] = []
            for mode in Self.modes { NSAppearance(named: mode)?.performAsCurrentDrawingAppearance { made.append(theme.deep) } }
            #expect(made.count == 2 && made.first == made.last)
        }
    }

    @Test func theScrollBarFixTakesThePageAndNotATextBoxInsideIt() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let probe = OverlayScrollbar.Probe(frame: root.bounds)
        let page = NSScrollView(frame: root.bounds)
        let box = NSScrollView(frame: NSRect(x: 20, y: 20, width: 200, height: 60))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 900))
        content.addSubview(box)
        page.documentView = content
        for scroll in [page, box] { scroll.scrollerStyle = .legacy }
        root.addSubview(probe)
        root.addSubview(page)
        probe.apply()
        #expect(page.scrollerStyle == .overlay && page.autohidesScrollers)
        #expect(box.scrollerStyle == .legacy)
    }
}
