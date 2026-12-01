import Foundation
import Synchronization
import StoicJSON
import StoicSettings
import Stoic
import StoicTime

public final class ConfigHistoryRecorder: Sendable {
    public struct Recorded: Sendable {
        public let change: SettingsChange<ConfigFile>
        public let source: String
        public let group: Int
        public let entries: [ConfigHistory.Entry]
    }

    private let store: ConfigStore.Store
    private let file: URL
    private let now: @Sendable () -> Date
    private let queue: DispatchQueue
    private let onRecorded: MainQueueOnly<((Recorded) -> Void)?>
    private struct Running {
        var task: Task<Void, Never>?
        var lastGroup: Int?
    }
    private let state = Mutex(Running())

    public init(store: ConfigStore.Store, file: URL = ConfigHistory.defaultFile,
                now: @escaping @Sendable () -> Date = { Moment.now.date },
                queue: DispatchQueue = .main,
                onRecorded: ((Recorded) -> Void)? = nil) {
        self.store = store
        self.file = file
        self.now = now
        self.queue = queue
        self.onRecorded = MainQueueOnly(value: onRecorded)
    }

    deinit { stop() }

    public func start() {
        stop()
        let changes = store.changes(buffering: 1024)
        let started = Task { [weak self] in
            for await change in changes {
                guard let self else { return }
                self.record(change)
            }
        }
        state.withLock { $0.task = started }
    }

    public func stop() {
        let ending = state.withLock { running -> Task<Void, Never>? in
            defer { running.task = nil }
            return running.task
        }
        ending?.cancel()
    }

    func source(of change: SettingsChange<ConfigFile>) -> String {
        switch change.cause {
        case .update:
            return change.source ?? "Lodestar"
        case .reset:
            return change.source ?? "The file"
        case .reload:
            return "The file"
        }
    }

    @discardableResult
    func record(_ change: SettingsChange<ConfigFile>) -> Recorded? {
        let source = source(of: change)
        let leaves = ConfigHistory.changes(from: ConfigStore.tree(of: change.old),
                                           to: ConfigStore.tree(of: change.new))
        guard !leaves.isEmpty else { return nil }
        let at = now()
        let group = nextGroup(at: at)
        let entries = leaves.enumerated().map {
            ConfigHistory.Entry(group: group, index: $0.offset, at: at, path: $0.element.path,
                                old: $0.element.old, new: $0.element.new, source: source)
        }
        ConfigHistory.append(entries, to: file)
        let recorded = Recorded(change: change, source: source, group: group, entries: entries)
        if let handler = onRecorded.value {
            let box = MainQueueOnly(value: handler)
            queue.async { box.value(recorded) }
        }
        return recorded
    }

    private func nextGroup(at date: Date) -> Int {
        state.withLock { running in
            let last = running.lastGroup ?? ConfigHistory.read(from: file).last?.group ?? 0
            let group = max(Int(date.timeIntervalSince1970 * 1000), last + 1)
            running.lastGroup = group
            return group
        }
    }
}
