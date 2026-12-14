import Foundation
import LodestarCore
import LodestarRecords
import Stoic
import StoicSealed
import StoicStore
import StoicTime

// stoic:allow(unchecked-sendable): the journal and its counters (`journal`, `snapshotBytes`, `recordsSinceSnapshot`, `removalsSinceSnapshot`, `degraded`) are touched only on ClipboardStore's `io` serial queue, the one thread this type is documented to be called on, while `files` (a `let` of pure functions of a path and a key) is the only member another thread uses
public final class SealedClipboard: @unchecked Sendable {
    public let root: URL
    public let files: ClipboardFiles
    let ring: Vault.Ring
    let fileSystem: any FileSystem

    private var journal: SealedJournal?
    private var snapshotBytes = 0
    private var recordsSinceSnapshot = 0
    private var removalsSinceSnapshot = 0
    private var degraded = false

    public init(root: URL, ring: Vault.Ring, fileSystem: any FileSystem = OwnerOnly.fileSystem) {
        self.root = root
        files = ClipboardFiles(root: root)
        self.ring = ring
        self.fileSystem = fileSystem
    }

    public struct Unavailable: Error, Equatable {
        public var words: String
        public var retryable: Bool
        public var keychain = false
    }

    public struct Opened {
        public var entries: [ClipEntry]
        public var movedAside: String?
        public var migration: MigrationReport?
        public var quarantined: String?
        public var unreadable: Int
        public var orphansRemoved: Int
        public var seconds: Double
    }

    public enum OpenResult {
        case ready(Opened)
        case unavailable(Unavailable)
    }

    public func open() -> OpenResult {
        let started = ContinuousClock.now
        SealedDirectory.ensure(root.path, fileSystem: fileSystem)
        var movedAside: String?

        let keyring: Keyring
        switch settleKey(movedAside: &movedAside) {
        case let .failure(unavailable): return .unavailable(unavailable)
        case let .success(ring): keyring = ring
        }

        var migration: MigrationReport?
        var quarantined: String?
        let v1 = ClipboardV1Reader.read(root)
        if case .undecodable = v1 {
            let aside = Quarantine.setAside(ClipboardV1.indexFile(root))
            quarantined = aside.lastPathComponent
            Log.error("clipboard: index did not decode — quarantined at \(aside.lastPathComponent)")
        } else if case .unreadable = v1 {
            Log.error("clipboard: index unreadable — left as it is, nothing deleted, nothing migrated")
        }
        if case let .found(snapshot) = v1, !hasSealedData() {
            switch ClipboardMigration.migrate(self, v1: snapshot, keyring: keyring) {
            case let .success(report): migration = report
            case let .failure(failure):
                Log.error("clipboard: the history could not be sealed — \(failure.words); nothing was removed")
                return .unavailable(Unavailable(words: failure.words, retryable: false))
            }
        }

        let state: ClipboardIndexState
        let unreadable: Int
        switch openJournal(keyring: keyring, movedAside: &movedAside) {
        case let .failure(unavailable): return .unavailable(unavailable)
        case let .success(opened): (state, unreadable) = opened
        }
        var current = state

        if case let .found(snapshot) = v1, migration == nil {
            switch ClipboardMigration.merge(self, v1: snapshot, into: &current) {
            case let .success(report): migration = report
            case let .failure(failure):
                Log.error("clipboard: the older files could not be merged — \(failure.words); left as they are")
            }
        }

        var orphans = 0
        if !degraded {
            orphans = files.collectGarbage(keeping: Set(current.entries.map(\.storage)))
        }
        if orphans > 0 {
            Log.info("clipboard: removed \(orphans) files no clip names")
        }

        return .ready(Opened(entries: current.entries, movedAside: movedAside, migration: migration, quarantined: quarantined,
                             unreadable: unreadable, orphansRemoved: orphans,
                             seconds: started.secondsElapsed))
    }

    func hasSealedData() -> Bool {
        let names = RecordFiles.names(in: files.base.path, fileSystem: fileSystem)
        if names.contains(where: { $0.hasPrefix("index.sj.snapshot") }) {
            return true
        }
        if let size = (try? FileManager.default.attributesOfItem(atPath: files.indexPath))?[.size] as? Int, size > 0 {
            return true
        }
        return !RecordFiles.names(in: files.items.path, fileSystem: fileSystem).isEmpty
    }

    private func settleKey(movedAside: inout String?) -> Result<Keyring, Unavailable> {
        if hasSealedData() {
            if let existing = ring.existing() {
                return .success(existing)
            }
            switch ring.availability {
            case let .paused(why):
                return .failure(Unavailable(words: why.words, retryable: why.retryable, keychain: true))
            case .keyLost:
                return .failure(Unavailable(words: "the clipboard key is not available", retryable: false, keychain: true))
            case .ready, .unopened:
                guard let folder = moveAside(reason: "the clipboard key is gone") else {
                    return .failure(Unavailable(words: "the unreadable history could not be moved aside", retryable: false))
                }
                movedAside = folder
            }
        }
        if let made = ring.keyring() {
            return .success(made)
        }
        switch ring.availability {
        case let .paused(why): return .failure(Unavailable(words: why.words, retryable: why.retryable, keychain: true))
        default: return .failure(Unavailable(words: "the clipboard key could not be made", retryable: false, keychain: true))
        }
    }

    private func moveAside(reason: String) -> String? {
        let stamp = RecordFiles.dateStamp(Moment.now.date)
        var name = "clipboard-unreadable-\(stamp)"
        var attempt = 1
        while (try? fileSystem.exists(root.appendingPathComponent(name).path)) == true {
            attempt += 1
            name = "clipboard-unreadable-\(stamp)-\(attempt)"
        }
        do {
            try fileSystem.rename(from: files.base.path, to: root.appendingPathComponent(name).path)
            try fileSystem.syncDirectory(root.path)
            SealedDirectory.makePrivate(root.appendingPathComponent(name).path)
            Log.error("clipboard: \(reason) — the sealed history was moved to \(name) and a new one is started; nothing deleted")
            return name
        } catch {
            Log.error("clipboard: could not move the unreadable history aside (\(error))")
            return nil
        }
    }

    private func openJournal(keyring: Keyring, movedAside: inout String?) -> Result<(ClipboardIndexState, Int), Unavailable> {
        for attempt in 0 ..< 2 {
            files.prepare(fileSystem: fileSystem)
            do {
                let opened = try SealedJournal.open(at: files.indexPath, context: ClipboardSealed.indexContext, keyring: keyring,
                                                    fileSystem: fileSystem, options: ClipboardSealed.journalOptions)
                let replay = try opened.replay()
                let folded = ClipboardIndexState.fold(replay)
                let nothingOpens = !replay.failures.isEmpty && replay.snapshot == nil && replay.records.isEmpty
                if attempt == 0, nothingOpens, replay.failures.allSatisfy({
                    if case .unknownKey = $0.error {
                        true
                    } else {
                        false
                    }
                }) {
                    Log.attempt("clipboard: could not close the history that did not open") { try opened.close() }
                    guard let folder = moveAside(reason: "none of the sealed history opens with the clipboard key") else {
                        return .failure(Unavailable(words: "the unreadable history could not be moved aside", retryable: false))
                    }
                    movedAside = folder
                    continue
                }
                SealedFailures.note(replay.failures, file: "clipboard index")
                let unreadable = replay.failures.count + folded.malformed
                degraded = unreadable > 0
                journal = opened
                snapshotBytes = folded.snapshotBytes
                recordsSinceSnapshot = folded.records
                removalsSinceSnapshot = folded.removals
                return .success((folded.state, unreadable))
            } catch {
                if attempt == 0, case let .store(store) = error, store.kind == .corrupt {
                    guard let folder = moveAside(reason: "the sealed history is damaged") else {
                        return .failure(Unavailable(words: "the damaged history could not be moved aside", retryable: false))
                    }
                    movedAside = folder
                    continue
                }
                if case let .keyring(.custody(reason)) = error {
                    return .failure(Unavailable(words: "the keychain failed (\(reason))", retryable: false, keychain: true))
                }
                return .failure(Unavailable(words: "the history could not be opened (\(error))", retryable: false))
            }
        }
        return .failure(Unavailable(words: "the history could not be opened", retryable: false))
    }

    public enum Appended: Equatable {
        case appended
        case closed
        case failed(String)
    }

    @discardableResult
    public func append(_ ops: [ClipboardOp]) -> Appended {
        guard !ops.isEmpty else { return .appended }
        guard let journal else { return .closed }
        let encoded = ops.compactMap { ClipboardIndexState.encode($0) }
        guard encoded.count == ops.count else { return .failed("an operation could not be encoded") }
        do {
            try journal.append(batch: encoded)
            recordsSinceSnapshot += encoded.count
            for op in ops {
                switch op {
                case .delete, .replace: removalsSinceSnapshot += 1
                default: break
                }
            }
            return .appended
        } catch {
            return .failed("\(error)")
        }
    }

    public var removalsOwed: Bool {
        journal != nil && removalsSinceSnapshot > 0
    }

    public var needsCompaction: Bool {
        guard let journal else { return false }
        return recordsSinceSnapshot > 500 || journal.byteCount > 2 * max(snapshotBytes, 64 << 10)
    }

    public enum Compacted: Equatable {
        case compacted(records: Int, bytes: Int)
        case closed
        case refused(unreadable: Int)
        case notShredded(String)
        case failed(String)
    }

    @discardableResult
    public func compact(rotatingKey: Bool = true) -> Compacted {
        guard let journal else { return .closed }
        var foldedRecords = 0
        var foldedBytes = 0
        var malformedCount = 0
        var encodeFailed = false
        do {
            let ran = try journal.compact(rotatingKey: rotatingKey, unreadable: .refuse) { replay in
                let folded = ClipboardIndexState.fold(replay)
                if folded.malformed > 0 {
                    malformedCount = folded.malformed
                    return nil
                }
                guard let snapshot = folded.state.snapshot() else {
                    encodeFailed = true
                    return nil
                }
                foldedRecords = folded.records
                foldedBytes = snapshot.count
                return snapshot
            }
            if !ran {
                if malformedCount > 0 {
                    degraded = true
                    return .refused(unreadable: malformedCount)
                }
                if encodeFailed {
                    return .failed("the index could not be encoded")
                }
            }
            snapshotBytes = foldedBytes
            recordsSinceSnapshot = 0
            removalsSinceSnapshot = 0
            return .compacted(records: foldedRecords, bytes: foldedBytes)
        } catch let SealedStoreError.unreadable(count) {
            degraded = true
            return .refused(unreadable: count)
        } catch let SealedStoreError.compactedButNotShredded(error) {
            snapshotBytes = foldedBytes
            recordsSinceSnapshot = 0
            return .notShredded("\(error)")
        } catch {
            return .failed("\(error)")
        }
    }

    public func close() {
        Log.attempt("clipboard: could not close the journal") { try journal?.close() }
        journal = nil
    }

    @discardableResult
    public func clear() -> Bool {
        close()
        Self.removeEverything(in: root, fileSystem: fileSystem)
        snapshotBytes = 0
        recordsSinceSnapshot = 0
        removalsSinceSnapshot = 0
        degraded = false
        return ring.destroy()
    }

    public static func removeEverything(in root: URL, fileSystem: any FileSystem) {
        for name in RecordFiles.names(in: root.path, fileSystem: fileSystem)
            where name == "v2" || name == "v2.migrating" || name == "items" || name == "thumbs" || name == "index.json"
            || name.hasPrefix("index.json.") || name.hasPrefix("clipboard-unreadable-")
        {
            Log.attemptUnlessAbsent("clipboard: could not remove a clipboard file", ["name": name]) {
                try fileSystem.removeTree(root.appendingPathComponent(name).path)
            }
        }
        Log.attempt("clipboard: could not sync the folder after removing its files") {
            try fileSystem.syncDirectory(root.path)
        }
    }

    public struct Inventory: Equatable {
        public var sealedClips: Int?
        public var blobs: Int
        public var plaintextFiles: [String]
        public var asideFolders: [String]
        public var quarantines: [String]
    }

    public static func inventory(root: URL, fileSystem: any FileSystem = OwnerOnly.fileSystem) -> Inventory {
        let files = ClipboardFiles(root: root)
        let top = RecordFiles.names(in: root.path, fileSystem: fileSystem)
        return Inventory(
            sealedClips: nil,
            blobs: RecordFiles.names(in: files.items.path, fileSystem: fileSystem).count,
            plaintextFiles: ClipboardV1.plaintextFiles(root),
            asideFolders: top.filter { $0.hasPrefix("clipboard-unreadable-") }.sorted(),
            quarantines: top.filter { $0.hasPrefix("index.json.corrupt-") }.sorted(),
        )
    }
}
