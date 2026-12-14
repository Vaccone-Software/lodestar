import Synchronization

package final class ResidencyLane: Sendable {
    private let tail = Mutex<Task<Void, Never>?>(nil)

    package init() {}

    package func run(priority: TaskPriority? = nil, _ work: @escaping @Sendable () async -> Void) {
        tail.withLock { tail in
            let previous = tail
            tail = Task(priority: priority) {
                await previous?.value
                await work()
            }
        }
    }

    package func settled() async {
        await tail.withLock { $0 }?.value
    }
}
