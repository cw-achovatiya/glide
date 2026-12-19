import Foundation

struct SavedTask: Codable, Hashable, Identifiable {
    var name: String
    var request: String
    var id: String { name.lowercased() }
}

/// Requests the user named, to ask for again by name, by voice or from the menu. Only the words are kept: the model
/// does the task fresh each time, and it is checked exactly as if the saved words had been typed or said then.
final class SavedTasks: ObservableObject {
    static let shared = SavedTasks(url: Journal.home.appendingPathComponent("saved-tasks.json"))
    static let limit = 50

    @Published private(set) var all: [SavedTask] = []
    private let url: URL

    init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([SavedTask].self, from: data) {
            all = saved
        }
    }

    /// Nil when saved, otherwise why not, in words for the user.
    func save(name: String, request: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !request.isEmpty else { return "Give the task a name and say what Glide should do." }
        guard name.count <= 40 else { return "Use a shorter name, up to 40 letters." }
        guard request.count <= 2000 else { return "That is too long for one task. Keep it under 2000 letters." }
        guard Routines.words(of: name).count >= 1 else { return "Use words in the name, so you can say it." }
        guard !all.contains(where: { Self.sameName($0.name, name) }) else { return "A saved task is already called that." }
        guard all.count < Self.limit else { return "You can keep up to \(Self.limit) saved tasks. Remove one first." }
        all.append(SavedTask(name: name, request: request))
        write()
        return nil
    }

    func remove(_ task: SavedTask) {
        all.removeAll { $0.id == task.id }
        write()
    }

    private func write() {
        guard let data = try? JSONEncoder().encode(all) else { return }
        FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    private static func sameName(_ a: String, _ b: String) -> Bool { Routines.words(of: a) == Routines.words(of: b) }

    /// The saved task a request asks for by name: the name alone, "run <name>", or "<name> chalao".
    func match(_ request: String) -> SavedTask? {
        let said = Routines.words(of: request)
        var bare = said
        if let first = bare.first, ["run", "do", "start"].contains(first) { bare.removeFirst() }
        if let last = bare.last, ["chalao", "karo", "chalu"].contains(last) { bare.removeLast() }
        for words in [said, bare] where !words.isEmpty {
            if let task = all.first(where: { Routines.words(of: $0.name) == words }) { return task }
        }
        return nil
    }

    /// What Glide runs for `task` asked for by `request`: the saved words, marked the way the request came in. The
    /// safety gate reads only these, so the name never grants anything, and hands-free still grants nothing.
    static func text(for task: SavedTask, askedAs request: String) -> String {
        let mark = ["(spoken) ", "(heard hands-free) "].first { request.hasPrefix($0) } ?? ""
        return mark + task.request
    }
}
