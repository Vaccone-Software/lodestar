import Synchronization

final class ResidencyLane: Sendable {
    private let tail = Mutex<Task<Void, Never>?>(nil)

    func run(priority: TaskPriority? = nil, _ work: @escaping @Sendable () async -> Void) {
        tail.withLock { tail in
            let previous = tail
            tail = Task(priority: priority) {
                await previous?.value
                await work()
            }
        }
    }

    func settled() async {
        await tail.withLock { $0 }?.value
    }
}
