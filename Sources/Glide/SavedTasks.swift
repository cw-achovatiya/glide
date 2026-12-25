import Foundation

struct SavedTask: Codable, Hashable, Identifiable {
    var name: String
    var steps: [TaskStep]
    var id: String { name.lowercased() }
    /// The words Glide is asked, for a task that asks it something.
    var request: String { steps.first { $0.kind == .ask }?.text ?? "" }

    init(name: String, steps: [TaskStep]) {
        self.name = name
        self.steps = steps
    }

    /// Why these steps cannot be saved or allowed, in words for the user. The file may hold anything.
    var problem: String? {
        guard !steps.isEmpty else { return "Give the task a name and say what Glide should do." }
        if let empty = steps.firstIndex(where: { $0.text.isEmpty }) { return "Step \(empty + 1) is empty." }
        for step in steps {
            // What runs without the model is allowed by being read, so all of it must be readable.
            if step.kind != .ask {
                guard (step.text + step.folder).unicodeScalars.count <= TaskStep.commandLimit else { return "Keep each command or thing to open under \(TaskStep.commandLimit) letters." }
                // A command may be a script; its line breaks and tabs are shown, so they are not hidden.
                let text = step.kind == .command ? step.text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ") : step.text
                guard !TypedRules.hasHiddenCharacter(text + step.folder) else { return "A command or thing to open can't have hidden characters, and only a command can span lines." }
            } else {
                guard step.text.count <= SavedTasks.requestLimit else { return "That is too long for one task. Keep it under \(SavedTasks.requestLimit) letters." }
            }
        }
        return nil
    }

    var unsigned: SavedTask {
        var task = self
        for i in task.steps.indices { task.steps[i].signature = "" }
        return task
    }

    private enum CodingKeys: String, CodingKey { case name, steps, request }

    /// Tasks saved before steps existed hold only `request`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        if let saved = try c.decodeIfPresent([TaskStep].self, forKey: .steps) {
            steps = saved
        } else {
            steps = [TaskStep(kind: .ask, text: try c.decode(String.self, forKey: .request))]
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(steps, forKey: .steps)
        // An older Glide reads only this, and would otherwise find no tasks and save over them.
        try c.encode(request, forKey: .request)
    }
}

/// Tasks the user named, to ask for again by name, by voice or from the menu. The model does its part fresh each
/// time, and it is checked exactly as if the saved words had been typed or said then.
final class SavedTasks: ObservableObject {
    /// Has no key until `unlock`, so nothing in it is trusted before then.
    static let shared = SavedTasks(url: Journal.home.appendingPathComponent("saved-tasks.json"))
    static let requestLimit = 50_000

    @Published private(set) var all: [SavedTask] = []
    private let url: URL
    private var key: TaskKey?
    /// The file was there and could not be read, so writing would destroy it.
    private var unreadable = false
    /// The tasks still in the file as they were saved before steps.
    private var oldTasks: Set<String> = []

    init(url: URL, key: TaskKey? = nil) {
        self.url = url
        load()
        unlock(key)
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([SavedTask].self, from: data),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            unreadable = true
            return
        }
        all = saved
        oldTasks = Set(zip(saved, fields).filter { $1["steps"] == nil }.map(\.0.id))
    }

    var locked: Bool { key == nil }

    /// Old tasks are trusted only when the key is brand new: later, an old-format file is one somebody else wrote.
    func unlock(_ key: TaskKey?) {
        guard let key else { return }
        self.key = key
        guard key.isNew, !oldTasks.isEmpty else { return }
        all = all.map { oldTasks.contains($0.id) ? signed($0, key) : $0 }
        write()
    }

    /// Every step is as it was when the user saved or approved it.
    func isTrusted(_ task: SavedTask) -> Bool {
        guard let key else { return false }
        return !task.steps.isEmpty && signed(task, key) == task
    }

    /// The user has read `task` and allows it. False when it changed since they were shown it, or was not saved.
    @discardableResult
    func approve(_ task: SavedTask) -> Bool {
        guard task.problem == nil, let key, let i = all.firstIndex(of: task) else { return false }
        all[i] = signed(task, key)
        guard write() else {
            all[i] = task
            return false
        }
        return true
    }

    private func signed(_ task: SavedTask, _ key: TaskKey) -> SavedTask {
        var task = task
        for i in task.steps.indices {
            task.steps[i].signature = key.signature(of: task.steps[i], task: task.id, index: i, count: task.steps.count)
        }
        return task
    }

    /// Nil when saved, otherwise why not, in words for the user.
    func save(name: String, request: String) -> String? {
        save(name: name, steps: [TaskStep(kind: .ask, text: request)])
    }

    /// `replacing` is the task being edited, which keeps its place in the list.
    func save(name: String, steps: [TaskStep], replacing original: SavedTask? = nil) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var steps = steps
        for i in steps.indices { steps[i].text = SavedTask.tidied(steps[i].text) }
        let task = SavedTask(name: name, steps: steps)
        // Signing it again while the editor is open is not a change to it.
        let index = original.flatMap { old in all.firstIndex { $0.unsigned == old.unsigned } }
        if let refusal = refusal(of: task, at: index) { return refusal }
        // The file changed under the editor: saving as a new task would keep both.
        guard original == nil || index != nil else { return "That task changed while you were editing it. Close this and open it again." }
        guard let key else { return "Glide can't reach your Keychain yet, so the task was not saved." }
        let before = all
        if let index { all[index] = signed(task, key) } else { all.append(signed(task, key)) }
        guard write() else {
            all = before
            return "Glide could not save the file. Check that your disk has free space."
        }
        return nil
    }

    /// Why `task` cannot be saved, at `index` when it replaces one; nil when it can.
    func refusal(of task: SavedTask, at index: Int? = nil) -> String? {
        guard !task.name.isEmpty else { return "Give the task a name and say what Glide should do." }
        if let problem = task.problem { return problem }
        guard task.name.count <= 40 else { return "Use a shorter name, up to 40 letters." }
        guard !TypedRules.hasHiddenCharacter(task.name) else { return "A name must be one plain line, without hidden characters." }
        guard Routines.words(of: task.name).count >= 1 else { return "Use words in the name, so you can say it." }
        guard !all.enumerated().contains(where: { $0.offset != index && Self.sameName($0.element.name, task.name) }) else { return "A saved task is already called that." }
        guard !unreadable else { return "Glide can't read the file your saved tasks are in, so it can't save. The file was left as it is. Quit Glide and open it again." }
        guard !locked else { return "Glide can't reach your Keychain yet, so the task was not saved." }
        return nil
    }

    /// Nil when removed, otherwise why not, in words for the user.
    @discardableResult
    func remove(_ task: SavedTask) -> String? {
        let before = all
        all.removeAll { $0.id == task.id }
        guard !write() else { return nil }
        // Still in the file, so it would be back after a restart: it stays in the list too.
        all = before
        return "Glide could not delete “\(task.name)”. Check that your disk has free space, then try again."
    }

    /// False when the file was not written.
    @discardableResult
    private func write() -> Bool {
        guard !unreadable, let data = try? JSONEncoder().encode(all) else { return false }
        if !oldTasks.isEmpty {
            // A spare copy of the file from before steps. Saving goes on without it: the new file keeps the words too.
            let backup = url.deletingPathExtension().appendingPathExtension("v1.json")
            if !FileManager.default.fileExists(atPath: backup.path) { try? FileManager.default.copyItem(at: url, to: backup) }
            oldTasks = []
        }
        return FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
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
