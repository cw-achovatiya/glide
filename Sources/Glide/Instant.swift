import CoreGraphics
import Foundation

enum InstantCommand: Equatable {
    case scroll(dy: Double)
    case key(String)
}

/// Requests simple enough to do without asking the model. Only a whole utterance matches; anything longer is a task.
enum Instant {
    private static let commands: [String: InstantCommand] = [
        "scroll down": .scroll(dy: 400), "scroll up": .scroll(dy: -400),
        "scroll down a bit": .scroll(dy: 150), "scroll up a bit": .scroll(dy: -150),
        "page down": .key("pagedown"), "page up": .key("pageup"),
        "next tab": .key("ctrl+tab"), "go to the next tab": .key("ctrl+tab"),
        "previous tab": .key("ctrl+shift+tab"), "go to the previous tab": .key("ctrl+shift+tab"),
        "new tab": .key("cmd+t"), "open a new tab": .key("cmd+t"),
        "reload the page": .key("cmd+r"), "refresh the page": .key("cmd+r"),
    ]

    static func match(_ text: String) -> InstantCommand? {
        var words = text.lowercased()
            .replacingOccurrences(of: #"^\((spoken|heard hands-free)\)"#, with: "", options: .regularExpression)
            .split { !$0.isLetter && $0 != "'" && $0 != "’" }
            .map(String.init)
        if words.first == "hey" { words.removeFirst() }
        if words.first == "glide" { words.removeFirst() }
        if words.first == "please" { words.removeFirst() }
        if words.last == "please" { words.removeLast() }
        return commands[words.joined(separator: " ")]
    }

    static func run(_ command: InstantCommand, on desktop: MacDesktop) async throws {
        try await desktop.followPointer()
        // Taking a frame is also what makes the app in front the target for keys.
        _ = try await desktop.frame()
        switch command {
        case .key(let combo):
            try await desktop.perform(.key(combo, times: 1))
        case .scroll(let dy):
            guard let unit = desktop.screenRect(x: 0, y: 0, width: 1, height: 1),
                  let mouse = CGEvent(source: nil)?.location
            else { throw GlideError("no screen frame yet") }
            guard let screen = Displays.start(await Displays.current(), pointer: mouse), screen.info.bounds.contains(mouse) else {
                throw GlideError("your pointer is on a display that is switched off for Glide")
            }
            try await desktop.perform(.scroll(x: (mouse.x - unit.minX) / unit.width, y: (mouse.y - unit.minY) / unit.height, dx: 0, dy: dy))
        }
    }
}
