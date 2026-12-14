import Foundation
import LodestarCore
import StoicSealed
import StoicStore

enum LineCodec {
    static let batch: UInt8 = 1
    static let imported: UInt8 = 2
    static let snapshotVersion: UInt8 = 1
    static let digestSize = 32

    static let options = Journal.Options(maxRecordSize: 256 << 20)

    static func terminated(_ bytes: [UInt8]) -> [UInt8] {
        guard let last = bytes.last, last != 0x0A else { return bytes }
        return bytes + [0x0A]
    }

    static func batchRecord(_ lines: [UInt8]) -> [UInt8] {
        [batch] + lines
    }

    static func importRecord(digest: [UInt8], lines: [UInt8]) -> [UInt8] {
        [imported] + digest + lines
    }

    struct Decoded {
        var lines: [UInt8] = []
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
            switch bytes.first {
            case batch:
                decoded.lines.append(contentsOf: bytes.dropFirst())
            case imported:
                guard bytes.count >= 1 + digestSize else {
                    decoded.malformed += 1
                    continue
                }
                decoded.digests.insert(Array(bytes[1 ..< (1 + digestSize)]))
                decoded.lines.append(contentsOf: bytes.dropFirst(1 + digestSize))
            default:
                decoded.malformed += 1
            }
        }
        return decoded
    }

    static func encodeSnapshot(lines: [UInt8], digests: Set<[UInt8]>) -> [UInt8] {
        var out: [UInt8] = [snapshotVersion]
        out.append(contentsOf: DayFile.leBytes(UInt32(digests.count)))
        for digest in digests.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            out.append(contentsOf: digest)
        }
        out.append(contentsOf: lines)
        return out
    }

    private static func decodeSnapshot(_ bytes: [UInt8], into decoded: inout Decoded) -> Bool {
        guard bytes.first == snapshotVersion, bytes.count >= 5 else { return false }
        let count = Int(DayFile.readLE(bytes, 1, UInt32.self))
        var offset = 5
        for _ in 0 ..< count {
            guard offset + digestSize <= bytes.count else { return false }
            decoded.digests.insert(Array(bytes[offset ..< (offset + digestSize)]))
            offset += digestSize
        }
        decoded.lines.append(contentsOf: bytes[offset...])
        return true
    }
}

package struct LineContents {
    var bytes = Data()
    package var unavailable = false
    package var failures = 0
    var imported: Set<[UInt8]> = []

    var whole: Bool {
        !unavailable && failures == 0
    }
}

package enum LineStore {
    static let purpose = "lodestar.events"

    static func journalPath(forPlaintext url: URL) -> String {
        url.deletingPathExtension().appendingPathExtension("sj").path
    }

    static func context(forPlaintext url: URL) -> SealContext {
        SealContext(purpose, url.deletingPathExtension().lastPathComponent)
    }

    package static func read(plaintext url: URL, ring: Vault.Ring?, fileSystem: any FileSystem) -> LineContents {
        var contents = LineContents()
        switch SealedRead.replay(
            at: journalPath(forPlaintext: url), context: context(forPlaintext: url), ring: ring,
            fileSystem: fileSystem, options: LineCodec.options,
        ) {
        case .absent:
            break
        case .unavailable:
            contents.unavailable = true
        case .failed:
            contents.failures += 1
        case let .opened(replay):
            let decoded = LineCodec.decode(replay)
            contents.failures += replay.failures.count + decoded.malformed
            contents.bytes = Data(decoded.lines)
            contents.imported = decoded.digests
        }
        if let stored = try? fileSystem.readAll(url.path), !stored.isEmpty,
           !contents.imported.contains(Digest.sha256(stored))
        {
            contents.bytes.append(contentsOf: LineCodec.terminated(stored))
        }
        return contents
    }

    static func lines(_ bytes: Data) -> [Data] {
        bytes.split(separator: 0x0A).map { Data($0) }
    }

    static func forEachLine(_ bytes: Data, _ body: (Range<Int>) -> Void) {
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let count = raw.count
            var start = 0
            while start < count {
                let stop: Int = if let found = memchr(base + start, 0x0A, count - start) {
                    UnsafeRawPointer(found) - base
                } else {
                    count
                }
                if stop > start {
                    body((bytes.startIndex + start) ..< (bytes.startIndex + stop))
                }
                start = stop + 1
            }
        }
    }
}

final class LineJournal {
    let plaintext: URL
    let ring: Vault.Ring
    let fileSystem: any FileSystem
    private var journal: SealedJournal?

    init(plaintext: URL, ring: Vault.Ring, fileSystem: any FileSystem) {
        self.plaintext = plaintext
        self.ring = ring
        self.fileSystem = fileSystem
    }

    var path: String {
        LineStore.journalPath(forPlaintext: plaintext)
    }

    private var context: SealContext {
        LineStore.context(forPlaintext: plaintext)
    }

    enum Failure: Error { case paused, failed(String) }

    func open() throws -> SealedJournal {
        if let journal {
            return journal
        }
        guard let keyring = ring.keyring() else { throw Failure.paused }
        SealedDirectory.ensure(SealedPath.directory(of: path), fileSystem: fileSystem)
        do {
            let opened = try SealedJournal.open(
                at: path, context: context, keyring: keyring, fileSystem: fileSystem, options: LineCodec.options,
            )
            journal = opened
            return opened
        } catch {
            throw Failure.failed("\(error)")
        }
    }

    func close() {
        if let journal {
            Log.attempt("line store: could not close its journal") { try journal.close() }
        }
        journal = nil
    }

    func append(lines: Data) throws {
        do {
            try open().append(LineCodec.batchRecord([UInt8](lines)))
        } catch let failure as Failure {
            throw failure
        } catch {
            close()
            throw Failure.failed("\(error)")
        }
    }

    func replace(with lines: Data, digests: Set<[UInt8]>) throws {
        do {
            try open().compact(snapshot: LineCodec.encodeSnapshot(lines: [UInt8](lines), digests: digests))
        } catch let failure as Failure {
            throw failure
        } catch {
            close()
            throw Failure.failed("\(error)")
        }
    }

    func migratePlaintext(decodedCount: (Data) -> Int) throws -> Int? {
        guard (try? fileSystem.exists(plaintext.path)) == true else { return nil }
        let stored = try fileSystem.readAll(plaintext.path)
        if stored.isEmpty {
            try fileSystem.remove(plaintext.path)
            try fileSystem.syncDirectory(SealedPath.directory(of: plaintext.path))
            return 0
        }
        let digest = Digest.sha256(stored)
        let lines = LineCodec.terminated(stored)
        let journal = try open()
        let before = try replayForMigration()
        if !before.digests.contains(digest) {
            do {
                try journal.append(LineCodec.importRecord(digest: digest, lines: lines))
            } catch {
                close()
                throw error
            }
        }
        guard try verify(digest: digest, lines: lines, decodedCount: decodedCount) else {
            throw Failure.failed("did not read back as it was written")
        }
        try fileSystem.remove(plaintext.path)
        try fileSystem.syncDirectory(SealedPath.directory(of: plaintext.path))
        return stored.count
    }

    private func replayForMigration() throws -> LineCodec.Decoded {
        guard let keyring = ring.keyring() else { throw Failure.paused }
        let replay = try SealedJournal.readOnlyReplay(
            at: path, context: context, keyring: keyring, fileSystem: fileSystem, options: LineCodec.options,
        )
        return LineCodec.decode(replay)
    }

    private func verify(digest: [UInt8], lines: [UInt8], decodedCount: (Data) -> Int) throws -> Bool {
        guard let keyring = ring.keyring() else { throw Failure.paused }
        let replay = try SealedJournal.readOnlyReplay(
            at: path, context: context, keyring: keyring, fileSystem: fileSystem, options: LineCodec.options,
        )
        guard replay.failures.isEmpty else { return false }
        let want = Data(lines)
        for record in replay.records where record.bytes.first == LineCodec.imported {
            guard record.bytes.count >= 1 + LineCodec.digestSize,
                  Array(record.bytes[1 ..< (1 + LineCodec.digestSize)]) == digest else { continue }
            let body = Data(record.bytes.dropFirst(1 + LineCodec.digestSize))
            return body == want && decodedCount(body) == decodedCount(want)
        }
        return LineCodec.decode(replay).digests.contains(digest)
    }
}
