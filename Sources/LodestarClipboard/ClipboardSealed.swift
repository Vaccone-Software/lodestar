import Foundation
import StoicSealed
import StoicStore

public enum ClipboardSealed {
    public static let indexPurpose = "lodestar.clipboard.index"
    public static let blobPurpose = "lodestar.clipboard.blob"
    public static let thumbPurpose = "lodestar.clipboard.thumb"

    public static var indexContext: SealContext {
        SealContext(indexPurpose)
    }

    public static func blobContext(_ storage: String) -> SealContext {
        SealContext(blobPurpose, storage)
    }

    public static func thumbContext(_ storage: String, index: Int = 0) -> SealContext {
        index == 0 ? SealContext(thumbPurpose, storage) : SealContext(thumbPurpose, storage, String(index))
    }

    public static func thumbName(_ storage: String, index: Int = 0) -> String {
        index == 0 ? storage : "\(storage)-\(index)"
    }

    public static func storage(ofThumbName name: String) -> String? {
        let stem = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? name
        if isStorageName(stem) {
            return stem
        }
        let parts = stem.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, isStorageName(String(parts[0])), !parts[1].isEmpty,
              parts[1].utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return String(parts[0])
    }

    public static let journalOptions = Journal.Options(maxRecordSize: 64 << 20)

    public static func newStorage() -> String {
        var rng = SystemRandomNumberGenerator()
        return (0 ..< 16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &rng)) }.joined()
    }

    public static func isStorageName(_ name: String) -> Bool {
        name.utf8.count == 32 && name.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }
}

public enum ClipboardContent {
    public struct Item: Sendable {
        public var plain: Data?
        public var natives: [(type: String, data: Data)]

        public init(plain: Data?, natives: [(type: String, data: Data)]) {
            self.plain = plain
            self.natives = natives
        }

        public func sameBytes(as other: Item) -> Bool {
            plain == other.plain && natives.count == other.natives.count
                && zip(natives, other.natives).allSatisfy { $0.type == $1.type && $0.data == $1.data }
        }
    }

    public static func sameBytes(_ lhs: [Item], _ rhs: [Item]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.sameBytes(as: $1) }
    }

    public static func encode(_ items: [Item]) -> [UInt8] {
        var size = 5
        for item in items {
            size += 1 + (item.plain.map { 8 + $0.count } ?? 0) + 2
            for native in item.natives {
                size += 2 + native.type.utf8.count + 8 + native.data.count
            }
        }
        var out: [UInt8] = []
        out.reserveCapacity(size)
        out.append(1)
        append(&out, UInt32(items.count))
        for item in items {
            out.append(item.plain == nil ? 0 : 1)
            if let plain = item.plain {
                append(&out, UInt64(plain.count))
                out.append(contentsOf: plain)
            }
            append(&out, UInt16(item.natives.count))
            for native in item.natives {
                let type = Array(native.type.utf8)
                append(&out, UInt16(type.count))
                out.append(contentsOf: type)
                append(&out, UInt64(native.data.count))
                out.append(contentsOf: native.data)
            }
        }
        return out
    }

    public static func decode(_ bytes: [UInt8]) -> [Item]? {
        var offset = 0
        func take(_ count: Int) -> Range<Int>? {
            guard count >= 0, offset + count <= bytes.count else { return nil }
            defer { offset += count }
            return offset ..< (offset + count)
        }
        func integer<T: FixedWidthInteger>(_: T.Type) -> Int? {
            guard let range = take(MemoryLayout<T>.size) else { return nil }
            var value: T = 0
            for (shift, byte) in bytes[range].enumerated() {
                value |= T(truncatingIfNeeded: byte) << (8 * shift)
            }
            return Int(exactly: value)
        }
        guard bytes.first == 1 else { return nil }
        offset = 1
        guard let count = integer(UInt32.self) else { return nil }
        var items: [Item] = []
        for _ in 0 ..< count {
            guard let flags = take(1).map({ bytes[$0.lowerBound] }) else { return nil }
            var plain: Data?
            if flags & 1 != 0 {
                guard let length = integer(UInt64.self), let range = take(length) else { return nil }
                plain = Data(bytes[range])
            }
            guard let natives = integer(UInt16.self) else { return nil }
            var forms: [(type: String, data: Data)] = []
            for _ in 0 ..< natives {
                guard let typeLength = integer(UInt16.self), let typeRange = take(typeLength),
                      let type = String(bytes: bytes[typeRange], encoding: .utf8),
                      let length = integer(UInt64.self), let range = take(length) else { return nil }
                forms.append((type, Data(bytes[range])))
            }
            items.append(Item(plain: plain, natives: forms))
        }
        return offset == bytes.count ? items : nil
    }

    private static func append(_ out: inout [UInt8], _ value: some FixedWidthInteger) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { out.append(contentsOf: $0) }
    }
}

public struct ClipEntry: Codable, Equatable, Sendable {
    public var clip: Clipboard.Clip
    public var storage: String
    public var blobKey: Data

    public init(clip: Clipboard.Clip, storage: String, blobKey: Data) {
        self.clip = clip
        self.storage = storage
        self.blobKey = blobKey
    }

    public var key: SealingKey? {
        SealingKey(importing: [UInt8](blobKey))
    }
}

public enum ClipboardOp: Codable, Equatable {
    case front(ClipEntry)
    case tail(ClipEntry)
    case ordered(ClipEntry)
    case set(ClipEntry)
    case replace(old: String, ClipEntry)
    case delete([String])
    case imported(digest: String)

    private struct Wire: Codable {
        var op: String
        var entry: ClipEntry?
        var old: String?
        var ids: [String]?
        var digest: String?
    }

    public init(from decoder: Decoder) throws {
        let wire = try Wire(from: decoder)
        func entry() throws -> ClipEntry {
            guard let entry = wire.entry else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "no entry")) }
            return entry
        }
        switch wire.op {
        case "front": self = try .front(entry())
        case "tail": self = try .tail(entry())
        case "ordered": self = try .ordered(entry())
        case "set": self = try .set(entry())
        case "replace":
            guard let old = wire.old else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "no old")) }
            self = try .replace(old: old, entry())
        case "delete": self = .delete(wire.ids ?? [])
        case "imported": self = .imported(digest: wire.digest ?? "")
        default: throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unknown op"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var wire = Wire(op: "")
        switch self {
        case let .front(entry): wire.op = "front"; wire.entry = entry
        case let .tail(entry): wire.op = "tail"; wire.entry = entry
        case let .ordered(entry): wire.op = "ordered"; wire.entry = entry
        case let .set(entry): wire.op = "set"; wire.entry = entry
        case let .replace(old, entry): wire.op = "replace"; wire.old = old; wire.entry = entry
        case let .delete(ids): wire.op = "delete"; wire.ids = ids
        case let .imported(digest): wire.op = "imported"; wire.digest = digest
        }
        try wire.encode(to: encoder)
    }

    public func storages(of id: String) -> [String] {
        switch self {
        case let .front(entry), let .tail(entry), let .ordered(entry), let .set(entry), let .replace(_, entry):
            entry.clip.id == id ? [entry.storage] : []
        case .delete, .imported: []
        }
    }

    public var storages: [String] {
        switch self {
        case let .front(entry), let .tail(entry), let .ordered(entry), let .set(entry), let .replace(_, entry): [entry.storage]
        case .delete, .imported: []
        }
    }
}

public struct ClipboardIndexState: Equatable {
    public var entries: [ClipEntry] = []
    public var imported: Set<String> = []

    public init(entries: [ClipEntry] = [], imported: Set<String> = []) {
        self.entries = entries
        self.imported = imported
    }

    public mutating func apply(_ op: ClipboardOp) {
        switch op {
        case let .front(entry):
            entries.removeAll { $0.clip.id == entry.clip.id }
            entries.insert(entry, at: 0)
        case let .tail(entry):
            entries.removeAll { $0.clip.id == entry.clip.id }
            entries.append(entry)
        case let .ordered(entry):
            entries.removeAll { $0.clip.id == entry.clip.id }
            let position = entries.firstIndex { $0.clip.created < entry.clip.created } ?? entries.endIndex
            entries.insert(entry, at: position)
        case let .set(entry):
            if let position = entries.firstIndex(where: { $0.clip.id == entry.clip.id }) {
                entries[position] = entry
            }
        case let .replace(old, entry):
            if let position = entries.firstIndex(where: { $0.clip.id == old }) {
                entries[position] = entry
                entries = entries.enumerated().filter { $0.offset == position || $0.element.clip.id != entry.clip.id }
                    .map(\.element)
            }
        case let .delete(ids):
            let gone = Set(ids)
            entries.removeAll { gone.contains($0.clip.id) }
        case let .imported(digest):
            imported.insert(digest)
        }
    }

    private struct Snapshot: Codable {
        var version = 1
        var entries: [ClipEntry]
        var imported: [String]
    }

    public func snapshot() -> [UInt8]? {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(Snapshot(entries: entries, imported: imported.sorted())) else { return nil }
        return [UInt8](data)
    }

    public static func decoding(snapshot bytes: [UInt8]) -> ClipboardIndexState? {
        guard let decoded = try? JSONDecoder().decode(Snapshot.self, from: Data(bytes)), decoded.version == 1 else { return nil }
        return ClipboardIndexState(entries: decoded.entries, imported: Set(decoded.imported))
    }

    public struct Folded {
        public var state: ClipboardIndexState
        public var malformed: Int
        public var records: Int
        public var snapshotBytes: Int
        public var removals: Int
    }

    public static func fold(_ replay: SealedJournal.Replay) -> Folded {
        var state = ClipboardIndexState()
        var malformed = 0
        var snapshotBytes = 0
        if let snapshot = replay.snapshot {
            snapshotBytes = snapshot.bytes.count
            if let decoded = decoding(snapshot: snapshot.bytes) {
                state = decoded
            } else {
                malformed += 1
            }
        }
        let decoder = JSONDecoder()
        var removals = 0
        for record in replay.records {
            guard let op = try? decoder.decode(ClipboardOp.self, from: Data(record.bytes)) else {
                malformed += 1
                continue
            }
            switch op {
            case .delete, .replace: removals += 1
            default: break
            }
            state.apply(op)
        }
        return Folded(state: state, malformed: malformed, records: replay.records.count, snapshotBytes: snapshotBytes,
                      removals: removals)
    }

    public static func encode(_ op: ClipboardOp) -> [UInt8]? {
        (try? JSONEncoder().encode(op)).map { [UInt8]($0) }
    }
}
