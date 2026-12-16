/// Work started on a guess of what is coming, used only if the guess turns out right.
@MainActor
final class Ahead<Key: Equatable, Value: Sendable> {
    private var entry: (key: Key, task: Task<Value, Never>)?

    nonisolated init() {}

    func start(_ key: Key, _ work: @escaping @MainActor () async -> Value) {
        entry = (key, Task { @MainActor in await work() })
    }

    func take(_ key: Key) -> Task<Value, Never>? {
        guard let entry, entry.key == key else { return nil }
        self.entry = nil
        return entry.task
    }
}
