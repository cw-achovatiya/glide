import CoreImage
import Foundation
import Testing
@testable import Glide

private final class ClickDesktop: Desktop {
    var performed = 0
    /// What a click does to the screen.
    var onClick: (ClickDesktop) -> Void = { _ in }
    /// Dark boxes on a white screen.
    var boxes: [CGRect] = []

    func frame() async throws -> Data {
        let size = CGRect(x: 0, y: 0, width: 320, height: 200)
        var image = CIImage(color: .white).cropped(to: size)
        for box in boxes {
            // Core Image counts from the bottom.
            let flipped = CGRect(x: box.minX, y: size.height - box.maxY, width: box.width, height: box.height)
            image = CIImage(color: .black).cropped(to: flipped).composited(over: image)
        }
        return try jpeg(image)
    }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { try await frame() }
    func perform(_ action: Action) async throws {
        performed += 1
        switch action {
        case .click, .drag: onClick(self)
        default: break
        }
    }
    func settle() async {}
    func context() async -> String { "" }
}

struct CarefulTests {
    private let desktop = ClickDesktop()

    private func click(_ x: Double = 100) -> Action { .click(x: x, y: 100, button: "left", count: 1, modifiers: []) }

    @Test func aClickThatDoesNothingIsRefusedTheThirdTime() async throws {
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await careful.perform(click())
        try await careful.perform(.wait(0))
        try await careful.perform(click(104))
        await #expect(throws: GlideError.self) { try await careful.perform(click()) }
        // Somewhere else is a new try, and so is the same spot after it.
        try await careful.perform(click(200))
        try await careful.perform(click())
    }

    @Test func typingAfterADeadShortcutIsRefusedOnce() async throws {
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await careful.perform(.key("cmd+l", times: 1))
        await #expect(throws: GlideError.self) { try await careful.perform(.type("glide")) }
        try await careful.perform(.type("glide"))
    }

    @Test func aSmallMoveThatWorkedIsNotRepeated() async throws {
        // A slider knob moves a few points: too little for the coarse picture.
        desktop.boxes = [CGRect(x: 100, y: 95, width: 5, height: 10)]
        desktop.onClick = { $0.boxes = [CGRect(x: 105, y: 95, width: 5, height: 10)] }
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await careful.perform(.drag(x: 102, y: 100, toX: 107, toY: 100))
        #expect(desktop.performed == 1)
    }

    @Test func aSmallDragThatMissedIsStillTriedElsewhere() async throws {
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        await #expect(throws: GlideError.self) { try await careful.perform(.drag(x: 100, y: 100, toX: 110, toY: 100)) }
        #expect(desktop.performed > 1)
    }

    @Test func aClickThatShowsSomethingCanGoOn() async throws {
        // A number in a small field goes up by one.
        desktop.onClick = { $0.boxes = [CGRect(x: 40, y: $0.performed % 2 == 0 ? 60 : 64, width: 5, height: 3)] }
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        for _ in 0..<5 { try await careful.perform(click()) }
        #expect(desktop.performed == 5)
    }

    @Test func aBlinkingCaretAndTheClockAreNotAReaction() async throws {
        desktop.onClick = { d in
            d.boxes = [CGRect(x: 250, y: 0, width: 10 * d.performed, height: 6)]
            if d.performed % 2 == 0 { d.boxes.append(CGRect(x: 48, y: 64, width: 1, height: 16)) }
        }
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await careful.perform(click())
        try await careful.perform(click())
        await #expect(throws: GlideError.self) { try await careful.perform(click()) }
    }

    @Test func theSameTextIsNotTypedAThirdTime() async throws {
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await careful.perform(.type("hello"))
        try await careful.perform(.type("hello"))
        await #expect(throws: GlideError.self) { try await careful.perform(.type("hello")) }
        try await careful.perform(.key("tab", times: 1))
        try await careful.perform(.type("hello"))
    }

    @Test func onlyWhatHappenedAtTheSpotCounts() async throws {
        let empty = try Raster(jpeg: try await desktop.frame())
        desktop.boxes = [CGRect(x: 100, y: 100, width: 60, height: 60)]
        let popup = try Raster(jpeg: try await desktop.frame())
        desktop.boxes = [CGRect(x: 100, y: 100, width: 2, height: 16)]
        let caret = try Raster(jpeg: try await desktop.frame())
        #expect(popup.changedShare(from: empty, around: CGPoint(x: 130, y: 130)) > 0.9)
        #expect(popup.changedShare(from: empty, around: CGPoint(x: 20, y: 20)) == 0)
        #expect(caret.changedShare(from: empty, around: CGPoint(x: 100, y: 108)) < 0.25)
        // Off the picture, and in its corner.
        #expect(popup.changedShare(from: empty, around: CGPoint(x: 900, y: 900)) == 0)
        #expect(popup.changedShare(from: empty, around: .zero) == 0)
    }

    @Test func stepsThatKeepDoingNothingAreNoticed() {
        var watch = RepeatWatch()
        #expect(watch.note("tab", still: true) == nil)
        #expect(watch.note("tab", still: true) == nil)
        #expect(watch.note("tab", still: true) == 3)
        #expect(watch.note("tab", still: false) == nil)
        #expect(["a", "b", "a"].allSatisfy { watch.note($0, still: true) == nil })
        #expect(watch.note("b", still: true) == 2)
        // A scroll or a wait is not a step that can fail.
        watch = RepeatWatch()
        #expect((0..<5).allSatisfy { _ in watch.note("", still: true) == nil })
    }
}
