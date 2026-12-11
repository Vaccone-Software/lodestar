import Foundation
import StoicSealed
import StoicStore

enum DayCodec {
    static let segmentStart: UInt8 = 1
    static let rows: UInt8 = 2
    static let imported: UInt8 = 3
    static let snapshotVersion: UInt8 = 1
    static let digestSize = 32

    /// The record size is part of what a frame on disk is valid as: never lower it, or existing day journals stop reading.
    static let options = Journal.Options(maxRecordSize: 256 << 20)

    static func start(header: [UInt8], rows: [UInt8]) -> [UInt8] {
        [segmentStart] + header + rows
    }

    static func rowsRecord(_ rows: [UInt8]) -> [UInt8] {
        [DayCodec.rows] + rows
    }

    static func importRecord(digest: [UInt8], segment: [UInt8]) -> [UInt8] {
        [imported] + digest + segment
    }

    struct Decoded {
        var closed: [[UInt8]] = []
        var open: [[UInt8]] = []
        var digests: Set<[UInt8]> = []
        var malformed = 0
    }

    static func decode(_ replay: SealedJournal.Replay) -> Decoded {
        var decoded = Decoded()
        if let snapshot = replay.snapshot {
            if !decodeSnapshot(snapshot.bytes, into: &decoded) {
                decoded.malformed += 1
            }
        }
        for record in replay.records {
            let bytes = record.bytes
            guard let kind = bytes.first else {
                decoded.malformed += 1
                continue
            }
            switch kind {
            case segmentStart:
                decoded.open.append(Array(bytes.dropFirst()))
            case rows:
                guard !decoded.open.isEmpty else {
                    decoded.malformed += 1
                    continue
                }
                decoded.open[decoded.open.count - 1].append(contentsOf: bytes.dropFirst())
            case imported:
                guard bytes.count >= 1 + digestSize else {
                    decoded.malformed += 1
                    continue
                }
                decoded.digests.insert(Array(bytes[1 ..< (1 + digestSize)]))
                decoded.open.append(Array(bytes.dropFirst(1 + digestSize)))
            default:
                decoded.malformed += 1
            }
        }
        return decoded
    }

    static func encodeSnapshot(deflated: [[UInt8]], digests: Set<[UInt8]>) -> [UInt8] {
        var out: [UInt8] = [snapshotVersion]
        out.append(contentsOf: DayFile.leBytes(UInt32(digests.count)))
        for digest in digests.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            out.append(contentsOf: digest)
        }
        out.append(contentsOf: DayFile.leBytes(UInt32(deflated.count)))
        for blob in deflated {
            out.append(contentsOf: DayFile.leBytes(UInt32(blob.count)))
            out.append(contentsOf: blob)
        }
        return out
    }

    static func decodeSnapshot(_ bytes: [UInt8], into decoded: inout Decoded) -> Bool {
        var offset = 0
        func u32() -> Int? {
            guard offset + 4 <= bytes.count else { return nil }
            defer { offset += 4 }
            return Int(DayFile.readLE(bytes, offset, UInt32.self))
        }
        guard bytes.first == snapshotVersion else { return false }
        offset = 1
        guard let digestCount = u32() else { return false }
        for _ in 0 ..< digestCount {
            guard offset + digestSize <= bytes.count else { return false }
            decoded.digests.insert(Array(bytes[offset ..< (offset + digestSize)]))
            offset += digestSize
        }
        guard let count = u32() else { return false }
        for _ in 0 ..< count {
            guard let length = u32(), offset + length <= bytes.count else { return false }
            decoded.closed.append(Array(bytes[offset ..< (offset + length)]))
            offset += length
        }
        return offset == bytes.count
    }

    static func deflate(_ bytes: [UInt8]) -> [UInt8]? {
        (try? (Data(bytes) as NSData).compressed(using: .zlib)).map { [UInt8]($0 as Data) }
    }

    static func inflate(_ bytes: [UInt8]) -> [UInt8]? {
        (try? (Data(bytes) as NSData).decompressed(using: .zlib)).map { [UInt8]($0 as Data) }
    }
}

struct DayContents {
    var segments: [[UInt8]] = []
    var unavailable = false
    var failures = 0
    var imported: Set<[UInt8]> = []
    var closed: [[UInt8]] = []
}

enum DayStore {
    static let purpose = "lodestar.days"

    static func journalName(prefix: String, day: String) -> String {
        "\(prefix)-\(day).sj"
    }

    static func context(purpose: String, prefix: String, day: String) -> SealContext {
        SealContext(purpose, prefix, day)
    }

    static func sealedDays(prefix: String, in directory: String, fileSystem: any FileSystem) -> [String] {
        var days: Set<String> = []
        for name in RecordFiles.names(in: directory, fileSystem: fileSystem)
            where name.hasPrefix(prefix + "-") && name.hasSuffix(RecordFiles.journalSuffix)
        {
            let day = String(name.dropFirst(prefix.count + 1).dropLast(RecordFiles.journalSuffix.count))
            if day.count == 10 {
                days.insert(day)
            }
        }
        return days.sorted()
    }

    static func days(prefix: String, in directory: URL, fileSystem: any FileSystem) -> [String] {
        let sealed = sealedDays(prefix: prefix, in: directory.path, fileSystem: fileSystem)
        let plain = DayFile.days(prefix: prefix, in: directory, fileSystem: fileSystem)
        return Array(Set(sealed).union(plain)).sorted()
    }

    static func read(
        prefix: String, purpose: String, day: String, in directory: URL, ring: Vault.Ring?,
        fileSystem: any FileSystem,
    ) -> DayContents {
        var contents = DayContents()
        let path = directory.appendingPathComponent(journalName(prefix: prefix, day: day)).path
        switch SealedRead.replay(
            at: path, context: context(purpose: purpose, prefix: prefix, day: day), ring: ring,
            fileSystem: fileSystem, options: DayCodec.options,
        ) {
        case .absent:
            break
        case .unavailable:
            contents.unavailable = true
        case .failed:
            contents.failures += 1
        case let .opened(replay):
            let decoded = DayCodec.decode(replay)
            contents.failures += replay.failures.count + decoded.malformed
            for blob in decoded.closed {
                if let raw = DayCodec.inflate(blob) {
                    contents.segments.append(raw)
                    contents.closed.append(blob)
                } else {
                    contents.failures += 1
                }
            }
            contents.segments.append(contentsOf: decoded.open)
            contents.imported = decoded.digests
        }
        for segment in DayFile.segments(prefix: prefix, in: directory, fileSystem: fileSystem) where segment.day == day {
            guard let stored = try? fileSystem.readAll(segment.url.path) else { continue }
            if contents.imported.contains(Digest.sha256(stored)) {
                continue
            }
            let raw = segment.compressed ? DayCodec.inflate(stored) : stored
            guard let raw, DayFile.readHeader(Data(raw)) != nil else {
                contents.failures += 1
                continue
            }
            contents.segments.append(raw)
        }
        return contents
    }
}

final class DayWriter {
    let prefix: String
    let purpose: String
    let directory: URL
    let ring: Vault.Ring
    let fileSystem: any FileSystem
    let wholeLength: (([UInt8]) -> Int)?

    private final class OpenDay {
        let journal: SealedJournal
        var continuing: String?
        var imported: Set<[UInt8]>
        init(journal: SealedJournal, continuing: String?, imported: Set<[UInt8]>) {
            self.journal = journal
            self.continuing = continuing
            self.imported = imported
        }
    }

    private var open: [String: OpenDay] = [:]
    private(set) var closedBefore: String?

    init(prefix: String, purpose: String, directory: URL, ring: Vault.Ring, fileSystem: any FileSystem,
         wholeLength: (([UInt8]) -> Int)? = nil)
    {
        self.prefix = prefix
        self.purpose = purpose
        self.directory = directory
        self.ring = ring
        self.fileSystem = fileSystem
        self.wholeLength = wholeLength
    }

    func path(day: String) -> String {
        directory.appendingPathComponent(DayStore.journalName(prefix: prefix, day: day)).path
    }

    private func context(day: String) -> SealContext {
        DayStore.context(purpose: purpose, prefix: prefix, day: day)
    }

    private enum OpenError: Error { case paused, failed(String) }

    private func openDay(_ day: String) throws -> OpenDay {
        if let known = open[day] {
            return known
        }
        guard let keyring = ring.keyring() else { throw OpenError.paused }
        SealedDirectory.ensure(directory.path, fileSystem: fileSystem)
        do {
            let journal = try SealedJournal.open(
                at: path(day: day), context: context(day: day), keyring: keyring, fileSystem: fileSystem,
                options: DayCodec.options,
            )
            let replay = try journal.replay()
            let decoded = DayCodec.decode(replay)
            SealedFailures.note(replay.failures, file: DayStore.journalName(prefix: prefix, day: day))
            var continuing: String?
            if replay.failures.isEmpty, decoded.malformed == 0, let last = decoded.open.last,
               let header = DayFile.readHeader(Data(last)), header.recordSize > 0, last.count >= header.bodyOffset
            {
                let body = Array(last.dropFirst(header.bodyOffset))
                let whole = wholeLength.map { $0(body) == body.count } ?? (body.count % Int(header.recordSize) == 0)
                if whole {
                    continuing = header.fingerprint
                }
            }
            return OpenDay(journal: journal, continuing: continuing, imported: decoded.digests)
        } catch {
            throw OpenError.failed("\(error)")
        }
    }

    private func remember(_ day: String, _ opened: OpenDay) {
        open[day] = opened
    }

    func closeAll() {
        for (_, day) in open {
            Log.attempt("day store: could not close a day's journal") { try day.journal.close() }
        }
        open = [:]
    }

    private func forget(_ day: String) {
        if let known = open.removeValue(forKey: day) {
            Log.attempt("day store: could not close a day's journal") { try known.journal.close() }
        }
    }

    struct Run {
        var header: DayFile.Header
        var rows: [UInt8]
    }

    enum AppendResult { case written, paused, failed }

    func append(day: String, runs: [Run]) -> AppendResult {
        guard !runs.isEmpty else { return .written }
        do {
            let opened: OpenDay
            if let known = open[day] {
                opened = known
            } else {
                opened = try openDay(day)
                remember(day, opened)
            }
            var records: [[UInt8]] = []
            var continuing = opened.continuing
            for run in runs {
                let fingerprint = run.header.fingerprint
                if continuing == fingerprint {
                    records.append(DayCodec.rowsRecord(run.rows))
                } else {
                    records.append(DayCodec.start(header: [UInt8](DayFile.encode(run.header)), rows: run.rows))
                    continuing = fingerprint
                }
            }
            try opened.journal.append(batch: records)
            opened.continuing = continuing
            if let closedBefore, day < closedBefore {
                self.closedBefore = nil
            }
            return .written
        } catch OpenError.paused {
            return .paused
        } catch {
            forget(day)
            Log.error("\(prefix): could not append to the \(day) journal (\(error))")
            return .failed
        }
    }

    func closeDays(before current: String) {
        guard closedBefore != current else { return }
        var clean = true
        defer {
            if clean {
                closedBefore = current
            }
        }
        for day in DayStore.sealedDays(prefix: prefix, in: directory.path, fileSystem: fileSystem) where day < current {
            guard let size = logSize(of: path(day: day)), size > 0 else { continue }
            do {
                let opened: OpenDay = if let known = open[day] {
                    known
                } else {
                    try openDay(day)
                }
                var malformed = false
                var deflateFailed = false
                let ran = try opened.journal.compact(rotatingKey: false, unreadable: .refuse) { replay in
                    let decoded = DayCodec.decode(replay)
                    guard decoded.malformed == 0 else {
                        malformed = true
                        return nil
                    }
                    var deflated = decoded.closed
                    for segment in decoded.open {
                        guard let blob = DayCodec.deflate(segment) else {
                            deflateFailed = true
                            return nil
                        }
                        deflated.append(blob)
                    }
                    return DayCodec.encodeSnapshot(deflated: deflated, digests: decoded.digests)
                }
                if !ran {
                    if malformed {
                        Log.error("\(prefix): the \(day) journal has values that do not open — not compacted")
                    } else if deflateFailed {
                        Log.error("\(prefix): the \(day) journal could not be deflated — not compacted")
                    }
                    clean = false
                    forget(day)
                    continue
                }
                forget(day)
            } catch OpenError.paused {
                clean = false
                return
            } catch {
                Log.error("\(prefix): could not compact the \(day) journal (\(error))")
                clean = false
                forget(day)
            }
        }
    }

    private func logSize(of path: String) -> Int? {
        guard (try? fileSystem.exists(path)) == true, let file = try? fileSystem.open(path, mode: .read) else { return nil }
        defer { Log.attempt("day store: could not close a log file after measuring it") { try fileSystem.close(file) } }
        return try? fileSystem.size(of: file)
    }

    typealias Migration = RecordMigration

    func migrate(decodedCount: (([UInt8]) -> Int)? = nil) -> Migration {
        var outcome = Migration()
        closedBefore = nil
        let plain = DayFile.segments(prefix: prefix, in: directory, fileSystem: fileSystem)
        guard !plain.isEmpty else { return outcome }
        for segment in plain {
            let name = segment.url.lastPathComponent
            do {
                let stored = try fileSystem.readAll(segment.url.path)
                let digest = Digest.sha256(stored)
                guard let raw = segment.compressed ? DayCodec.inflate(stored) : stored,
                      DayFile.readHeader(Data(raw)) != nil
                else {
                    outcome.remaining += 1
                    outcome.failed.append(name)
                    Log.error("\(prefix): \(name) is not a readable day file — left as it is")
                    continue
                }
                let opened: OpenDay
                if let known = open[segment.day] {
                    opened = known
                } else {
                    opened = try openDay(segment.day)
                    remember(segment.day, opened)
                }
                if !opened.imported.contains(digest) {
                    do {
                        try opened.journal.append(DayCodec.importRecord(digest: digest, segment: raw))
                    } catch {
                        forget(segment.day)
                        throw error
                    }
                    opened.imported.insert(digest)
                    opened.continuing = nil
                }
                guard try verified(day: segment.day, digest: digest, raw: raw, decodedCount: decodedCount) else {
                    outcome.remaining += 1
                    outcome.failed.append(name)
                    Log.error("\(prefix): \(name) did not read back from the journal as it was written — the plaintext was kept")
                    continue
                }
                try fileSystem.remove(segment.url.path)
                try fileSystem.syncDirectory(directory.path)
                outcome.files += 1
                outcome.bytes += Int64(stored.count)
            } catch OpenError.paused {
                outcome.paused = true
                outcome.remaining += 1
                outcome.remaining += plain.filter { $0.url.path > segment.url.path }.count
                return outcome
            } catch {
                outcome.remaining += 1
                outcome.failed.append(name)
                Log.error("\(prefix): could not take \(name) into its journal (\(error)) — the plaintext was kept")
            }
        }
        return outcome
    }

    private func verified(day: String, digest: [UInt8], raw: [UInt8], decodedCount: (([UInt8]) -> Int)?) throws -> Bool {
        guard let keyring = ring.keyring() else { throw OpenError.paused }
        let replay = try SealedJournal.readOnlyReplay(
            at: path(day: day), context: context(day: day), keyring: keyring, fileSystem: fileSystem,
            options: DayCodec.options,
        )
        guard replay.failures.isEmpty else { return false }
        for record in replay.records where record.bytes.first == DayCodec.imported {
            guard record.bytes.count >= 1 + DayCodec.digestSize,
                  Array(record.bytes[1 ..< (1 + DayCodec.digestSize)]) == digest else { continue }
            let body = Array(record.bytes.dropFirst(1 + DayCodec.digestSize))
            if body != raw {
                return false
            }
            if let decodedCount, decodedCount(body) != decodedCount(raw) {
                return false
            }
            return true
        }
        if let snapshot = replay.snapshot {
            var decoded = DayCodec.Decoded()
            guard DayCodec.decodeSnapshot(snapshot.bytes, into: &decoded), decoded.digests.contains(digest) else { return false }
            return decoded.closed.contains { blob in DayCodec.inflate(blob).map { $0.starts(with: raw) } ?? false }
        }
        return false
    }
}
