import CoreImage
import Foundation
import Testing
@testable import Glide

private final class StillDesktop: Desktop {
    var color = CIColor(red: 0.2, green: 0.3, blue: 0.4)
    var frames = 0
    func frame() async throws -> Data {
        frames += 1
        return try await capture()
    }
    func capture() async throws -> Data {
        try jpeg(CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 200)))
    }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { try await frame() }
    func perform(_ action: Action) async throws {}
    func settle() async {}
    func context() async -> String { "Frontmost app: Test" }
}

private final class Presenter0: Presenter {
    func show(_ text: String) async {}
    func highlight(x: Double, y: Double, width: Double, height: Double, label: String) async {}
    func confirm(_ summary: String) async -> ConfirmAnswer { .yes }
}

struct UnchangedFrameTests {
    private func images(_ reply: [String: Any]) -> Int {
        (reply["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "image" }.count
    }

    @Test func aSecondActOnTheSameScreenSendsNoPicture() async {
        let desktop = StillDesktop()
        let tools = Tools(desktop: desktop, presenter: Presenter0())
        let step: [String: Any] = ["actions": [["do": "wait", "seconds": 0]]]
        #expect(images(await tools.call("act", step)) == 1)
        #expect(images(await tools.call("act", step)) == 0)
        desktop.color = CIColor(red: 0.9, green: 0.9, blue: 0.1)
        #expect(images(await tools.call("act", step)) == 1)
    }

    /// A frame makes the app in front the one keys go to, which a check of Glide's own must not do.
    @Test func watchingForAChangeTakesNoFrameForTheModel() async throws {
        let desktop = StillDesktop()
        let careful = CarefulDesktop(desktop)
        try await careful.perform(.wait(0.3))
        try await careful.perform(.key("cmd+k", times: 1))
        #expect(desktop.frames == 0)
    }

    @Test func lookAlwaysSendsThePicture() async {
        let tools = Tools(desktop: StillDesktop(), presenter: Presenter0())
        let step: [String: Any] = ["actions": [["do": "wait", "seconds": 0]]]
        _ = await tools.call("act", step)
        #expect(images(await tools.call("look", [:])) == 1)
        #expect(images(await tools.call("act", step)) == 1)
    }
}
