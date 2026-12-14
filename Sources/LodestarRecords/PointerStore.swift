import Foundation
import LodestarCore
import Stoic
import StoicStore
import StoicTime

// stoic:allow(unchecked-sendable): `lock` (an NSLock) guards `buffer`, `droppedRecords` and `resolvedInstall` in every method that touches them; `writer` is used only inside `queue`, a serial queue (`write` is private and reached only by `queue.async`, and `migrate` and the closes run in `queue.sync`); every other stored property is a `let`
public final class PointerStore: @unchecked Sendable {
    public static let version: UInt16 = 2
    public static let recordSize = 16
    public static let sampleSize = 6
    public static let magic: [UInt8] = Array("LDP1".utf8)
    public static let flushThreshold = 64
    public static let subdirectory = Paths.pointerFolderName
    static let prefix = "pointer"

    public enum Source: UInt8, Codable, Equatable, Sendable {
        case unknown = 0
        case human = 1
        case lodestar = 2
        case posted = 3
    }

    public enum DeviceKind: UInt8, Codable, Equatable, Sendable {
        case unknown = 0
        case trackpad = 1
        case mouse = 2
    }

    public struct Sample: Equatable, Sendable {
        public var dt: Double
        public var dx: Int
        public var dy: Int
        public init(dt: Double, dx: Int, dy: Int) {
            self.dt = dt
            self.dx = dx
            self.dy = dy
        }
    }

    public enum Record: Equatable, Sendable {
        case reach(start: Date, screen: Int, samples: [Sample], end: Date)
        case motion(start: Date, screen: Int, samples: [Sample], end: Date, held: Bool)
        case wheel(start: Date, samples: [Sample], end: Date, precise: Bool, momentum: Bool,
                   device: DeviceKind, index: Int)
        case click(at: Date, button: Int, source: Source, device: DeviceKind, index: Int,
                   stage: Int, pressure: Double)
        case release(at: Date, button: Int, press: Double)
        case scroll(start: Date, seconds: Double, precise: Bool, momentum: Bool,
                    device: DeviceKind, index: Int)

        var moment: Date {
            switch self {
            case let .reach(start, _, _, _): start
            case let .motion(start, _, _, _, _): start
            case let .wheel(start, _, _, _, _, _, _): start
            case let .click(at, _, _, _, _, _, _): at
            case let .release(at, _, _): at
            case let .scroll(start, _, _, _, _, _): start
            }
        }
    }

    public let directory: URL
    public let ring: Vault.Ring
    private let fileSystem: any FileSystem
    private let writer: DayWriter
    private var droppedRecords = 0
    public var dropped: Int {
        lock.lock(); defer { lock.unlock() }
        return droppedRecords
    }

    private func drop(_ count: Int) {
        lock.lock(); droppedRecords += count; lock.unlock()
    }

    public var installID: String {
        lock.lock(); defer { lock.unlock() }
        if let resolvedInstall {
            return resolvedInstall
        }
        let id = resolveInstall()
        resolvedInstall = id
        return id
    }

    private let resolveInstall: () -> String
    private var resolvedInstall: String?
    public let appVersion: String
    private let calendar: Calendar
    private let queue = DispatchQueue(label: "lodestar.pointer", qos: .utility)
    private var buffer: [(record: Record, roster: [String])] = []
    private let lock = NSLock()

    public init(directory: URL, installID: @autoclosure @escaping () -> String,
                timeZone: TimeZone = .current, appVersion: String = Lodestar.version,
                ring: Vault.Ring, fileSystem: any FileSystem = OwnerOnly.fileSystem)
    {
        self.directory = directory
        self.ring = ring
        self.fileSystem = fileSystem
        writer = DayWriter(prefix: Self.prefix, purpose: DayStore.purpose, directory: directory,
                           ring: ring, fileSystem: fileSystem, wholeLength: Self.wholeLength)
        resolveInstall = installID
        self.appVersion = appVersion
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    public func append(_ record: Record, roster: [String] = []) {
        lock.lock()
        buffer.append((record, roster))
        let due = buffer.count >= Self.flushThreshold
        lock.unlock()
        if due {
            flush()
        }
    }

    public func flush() {
        lock.lock()
        let pending = buffer
        buffer.removeAll()
        lock.unlock()
        guard !pending.isEmpty else { return }
        queue.async { [self] in write(pending) }
    }

    public func discardBuffered() {
        lock.lock()
        buffer.removeAll()
        resolvedInstall = nil
        lock.unlock()
        queue.sync {}
    }

    public func flushSync() {
        flush()
        queue.sync {}
    }

    private func write(_ pending: [(record: Record, roster: [String])]) {
        guard ring.keyring() != nil else {
            drop(pending.count)
            return
        }
        var runs: [(day: String, roster: [String], records: [Record])] = []
        for entry in pending {
            let day = DayFile.day(of: entry.record.moment, calendar: calendar)
            if let last = runs.last, last.day == day, last.roster == entry.roster {
                runs[runs.count - 1].records.append(entry.record)
            } else {
                runs.append((day, entry.roster, [entry.record]))
            }
        }
        var byDay: [String: [DayWriter.Run]] = [:]
        for run in runs {
            var bytes = [UInt8]()
            for record in run.records {
                bytes.append(contentsOf: Self.encode(record))
            }
            byDay[run.day, default: []].append(.init(header: header(for: run.day, roster: run.roster), rows: bytes))
        }
        var newest = ""
        for day in byDay.keys.sorted() {
            switch writer.append(day: day, runs: byDay[day] ?? []) {
            case .written: newest = max(newest, day)
            case .paused: drop(runs.filter { $0.day == day }.reduce(0) { $0 + $1.records.count })
            case .failed: break
            }
        }
        if !newest.isEmpty {
            writer.closeDays(before: newest)
        }
    }

    func header(for day: String, roster: [String]) -> DayFile.Header {
        let start = DayFile.dayStart(of: day, calendar: calendar) ?? Moment.now.date
        return DayFile.Header(
            magic: Self.magic, version: Self.version, recordSize: UInt16(Self.recordSize),
            tzOffset: Int32(calendar.timeZone.secondsFromGMT(for: start)),
            dayStart: UInt64(max(0, start.timeIntervalSince1970 * 1e6)),
            install: installID, appVersion: appVersion, roster: roster, bodyOffset: 0,
        )
    }

    public static func days(in directory: URL, fileSystem: any FileSystem = PosixFileSystem()) -> [String] {
        DayStore.days(prefix: prefix, in: directory, fileSystem: fileSystem)
    }

    public static func records(day: String, in directory: URL, ring: Vault.Ring?,
                               fileSystem: any FileSystem = PosixFileSystem()) -> [Record]
    {
        read(day: day, in: directory, ring: ring, fileSystem: fileSystem).segments.flatMap(\.records)
    }

    public static func read(day: String, in directory: URL, ring: Vault.Ring?,
                            fileSystem: any FileSystem = PosixFileSystem())
        -> (segments: [(header: DayFile.Header, records: [Record])], status: KeyStore.DayStatus)
    {
        let contents = DayStore.read(prefix: prefix, purpose: DayStore.purpose, day: day, in: directory,
                                     ring: ring, fileSystem: fileSystem)
        let segments = contents.segments.compactMap { decode(segment: $0) }
        return (segments, KeyStore.DayStatus(unavailable: contents.unavailable, failures: contents.failures))
    }

    public static func read(url: URL) throws -> (header: DayFile.Header, records: [Record]) {
        let (header, body) = try DayFile.read(url: url)
        guard header.magic == magic else { return (header, []) }
        return (header, decode(body))
    }

    public static func decode(segment bytes: [UInt8]) -> (header: DayFile.Header, records: [Record])? {
        guard let header = DayFile.readHeader(Data(bytes)), bytes.count >= header.bodyOffset else { return nil }
        guard header.magic == magic else { return (header, []) }
        return (header, decode(Array(bytes.dropFirst(header.bodyOffset))))
    }

    public func migrateLegacy() -> RecordMigration {
        queue.sync {
            let outcome = writer.migrate(decodedCount: { Self.decode(segment: $0)?.records.count ?? -1 })
            writer.closeDays(before: DayFile.day(of: Moment.now.date, calendar: calendar))
            return outcome
        }
    }

    public func close() {
        queue.sync { writer.closeAll() }
    }

    static func micros(_ date: Date) -> UInt64 {
        UInt64(max(0, date.timeIntervalSince1970 * 1e6))
    }

    static func date(_ micros: UInt64) -> Date {
        Date(timeIntervalSince1970: Double(micros) / 1e6)
    }

    private static func writeLE(_ value: UInt16, into out: inout [UInt8], at offset: Int) {
        out[offset] = UInt8(truncatingIfNeeded: value)
        out[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    private static func writeLE(_ value: UInt32, into out: inout [UInt8], at offset: Int) {
        out[offset] = UInt8(truncatingIfNeeded: value)
        out[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        out[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        out[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }

    private static func writeLE(_ value: UInt64, into out: inout [UInt8], at offset: Int) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { src in
            for i in 0 ..< 8 {
                out[offset + i] = src[i]
            }
        }
    }

    private static func appendLE(_ value: UInt16, to out: inout [UInt8]) {
        out.append(UInt8(truncatingIfNeeded: value))
        out.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    static func encode(_ record: Record) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: recordSize)
        func stamp(_ date: Date, at offset: Int = 8) {
            writeLE(micros(date), into: &out, at: offset)
        }
        func sampled(_ kind: UInt8, start: Date, samples: [Sample], end: Date) {
            let count = min(samples.count, 65535)
            out.reserveCapacity(recordSize * 2 + count * sampleSize)
            out[0] = kind
            writeLE(UInt16(count), into: &out, at: 2)
            stamp(start)
            for sample in samples.prefix(count) {
                let tenths = UInt16(min(65535, max(0, (sample.dt * 10000).rounded())))
                appendLE(tenths, to: &out)
                appendLE(UInt16(bitPattern: Int16(clamping: sample.dx)), to: &out)
                appendLE(UInt16(bitPattern: Int16(clamping: sample.dy)), to: &out)
            }
            let trailerStart = out.count
            out.append(contentsOf: repeatElement(0, count: recordSize))
            out[trailerStart] = 3
            stamp(end, at: trailerStart + 8)
        }
        switch record {
        case let .reach(start, screen, samples, end):
            out[1] = UInt8(min(255, max(0, screen)))
            sampled(1, start: start, samples: samples, end: end)
        case let .motion(start, screen, samples, end, held):
            out[1] = UInt8(min(255, max(0, screen)))
            out[4] = held ? 1 : 0
            sampled(2, start: start, samples: samples, end: end)
        case let .wheel(start, samples, end, precise, momentum, device, index):
            out[1] = (precise ? 1 : 0) | (momentum ? 2 : 0)
            out[4] = device.rawValue
            out[5] = UInt8(min(255, max(0, index)))
            sampled(7, start: start, samples: samples, end: end)
        case let .click(at, button, source, device, index, stage, pressure):
            out[0] = 4
            out[1] = UInt8(min(255, max(0, button)))
            out[2] = source.rawValue
            out[3] = device.rawValue
            out[4] = UInt8(min(255, max(0, index)))
            out[5] = UInt8(min(255, max(0, stage)))
            writeLE(UInt16(min(65535, max(0, (pressure * 1000).rounded()))), into: &out, at: 6)
            stamp(at)
        case let .release(at, button, press):
            out[0] = 5
            out[1] = UInt8(min(255, max(0, button)))
            writeLE(UInt32(min(Double(UInt32.max), max(0, press * 1e6))), into: &out, at: 4)
            stamp(at)
        case let .scroll(start, seconds, precise, momentum, device, index):
            out[0] = 6
            out[1] = (precise ? 1 : 0) | (momentum ? 2 : 0)
            out[2] = device.rawValue
            out[3] = UInt8(min(255, max(0, index)))
            writeLE(UInt32(min(Double(UInt32.max), max(0, seconds * 1000))), into: &out, at: 4)
            stamp(start)
        }
        return out
    }

    static let sampledKinds: Set<UInt8> = [1, 2, 7]

    static func wholeLength(_ bytes: [UInt8]) -> Int {
        var offset = 0
        while offset + recordSize <= bytes.count {
            guard sampledKinds.contains(bytes[offset]) else {
                offset += recordSize
                continue
            }
            let count = Int(bytes[offset + 2]) | Int(bytes[offset + 3]) << 8
            let next = offset + recordSize + count * sampleSize
            guard next <= bytes.count else { return offset }
            offset = next
            if offset < bytes.count, bytes[offset] == 3 {
                guard offset + recordSize <= bytes.count else { return offset }
                offset += recordSize
            }
        }
        return offset
    }

    static func decode(_ bytes: [UInt8]) -> [Record] {
        var out: [Record] = []
        var offset = 0
        let total = bytes.count
        while offset + recordSize <= total {
            let stamp = date(DayFile.readLE(bytes, offset + 8, UInt64.self))
            let kind = bytes[offset]
            switch kind {
            case 1, 2, 7:
                let count = Int(DayFile.readLE(bytes, offset + 2, UInt16.self))
                let body = offset + recordSize
                let bodyEnd = body + count * sampleSize
                guard bodyEnd <= total else { return out }
                var samples: [Sample] = []
                samples.reserveCapacity(count)
                var dtTotal = 0.0
                for i in 0 ..< count {
                    let s = body + i * sampleSize
                    let dt = Double(DayFile.readLE(bytes, s, UInt16.self)) / 10000
                    dtTotal += dt
                    samples.append(Sample(
                        dt: dt,
                        dx: Int(Int16(bitPattern: DayFile.readLE(bytes, s + 2, UInt16.self))),
                        dy: Int(Int16(bitPattern: DayFile.readLE(bytes, s + 4, UInt16.self))),
                    ))
                }
                var end = stamp.addingTimeInterval(dtTotal)
                var next = bodyEnd
                if next + recordSize <= total, bytes[next] == 3 {
                    end = date(DayFile.readLE(bytes, next + 8, UInt64.self))
                    next += recordSize
                }
                switch kind {
                case 2:
                    out.append(.motion(start: stamp, screen: Int(bytes[offset + 1]), samples: samples, end: end, held: bytes[offset + 4] & 1 != 0))
                case 7:
                    out.append(.wheel(start: stamp, samples: samples, end: end,
                                      precise: bytes[offset + 1] & 1 != 0, momentum: bytes[offset + 1] & 2 != 0,
                                      device: DeviceKind(rawValue: bytes[offset + 4]) ?? .unknown, index: Int(bytes[offset + 5])))
                default:
                    out.append(.reach(start: stamp, screen: Int(bytes[offset + 1]), samples: samples, end: end))
                }
                offset = next
            case 4:
                out.append(.click(at: stamp, button: Int(bytes[offset + 1]),
                                  source: Source(rawValue: bytes[offset + 2]) ?? .unknown,
                                  device: DeviceKind(rawValue: bytes[offset + 3]) ?? .unknown,
                                  index: Int(bytes[offset + 4]), stage: Int(bytes[offset + 5]),
                                  pressure: Double(DayFile.readLE(bytes, offset + 6, UInt16.self)) / 1000))
                offset += recordSize
            case 5:
                out.append(.release(at: stamp, button: Int(bytes[offset + 1]),
                                    press: Double(DayFile.readLE(bytes, offset + 4, UInt32.self)) / 1e6))
                offset += recordSize
            case 6:
                out.append(.scroll(start: stamp,
                                   seconds: Double(DayFile.readLE(bytes, offset + 4, UInt32.self)) / 1000,
                                   precise: bytes[offset + 1] & 1 != 0, momentum: bytes[offset + 1] & 2 != 0,
                                   device: DeviceKind(rawValue: bytes[offset + 2]) ?? .unknown,
                                   index: Int(bytes[offset + 3])))
                offset += recordSize
            default:
                offset += recordSize
            }
        }
        return out
    }
}
