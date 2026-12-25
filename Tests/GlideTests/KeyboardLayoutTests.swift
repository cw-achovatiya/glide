import Carbon.HIToolbox
import CoreGraphics
import Testing
@testable import Glide

struct KeyboardLayoutTests {
    /// A fake layout: what each US key position types plain, with Shift, and with ⌘ when that differs.
    static func layout(plain: [CGKeyCode: String], shifted: [CGKeyCode: String] = [:], command: [CGKeyCode: String] = [:]) -> KeyboardLayout.Layout {
        KeyboardLayout.Layout { code, modifiers in
            let shift = modifiers & UInt32(shiftKey) != 0
            if modifiers & UInt32(cmdKey) != 0, !shift, let c = command[code] { return c }
            return shift ? shifted[code] ?? plain[code]?.uppercased() : plain[code]
        }
    }

    // AZERTY: A and Q swap, the top row types & é " ... with digits on Shift, and on ⌘ alone.
    let azerty = Self.layout(plain: [0: "q", 12: "a", 13: "z", 6: "w", 18: "&", 47: ":"], shifted: [18: "1"], command: [18: "1"])

    @Test func lettersFollowTheLayout() throws {
        let (code, flags) = try Keys.parse("cmd+a", layout: azerty)
        #expect(code == 12)
        #expect(flags == .maskCommand)
        #expect(try Keys.parse("cmd+q", layout: azerty).0 == 0)
    }

    @Test func digitsUseTheCommandRowOrShift() throws {
        let command = try Keys.parse("cmd+1", layout: azerty)
        #expect(command.0 == 18)
        #expect(command.1 == .maskCommand)
        let plain = try Keys.parse("1", layout: azerty)
        #expect(plain.0 == 18)
        #expect(plain.1 == .maskShift)
    }

    @Test func namedKeysStayPhysicalAndAMissingCharacterIsNotGuessed() throws {
        #expect(try Keys.parse("cmd+return", layout: azerty).0 == 36)
        #expect(try Keys.parse("cmd+a", layout: nil).0 == 0)
        // The US position of [ types something else here.
        #expect(throws: GlideError.self) { try Keys.parse("cmd+[", layout: azerty) }
        #expect(throws: GlideError.self) { try Keys.parse("cmd+ü", layout: azerty) }
    }

    @Test func punctuationGivenByNameFollowsTheLayout() throws {
        // On Dvorak the US comma is W, and ⌘W closes the window.
        let dvorak = Self.layout(plain: [13: ",", 43: "w", 24: "]"])
        #expect(try Keys.parse("cmd+comma", layout: dvorak).0 == 13)
        #expect(try Keys.parse("cmd+comma", layout: nil).0 == 43)
        let german = Self.layout(plain: [30: "+", 29: "0"], shifted: [29: "="])
        for zoomIn in ["cmd++", "cmd+plus", "cmd+="] {
            let (code, flags) = try Keys.parse(zoomIn, layout: german)
            #expect(code == 30)
            #expect(flags == .maskCommand)
        }
        // On a US keyboard = is a key of its own, and + is the one that needs Shift.
        let us = Self.layout(plain: [24: "="], shifted: [24: "+"])
        #expect(try Keys.parse("cmd+=", layout: us) == (24, .maskCommand))
    }

    @Test func dvorakAndItsQwertyCommandVariant() throws {
        let dvorak = Self.layout(plain: [47: "v", 9: "k"])
        #expect(try Keys.parse("cmd+v", layout: dvorak).0 == 47)
        let qwertyCommand = Self.layout(plain: [47: "v", 9: "k"], command: [9: "v", 47: "."])
        #expect(try Keys.parse("cmd+v", layout: qwertyCommand).0 == 9)
        #expect(try Keys.parse("v", layout: qwertyCommand).0 == 47)
    }

    @Test func labelsNameWhatTheKeyTypes() {
        #expect(azerty.character(for: 47) == ":")
        #expect(azerty.character(for: 18) == "&")
    }
}
