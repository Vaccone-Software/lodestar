import Foundation
import LodestarCore
import LodestarRecords
import StoicSealed
import StoicStore

enum ClipboardV1State {
    case absent
    case unreadable
    case undecodable
    case found(ClipboardV1Reader.Snapshot)
}

enum ClipboardV1Reader {
    struct Snapshot {
        var digest: String
        var clips: [Clipboard.Clip]
    }

    static func read(_ root: URL) -> ClipboardV1State {
        let url = ClipboardV1.indexFile(root)
        switch ClipboardV1.read(url) {
        case .missing: return .absent
        case .unreadable: return .unreadable
        case let .bytes(data):
            guard let decoded = try? JSONDecoder().decode(ClipboardV1.Index.self, from: data) else { return .undecodable }
            return .found(Snapshot(digest: ClipboardV1.digest(of: data), clips: decoded.clips))
        }
    }
}

public struct MigrationReport: Equatable {
    public enum Kind: Equatable {
        case migrated
        case merged
        case finished
    }

    public var kind: Kind
    public var clips = 0
    public var bytes: Int64 = 0
    public var missingFiles = 0
    public var unreadableFiles = 0
    public var superseded = 0
    public var replaced = 0
    public var pinsDropped = 0
    public var removedFiles = 0
    public var left: [String] = []
    public var seconds = 0.0

    var words: String {
        "\(kind) \(clips) clips, \(bytes / 1_000_000) MB sealed in \(String(format: "%.1f", seconds)) s; "
            + "\(missingFiles) files were missing, \(unreadableFiles) unreadable, \(removedFiles) removed, \(left.count) left"
    }
}

struct MigrationFailure: Error {
    var words: String
}

struct ImportStats: Sendable {
    var bytes: Int64 = 0
    var missing = 0
    var unreadable = 0
    var leave: Set<String> = []

    mutating func add(_ other: ImportStats) {
        bytes += other.bytes
        missing += other.missing
        unreadable += other.unreadable
        leave.formUnion(other.leave)
    }
}

enum ClipboardMigration {
    static func migrate(_ clipboard: SealedClipboard, v1 snapshot: ClipboardV1Reader.Snapshot, keyring: Keyring)
        -> Result<MigrationReport, MigrationFailure>
    {
        let started = ContinuousClock.now
        let root = clipboard.root
        let fileSystem = clipboard.fileSystem
        let staging = ClipboardFiles(root: root, folder: "v2.migrating")
        var report = MigrationReport(kind: .migrated)
        var leave: Set<String> = []
        var phases: [(String, Double)] = []

        Log.attemptUnlessAbsent("clipboard migration: could not remove the staging folder a run that died left") {
            try fileSystem.removeTree(staging.base.path)
        }
        staging.prepare(fileSystem: fileSystem)
        func abandon(_ words: String) -> Result<MigrationReport, MigrationFailure> {
            Log.attemptUnlessAbsent("clipboard migration: could not remove the staging folder of an abandoned migration") {
                try fileSystem.removeTree(staging.base.path)
            }
            return .failure(MigrationFailure(words: words))
        }

        let journal: SealedJournal
        do throws(SealedStoreError) {
            journal = try SealedJournal.open(at: staging.indexPath, context: ClipboardSealed.indexContext, keyring: keyring,
                                             fileSystem: fileSystem, options: ClipboardSealed.journalOptions)
        } catch {
            return abandon("the new index could not be made (\(error))")
        }

        Log.info("clipboard: sealing the older history", ["clips": snapshot.clips.count])
        var state = ClipboardIndexState()
        do {
            let entries = try importAll(snapshot.clips, from: root, into: staging, report: &report, leave: &leave)
            phases.append(("sealed and verified", started.secondsElapsed))
            var seen = Set<String>()
            state.entries = entries.reversed().filter { seen.insert($0.clip.id).inserted }.reversed()
            report.clips = entries.count
            state.apply(.imported(digest: snapshot.digest))
            guard let folded = state.snapshot() else { throw MigrationFailure(words: "the index could not be encoded") }
            try journal.compact(snapshot: folded, rotatingKey: false)
            try journal.close()
            for directory in [staging.items, staging.thumbs, staging.base] {
                try fileSystem.syncDirectory(directory.path)
            }
            if clipboard.files.base.path != staging.base.path, !clipboard.hasSealedData() {
                Log.attemptUnlessAbsent("clipboard migration: could not remove the empty v2 folder that is in the way of the rename") {
                    try fileSystem.removeTree(clipboard.files.base.path)
                }
            }
            phases.append(("folded and synced", started.secondsElapsed))
            try fileSystem.rename(from: staging.base.path, to: clipboard.files.base.path)
            try fileSystem.syncDirectory(root.path)
            phases.append(("published", started.secondsElapsed))
        } catch {
            Log.attempt("clipboard migration: could not close the staging journal of an abandoned migration") {
                try journal.close()
            }
            return abandon("\(error)")
        }

        finish(clipboard, leave: leave, report: &report)
        report.seconds = started.secondsElapsed
        phases.append(("old files removed", report.seconds))
        Log.info("clipboard: migrated the history — \(report.words)",
                 ["phases": phases.map { "\($0.0) \(String(format: "%.1f", $0.1)) s" }.joined(separator: ", ")])
        return .success(report)
    }

    static func merge(_ clipboard: SealedClipboard, v1 snapshot: ClipboardV1Reader.Snapshot, into state: inout ClipboardIndexState)
        -> Result<MigrationReport, MigrationFailure>
    {
        let started = ContinuousClock.now
        var report = MigrationReport(kind: .merged)
        var leave: Set<String> = []

        if state.imported.contains(snapshot.digest) {
            report.kind = .finished
            finish(clipboard, leave: leave, report: &report)
            report.seconds = started.secondsElapsed
            Log.info("clipboard: finished taking the older history in — \(report.words)")
            return .success(report)
        }

        var taken = Set(state.entries.compactMap(\.clip.pinnedSlot))
        var ops: [ClipboardOp] = []
        var displaced: [String] = []
        do {
            for clip in snapshot.clips.reversed() {
                let existing = state.entries.first { $0.clip.id == clip.id }
                if let existing, existing.clip.created >= clip.created {
                    report.superseded += 1
                    continue
                }
                var local = ImportStats()
                var entry = try importClip(clip, from: clipboard.root, into: clipboard.files, stats: &local)
                report.bytes += local.bytes
                report.missingFiles += local.missing
                report.unreadableFiles += local.unreadable
                leave.formUnion(local.leave)
                if let existing {
                    entry.clip.pinnedSlot = existing.clip.pinnedSlot
                    entry.clip.keptName = existing.clip.keptName
                    displaced.append(existing.storage)
                    report.replaced += 1
                } else if let slot = clip.pinnedSlot {
                    if (1 ... Clipboard.pinSlots).contains(slot), !taken.contains(slot) {
                        taken.insert(slot)
                    } else {
                        entry.clip.pinnedSlot = nil
                        entry.clip.keptName = nil
                        report.pinsDropped += 1
                    }
                }
                let op = ClipboardOp.ordered(entry)
                state.apply(op)
                ops.append(op)
                report.clips += 1
            }
            ops.append(.imported(digest: snapshot.digest))
            state.apply(.imported(digest: snapshot.digest))
        } catch {
            return .failure(MigrationFailure(words: "\(error)"))
        }
        switch clipboard.append(ops) {
        case .appended: break
        case .closed: return .failure(MigrationFailure(words: "the sealed history is not open"))
        case let .failed(why): return .failure(MigrationFailure(words: why))
        }
        clipboard.files.remove(storages: displaced)
        if !displaced.isEmpty {
            clipboard.compact(rotatingKey: true)
        }
        finish(clipboard, leave: leave, report: &report)
        report.seconds = started.secondsElapsed
        Log.info("clipboard: merged the older build's history — \(report.words)")
        return .success(report)
    }

    private static func importAll(_ clips: [Clipboard.Clip], from root: URL, into files: ClipboardFiles,
                                  report: inout MigrationReport, leave: inout Set<String>) throws -> [ClipEntry]
    {
        struct Shared {
            var entries: [ClipEntry?]
            var failure: (any Error)?
            var stats = ImportStats()
            var done = 0
            var next = 0
        }
        let shared = Locked(Shared(entries: [ClipEntry?](repeating: nil, count: clips.count)))
        let chunk = 16
        let chunks = (clips.count + chunk - 1) / chunk
        DispatchQueue.concurrentPerform(iterations: min(4, max(1, chunks))) { _ in
            while true {
                let index: Int? = shared.withLock { state in
                    guard state.failure == nil, state.next < chunks else { return nil }
                    defer { state.next += 1 }
                    return state.next
                }
                guard let index else { return }
                var local = ImportStats()
                for position in (index * chunk) ..< min(clips.count, (index + 1) * chunk) {
                    do {
                        let entry = try importClip(clips[position], from: root, into: files, stats: &local)
                        shared.withLock { $0.entries[position] = entry }
                    } catch {
                        shared.withLock { $0.failure = $0.failure ?? error }
                        return
                    }
                }
                let progress: Int? = shared.withLock { state in
                    state.stats.add(local)
                    state.done += min(clips.count, (index + 1) * chunk) - index * chunk
                    return state.done / 1000 != (state.done - chunk) / 1000 ? state.done : nil
                }
                if let progress {
                    Log.info("clipboard: sealing the older history", ["done": progress, "of": clips.count])
                }
            }
        }
        let result = shared.withLock { $0 }
        if let failure = result.failure {
            throw failure
        }
        report.bytes += result.stats.bytes
        report.missingFiles += result.stats.missing
        report.unreadableFiles += result.stats.unreadable
        leave.formUnion(result.stats.leave)
        return result.entries.compactMap(\.self)
    }

    private static func importClip(_ clip: Clipboard.Clip, from root: URL, into files: ClipboardFiles,
                                   stats: inout ImportStats) throws -> ClipEntry
    {
        var items: [ClipboardContent.Item] = []
        func read(_ url: URL, expected: Bool = true) -> Data? {
            switch ClipboardV1.read(url) {
            case let .bytes(data):
                stats.bytes += Int64(data.count)
                return data
            case .missing:
                if expected {
                    stats.missing += 1
                }
                return nil
            case .unreadable:
                stats.unreadable += 1
                stats.leave.insert(url.path)
                return nil
            }
        }
        for (item, types) in clip.itemTypes.enumerated() {
            var natives: [(type: String, data: Data)] = []
            for (offset, type) in types.enumerated() {
                if let data = read(ClipboardV1.nativeFile(root, id: clip.id, item: item, offset: offset)) {
                    natives.append((type, data))
                }
            }
            let plain = read(ClipboardV1.plainFile(root, id: clip.id, item: item), expected: clip.kind == .text && types.isEmpty)
            items.append(.init(plain: plain, natives: natives))
        }
        var thumbnail: Data?
        switch ClipboardV1.read(ClipboardV1.thumbFile(root, id: clip.id)) {
        case let .bytes(data): thumbnail = data
        case .missing: break
        case .unreadable:
            stats.unreadable += 1
            stats.leave.insert(ClipboardV1.thumbFile(root, id: clip.id).path)
        }

        let storage = ClipboardSealed.newStorage()
        let key = SealingKey.generate()
        try files.writeBlob(storage: storage, key: key, items: items)
        guard case let .items(back) = files.readBlob(storage: storage, key: key), ClipboardContent.sameBytes(back, items) else {
            throw MigrationFailure(words: "a sealed clip did not read back as it was")
        }
        if let thumbnail {
            try files.writeThumb(storage: storage, key: key, png: thumbnail)
            guard files.readThumb(storage: storage, key: key) == thumbnail else {
                throw MigrationFailure(words: "a sealed thumbnail did not read back as it was")
            }
        }
        return ClipEntry(clip: clip, storage: storage, blobKey: Data(key.exportedForWrapping()))
    }

    private static func finish(_ clipboard: SealedClipboard, leave: Set<String>, report: inout MigrationReport) {
        let root = clipboard.root
        let fileSystem = clipboard.fileSystem
        var removed = 0
        for folder in [ClipboardV1.items(root), ClipboardV1.thumbs(root)] {
            for name in RecordFiles.names(in: folder.path, fileSystem: fileSystem) {
                let path = folder.appendingPathComponent(name).path
                if leave.contains(path) {
                    continue
                }
                if (try? fileSystem.removeTree(path)) != nil {
                    removed += 1
                }
            }
            rmdir(folder.path)
        }
        for name in RecordFiles.names(in: root.path, fileSystem: fileSystem) where name.hasPrefix("index.json.corrupt-") {
            if (try? fileSystem.removeTree(root.appendingPathComponent(name).path)) != nil {
                removed += 1
            }
        }
        if (try? fileSystem.remove(ClipboardV1.indexFile(root).path)) != nil {
            removed += 1
        }
        Log.attempt("clipboard migration: could not sync the clipboard folder after removing the old files") {
            try fileSystem.syncDirectory(root.path)
        }
        report.removedFiles = removed
        report.left = ClipboardV1.plaintextFiles(root)
    }
}
