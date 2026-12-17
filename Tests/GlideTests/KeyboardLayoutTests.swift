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

    @Test func namedKeysAndMissingCharactersStayPhysical() throws {
        #expect(try Keys.parse("cmd+return", layout: azerty).0 == 36)
        #expect(try Keys.parse("cmd+[", layout: azerty).0 == 33)
        #expect(try Keys.parse("cmd+a", layout: nil).0 == 0)
        #expect(throws: (any Error).self) { try Keys.parse("cmd+ü", layout: azerty) }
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
