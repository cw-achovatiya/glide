import Foundation

/// `Glide --eval-speech <folder>`: downloads every speech model exactly as Settings does, then runs the audio
/// files in the folder through hold-to-talk and hands-free with each one. Set GLIDE_MODELS_DIR to keep the
/// downloads out of the real models folder. Run it through /Applications/Glide.app for the speech permission.
@MainActor
func runSpeechEval(folder: URL) async -> Bool {
    let suite = UserDefaults(suiteName: "dev.glide.speech-eval")!
    suite.removePersistentDomain(forName: "dev.glide.speech-eval")
    let store = SpeechModelStore.shared
    let previous = UserDefaults.standard.string(forKey: "speechModel")
    defer { UserDefaults.standard.set(previous, forKey: "speechModel") }
    let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "wav" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard !files.isEmpty, ProcessInfo.processInfo.environment["GLIDE_MODELS_DIR"] != nil else {
        print("needs .wav files in the folder and GLIDE_MODELS_DIR set")
        return false
    }
    var ok = true
    for model in SpeechModel.listening {
        let began = Date()
        if model != .apple {
            store.install(model)
            install: while true {
                switch store.state(model) {
                case .installed: break install
                case .failed(let why):
                    print("FAIL  \(model.name): \(why)")
                    ok = false
                    break install
                default: try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
            guard store.state(model) == .installed else { continue }
        }
        store.select(model)
        await store.service.use(model)
        for _ in 0..<600 {
            if model == .apple { break }
            if await store.service.isReady { break }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        let ready = model == .apple ? true : await store.service.isReady
        print(String(format: "%@  %@ ready after %.0fs", ready ? "PASS" : "FAIL", model.name, Date().timeIntervalSince(began)))
        ok = ok && ready
        for file in files {
            var start = Date()
            do {
                let held = try await Voice().hear(file)
                print(String(format: "      hold-to-talk  %@  %5.1fs  %@", file.lastPathComponent, Date().timeIntervalSince(start), held))
            } catch {
                print("FAIL  hold-to-talk \(file.lastPathComponent): \(error.localizedDescription)")
                ok = false
            }
            start = Date()
            let listener = Listener()
            var heard: [String] = []
            listener.onUtterance = { heard.append($0) }
            do {
                try await listener.hear(file)
                print("      hands-free    \(file.lastPathComponent)         \(heard.joined(separator: " / "))")
            } catch {
                print("FAIL  hands-free \(file.lastPathComponent): \(error.localizedDescription)")
                ok = false
            }
            fflush(stdout)
        }
    }
    return ok
}
