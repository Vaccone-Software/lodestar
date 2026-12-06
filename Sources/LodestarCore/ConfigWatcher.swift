import Foundation
import StoicJSON
import StoicSettings
import StoicStore
import Synchronization

// stoic:allow(unchecked-sendable): an immutable `let` box whose value every use site calls (or reads through) only on the main queue, inside `DispatchQueue.main.async` or a `queue` that is main in the app, so the value is never used on two threads at once
struct MainQueueOnly<T>: @unchecked Sendable {
    let value: T
}

struct WeakRef<T: AnyObject> {
    weak var object: T?
    init(_ object: T) {
        self.object = object
    }
}

public final class ConfigWatcher: Sendable {
    private let store: ConfigStore.Store
    private let debounce: Duration
    private let queue: DispatchQueue
    private let arrived: MainQueueOnly<() -> Void>
    private let ledger = ConfigApplyLedger()
    private struct Running {
        var watch: SettingsWatch?
        var tasks: [Task<Void, Never>] = []
    }

    private let state = Mutex(Running())

    public init(store: ConfigStore.Store, debounce: Duration = .milliseconds(300),
                queue: DispatchQueue = .main, arrived: @escaping () -> Void)
    {
        self.store = store
        self.debounce = debounce
        self.queue = queue
        self.arrived = MainQueueOnly(value: arrived)
    }

    deinit { stop() }

    public func start() throws(StoreError) {
        stop()
        let started = try store.watch(debounce: debounce)
        let changes = store.changes(buffering: 256)
        let problems = store.problems(buffering: 64)
        let changesTask = Task { [weak self] in
            for await change in changes {
                guard let self else { return }
                switch change.cause {
                case .reload: notify()
                case .update: ledger.ownUpdate(change)
                case .reset: break
                }
            }
        }
        let problemTask = Task { [weak self] in
            for await _ in problems {
                guard let self else { return }
                notify()
            }
        }
        state.withLock { $0 = Running(watch: started, tasks: [changesTask, problemTask]) }
    }

    public func stop() {
        let ending = state.withLock { running -> Running in
            defer { running = Running() }
            return running
        }
        ending.watch?.stop()
        for task in ending.tasks {
            task.cancel()
        }
    }

    public func didApply(_ snapshot: ConfigStore.Snapshot) {
        ledger.didApply(snapshot)
    }

    private func notify() {
        let handler = arrived
        queue.async { [self] in
            let problem = store.fileProblem
            let snapshot = ConfigStore.Snapshot(value: store.value, problem: problem)
            guard ledger.needsApply(snapshot) else { return }
            handler.value()
        }
    }
}

public extension ConfigWatcher {
    static func reloadThenApply(_ store: ConfigStore.Store?, on queue: DispatchQueue = .main,
                                apply: @escaping () -> Void)
    {
        let handler = MainQueueOnly(value: apply)
        DispatchQueue.global(qos: .userInitiated).async {
            if let store {
                Log.attempt("config-watch: could not read the file after a change") { try store.reload() }
            }
            queue.async { handler.value() }
        }
    }
}

public final class ConfigApplyLedger: Sendable {
    private let applied = Mutex<ConfigStore.Snapshot?>(nil)

    public init() {}

    public func needsApply(_ snapshot: ConfigStore.Snapshot) -> Bool {
        applied.withLock { $0 != snapshot }
    }

    public func didApply(_ snapshot: ConfigStore.Snapshot) {
        applied.withLock { $0 = snapshot }
    }

    public func ownUpdate(_ change: SettingsChange<ConfigFile>) {
        applied.withLock { applied in
            guard var current = applied, current.value == change.old else { return }
            current.value = change.new
            applied = current
        }
    }
}
