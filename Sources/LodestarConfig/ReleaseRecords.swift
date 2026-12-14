import Foundation
import LodestarCore
import Stoic
import StoicStore
import Synchronization

public final class ReleaseRecords: Sendable {
    public typealias Store = JournaledLifecycleStore<ReleaseOnThisMac, String>
    typealias Job = @Sendable (Engine) async -> Void

    public static var standardPath: String {
        Paths.data.path + "/releases"
    }

    private let engine: Engine
    private let work = Channel<Job>(capacity: 64, label: "release.records")

    public init(path: String = ReleaseRecords.standardPath,
                fileSystem: any FileSystem = PosixFileSystem(newFileMode: 0o600, newDirectoryMode: 0o700),
                lockWait: Duration = .seconds(5))
    {
        let engine = Engine(path: path, fileSystem: fileSystem, lockWait: lockWait)
        self.engine = engine
        Task(priority: .utility) { [work] in
            for await job in work {
                await job(engine)
            }
        }
    }

    deinit { work.finish() }

    public func refuses(_ tag: String) -> Bool {
        guard let id = ReleaseOnThisMac.id(for: tag) else { return false }
        return engine.refusing.withLock { $0.contains(id) }
    }

    public func settled() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if !work.trySend({ _ in continuation.resume() }) {
                continuation.resume()
            }
        }
    }

    public func offered(_ tag: String, because: String) {
        guard let id = ReleaseOnThisMac.id(for: tag) else { return }
        enqueue("offer \(id)") { store in
            if try await store.load(id) == nil {
                _ = try await store.insert(.new(in: .offered, by: .updater, because: because), as: id)
            }
            try await Engine.send(.download, to: id, by: .updater, because: "the download began", store: store)
        }
    }

    public func record(_ event: ReleaseOnThisMac.Event, of tag: String,
                       by principal: ReleaseOnThisMac.Principal = .updater, because: String)
    {
        guard let id = ReleaseOnThisMac.id(for: tag) else {
            Log.warning("update", ["record": "none", "event": event.rawValue, "why": "\"\(tag)\" is not a version"])
            return
        }
        enqueue("\(event.rawValue) \(id)") { store in
            try await Engine.send(event, to: id, by: principal, because: because, store: store)
        }
    }

    public func abandonInFlight() {
        enqueue("abandon what was in flight") { store in
            let now = await store.moment(for: .now)
            for (id, record) in await store.records() {
                let state = record.state(at: now)
                guard state == .downloading || state == .staged else { continue }
                try await Engine.send(.abandon, to: id, by: .launch,
                                      because: "the launch cleared the staging folder of the release it was \(state.rawValue)",
                                      store: store)
            }
        }
    }

    public struct Boot: Sendable, Equatable {
        public var version: String
        public var pid: Int32
        public var tombstone: String?
        public var updated: String?
        public var rolledBack: String?

        public init(version: String, pid: Int32, tombstone: String? = nil, updated: String? = nil, rolledBack: String? = nil) {
            self.version = version
            self.pid = pid
            self.tombstone = tombstone
            self.updated = updated
            self.rolledBack = rolledBack
        }
    }

    public struct BootResult: Sendable, Equatable {
        public var updated: ReleaseOnThisMac.State?
        public var rolledBack: ReleaseOnThisMac.State?
    }

    public func boot(_ boot: Boot) async -> BootResult? {
        await perform("boot") { store in await Engine.boot(boot, store: store) }
    }

    public struct Delivery: Sendable, Equatable {
        public let id: String
        public let announcement: ReleaseOnThisMac.Announcement
    }

    public func deliver(using say: @escaping @Sendable (Delivery) async -> DeliveryResult) async -> Bool {
        let done = await perform("deliver") { store in
            _ = try await store.settleDue()
            _ = try await store.deliverEffects { delivery in
                switch delivery.effect {
                case let .announce(announcement): await say(Delivery(id: delivery.id, announcement: announcement))
                }
            }
            return true
        }
        return done ?? false
    }

    public func deliver(deciding decide: @escaping @Sendable (Delivery) -> DeliveryResult,
                        onMain present: @escaping (Delivery) -> Void) async -> Bool
    {
        let box = MainQueueOnly(value: present)
        return await deliver { delivery in
            let result = decide(delivery)
            if case .delivered = result {
                DispatchQueue.main.async { box.value(delivery) }
            }
            return result
        }
    }

    public struct Row: Sendable, Equatable {
        public let id: String
        public let state: ReleaseOnThisMac.State
        public let since: Moment
        public let by: String?
        public let because: String?
    }

    public func rows() async -> [Row]? {
        await perform("read") { store in
            let now = await store.moment(for: .now)
            var rows: [Row] = []
            for (id, record) in await store.records() {
                let reading = record.read(at: now)
                let last = try await store.history(of: id).last
                let by: String? = last.map {
                    switch $0.by {
                    case .timeout: "timeout"
                    case let .principal(principal): String(describing: principal)
                    }
                }
                rows.append(Row(id: id, state: reading.state, since: reading.since, by: by, because: last?.because))
            }
            return rows
        }
    }

    public static func diagnosis(path: String = standardPath, lockWait: Duration? = nil) -> [String] {
        guard FileManager.default.fileExists(atPath: path) else { return ["releases: none recorded yet"] }
        let lockWait = lockWait ?? (Thread.isMainThread ? .zero : .seconds(1))
        let records = ReleaseRecords(path: path, lockWait: lockWait)
        let done = DispatchSemaphore(value: 0)
        let found = Mutex<[Row]?>(nil)
        Task {
            let rows = await records.rows()
            found.withLock { $0 = rows }
            done.signal()
        }
        let budget = Thread.isMainThread ? DispatchTimeInterval.milliseconds(500)
            : .seconds(Int(lockWait.components.seconds) + 2)
        guard done.wait(timeout: .now() + budget) == .success else {
            return ["releases: ⚠ the records did not answer"]
        }
        return lines(for: found.withLock { $0 })
    }

    static func lines(for rows: [Row]?) -> [String] {
        guard let rows else { return ["releases: ⚠ the records were busy or could not be opened (the log says which); the markers carry the update"] }
        guard !rows.isEmpty else { return ["releases: none recorded yet"] }
        let formatter = ISO8601DateFormatter()
        return ["releases:"] + rows.map { row in
            var line = "  \(row.id) \(row.state.rawValue) since \(formatter.string(from: row.since.date))"
            if let by = row.by {
                line += " · by \(by)"
            }
            if let because = row.because, !because.isEmpty {
                line += " · \(because)"
            }
            return line
        }
    }

    private func enqueue(_ doing: String, _ body: @escaping @Sendable (Store) async throws -> Void) {
        let accepted = work.trySend { engine in
            _ = await engine.run(doing, body)
        }
        if !accepted {
            Log.warning("update", ["records": "skipped", "doing": doing, "why": "\(work.count) pieces of work are waiting"])
        }
    }

    private func perform<T: Sendable>(_ doing: String, _ body: @escaping @Sendable (Store) async throws -> T) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let accepted = work.trySend { engine in
                await continuation.resume(returning: engine.run(doing, body))
            }
            if !accepted {
                Log.warning("update", ["records": "skipped", "doing": doing, "why": "\(work.count) pieces of work are waiting"])
                continuation.resume(returning: nil)
            }
        }
    }

    final class Engine: Sendable {
        let path: String
        let fileSystem: any FileSystem
        let lockWait: Duration
        let refusing = Mutex<Set<String>>([])

        static let retryEvery = Duration.milliseconds(100)

        init(path: String, fileSystem: any FileSystem, lockWait: Duration) {
            self.path = path
            self.fileSystem = fileSystem
            self.lockWait = lockWait
        }

        func open() async -> Store? {
            let attempts = max(1, Int(lockWait / Self.retryEvery))
            do throws(StoreError) {
                return try await retry(.fixed(Self.retryEvery).attempts(attempts), budget: .unlimited,
                                       label: "release-records.open")
                { _ throws(StoreError) in
                    try await Store.open(at: path, fileSystem: fileSystem,
                                         journalOptions: Journal.Options(crossProcessLock: true))
                }
            } catch {
                Log.warning("update", ["records": "unavailable", "path": path,
                                       "consequence": "the markers carry the update as they did before records",
                                       "error": "\(error)"])
                return nil
            }
        }

        func run<T>(_ doing: String, _ body: (Store) async throws -> T) async -> T? {
            guard let store = await open() else { return nil }
            let value = await Log.attempt("update: release records: \(doing)") { try await body(store) }
            let now = await store.moment(for: .now)
            let held = await store.records().filter { $0.record.state(at: now).holdsTheOffer }.map(\.id)
            refusing.withLock { $0 = Set(held) }
            await Log.attempt("update: could not close the release records") { try await store.close() }
            excludeFromBackup()
            return value
        }

        private func excludeFromBackup() {
            let url = URL(fileURLWithPath: path)
            let folder = url.deletingLastPathComponent()
            let name = url.lastPathComponent
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
            for file in files where file == name || file.hasPrefix(name + ".") {
                Paths.excludeFromBackup(folder.appendingPathComponent(file))
            }
        }

        enum Sent: Equatable {
            case moved
            case ignored
            case refused(String)
        }

        enum Failure: Error { case notFound(String), conflict, cancelled }

        @discardableResult
        static func send(_ event: ReleaseOnThisMac.Event, to id: String, by principal: ReleaseOnThisMac.Principal,
                         because: String, store: Store) async throws -> Sent
        {
            let sent: Sent
            do throws(LifecycleUpdateError<ReleaseOnThisMac, StoreError>) {
                _ = try await store.apply(event, to: id, by: principal, because: because)
                sent = .moved
            } catch {
                switch error {
                case .refused(.ignored): sent = .ignored
                case let .refused(.refused(_, _, reason)): sent = .refused(reason)
                case let .refused(other): throw other
                case .notFound: throw Failure.notFound(id)
                case .conflict: throw Failure.conflict
                case .cancelled: throw Failure.cancelled
                case let .storage(failure): throw failure
                }
            }
            Log.info("update", ["record": id, "event": event.rawValue, "by": "\(principal)", "answer": "\(sent)"])
            return sent
        }

        static func ensureApplying(_ id: String, store: Store) async throws {
            guard try await store.load(id) == nil else { return }
            _ = try await store.insert(
                .new(in: .applying, by: .importer, because: "applied by an earlier build; from its marker"), as: id,
            )
        }

        static func state(of id: String, store: Store) async throws -> ReleaseOnThisMac.State? {
            try await store.read(id)?.state
        }

        static func boot(_ boot: Boot, store: Store) async -> BootResult {
            var result = BootResult()
            let named = Set([boot.updated, boot.rolledBack].compactMap { $0.flatMap(ReleaseOnThisMac.id(for:)) })
            if let tombstone = boot.tombstone, let id = ReleaseOnThisMac.id(for: tombstone), !named.contains(id) {
                await Log.attempt("update: could not import the refusal tombstone as a record") {
                    guard try await store.load(id) == nil else { return }
                    _ = try await store.insert(
                        .new(in: .refused, by: .importer, because: "the refusal tombstone an earlier build left names it"), as: id,
                    )
                }
            }
            if let marker = boot.updated, let id = ReleaseOnThisMac.id(for: marker) {
                result.updated = await Log.attempt("update: could not record the updated-to marker") {
                    try await ensureApplying(id, store: store)
                    if let version = Updater.parseVersion(marker), let here = Updater.parseVersion(boot.version),
                       Updater.sameVersion(version, here)
                    {
                        try await send(.confirm, to: id, by: .successor(pid: boot.pid),
                                       because: "this build, \(boot.version), is the one the update applied", store: store)
                    } else {
                        try await send(.unchanged, to: id, by: .successor(pid: boot.pid),
                                       because: "relaunched as \(boot.version), which is not the \(marker) it applied",
                                       store: store)
                    }
                    return try await state(of: id, store: store)
                } ?? nil
            }
            if let marker = boot.rolledBack, let id = ReleaseOnThisMac.id(for: marker) {
                result.rolledBack = await Log.attempt("update: could not record the rolled-back marker") {
                    try await ensureApplying(id, store: store)
                    try await send(.rollBack, to: id, by: .watchdog,
                                   because: "\(marker) never took the pid file, and \(boot.version) was put back", store: store)
                    return try await state(of: id, store: store)
                } ?? nil
            }
            await Log.attempt("update: could not commit the timeouts that fell due") { _ = try await store.settleDue() }
            return result
        }
    }
}
