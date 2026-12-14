import Foundation
import LodestarCore
import Stoic
import StoicStore
import StoicTime

// stoic:allow(unchecked-sendable): `lock` (an NSLock) guards `buffer`, `droppedPresses` and `resolvedInstall` in every method that touches them; `writer` is used only inside `queue`, a serial queue (`write` is private and reached only by `queue.async`, and `migrate` and the closes run in `queue.sync`); every other stored property is a `let`
public final class KeyStore: @unchecked Sendable {
    public static let version: UInt16 = 2
    public static let recordSize = 24
    public static let legacyRecordSize = 16
    public static let headerSize = DayFile.fixedHeaderSize
    public static let magic: [UInt8] = Array("LDK1".utf8)
    public static let dayStartHour = DayFile.dayStartHour
    public static let unknownHold = UInt32.max
    public static let flushThreshold = 256
    public static let subdirectory = Paths.keysFolderName
    static let prefix = "keys"

    public let directory: URL
    public let ring: Vault.Ring
    private let fileSystem: any FileSystem
    private let writer: DayWriter
    private var droppedPresses = 0
    public var dropped: Int {
        lock.lock(); defer { lock.unlock() }
        return droppedPresses
    }

    private func drop(_ count: Int) {
        lock.lock(); droppedPresses += count; lock.unlock()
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
    private let queue = DispatchQueue(label: "lodestar.keys", qos: .utility)
    private var buffer: [(press: KeyPress, roster: [String])] = []
    private let lock = NSLock()

    public init(directory: URL, installID: @autoclosure @escaping () -> String,
                timeZone: TimeZone = .current, appVersion: String = Lodestar.version,
                ring: Vault.Ring, fileSystem: any FileSystem = OwnerOnly.fileSystem)
    {
        self.directory = directory
        self.ring = ring
        self.fileSystem = fileSystem
        writer = DayWriter(prefix: Self.prefix, purpose: DayStore.purpose, directory: directory,
                           ring: ring, fileSystem: fileSystem)
        resolveInstall = installID
        self.appVersion = appVersion
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    public func append(_ press: KeyPress, roster: [String] = []) {
        lock.lock()
        buffer.append((press, roster))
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

    private func write(_ pending: [(press: KeyPress, roster: [String])]) {
        guard ring.keyring() != nil else {
            drop(pending.count)
            return
        }
        var runs: [(day: String, roster: [String], rows: [KeyPress])] = []
        for entry in pending.sorted(by: { $0.press.down < $1.press.down }) {
            let day = Self.day(of: entry.press.down, calendar: calendar)
            if let last = runs.last, last.day == day, last.roster == entry.roster {
                runs[runs.count - 1].rows.append(entry.press)
            } else {
                runs.append((day, entry.roster, [entry.press]))
            }
        }
        var byDay: [String: [DayWriter.Run]] = [:]
        for run in runs {
            var records = [UInt8]()
            for row in run.rows {
                records.append(contentsOf: Self.encode(row))
            }
            byDay[run.day, default: []].append(.init(header: header(for: run.day, roster: run.roster), rows: records))
        }
        var newest = ""
        for day in byDay.keys.sorted() {
            switch writer.append(day: day, runs: byDay[day] ?? []) {
            case .written: newest = max(newest, day)
            case .paused: drop(runs.filter { $0.day == day }.reduce(0) { $0 + $1.rows.count })
            case .failed: break
            }
        }
        if !newest.isEmpty {
            writer.closeDays(before: newest)
        }
    }

    func header(for day: String, roster: [String]) -> DayFile.Header {
        let start = Self.dayStart(of: day, calendar: calendar) ?? Moment.now.date
        return DayFile.Header(
            magic: Self.magic, version: Self.version, recordSize: UInt16(Self.recordSize),
            tzOffset: Int32(calendar.timeZone.secondsFromGMT(for: start)),
            dayStart: UInt64(max(0, start.timeIntervalSince1970 * 1e6)),
            install: installID, appVersion: appVersion, roster: roster,
            bodyOffset: 0,
        )
    }

    public struct DayStatus: Equatable {
        public var unavailable = false
        public var failures = 0
        public var clean: Bool {
            !unavailable && failures == 0
        }
    }

    public static func days(in directory: URL, fileSystem: any FileSystem = PosixFileSystem()) -> [String] {
        DayStore.days(prefix: prefix, in: directory, fileSystem: fileSystem)
    }

    public static func presses(day: String, in directory: URL, ring: Vault.Ring?,
                               fileSystem: any FileSystem = PosixFileSystem()) -> [KeyPress]
    {
        read(day: day, in: directory, ring: ring, fileSystem: fileSystem).segments
            .flatMap(\.presses).sorted { $0.down < $1.down }
    }

    public static func segments(day: String, in directory: URL, ring: Vault.Ring?,
                                fileSystem: any FileSystem = PosixFileSystem())
        -> [(header: DayFile.Header, presses: [KeyPress])]
    {
        read(day: day, in: directory, ring: ring, fileSystem: fileSystem).segments
    }

    public static func read(day: String, in directory: URL, ring: Vault.Ring?,
                            fileSystem: any FileSystem = PosixFileSystem())
        -> (segments: [(header: DayFile.Header, presses: [KeyPress])], status: DayStatus)
    {
        let contents = DayStore.read(prefix: prefix, purpose: DayStore.purpose, day: day, in: directory,
                                     ring: ring, fileSystem: fileSystem)
        let segments = contents.segments.compactMap { decode(segment: $0) }
        return (segments, DayStatus(unavailable: contents.unavailable, failures: contents.failures))
    }

    public static func read(url: URL) throws -> (header: DayFile.Header, presses: [KeyPress]) {
        let (header, body) = try DayFile.read(url: url)
        return (header, rows(header: header, body: body))
    }

    public static func decode(segment bytes: [UInt8]) -> (header: DayFile.Header, presses: [KeyPress])? {
        guard let header = DayFile.readHeader(Data(bytes)), bytes.count >= header.bodyOffset else { return nil }
        return (header, rows(header: header, body: Array(bytes.dropFirst(header.bodyOffset))))
    }

    private static func rows(header: DayFile.Header, body: [UInt8]) -> [KeyPress] {
        guard header.magic == magic else { return [] }
        let size = Int(header.recordSize)
        guard size >= legacyRecordSize else { return [] }
        let count = body.count / size
        var out: [KeyPress] = []
        out.reserveCapacity(count)
        for i in 0 ..< count {
            out.append(decode(Array(body[(i * size) ..< ((i + 1) * size)])))
        }
        return out.sorted { $0.down < $1.down }
    }

    public func migrateLegacy() -> RecordMigration {
        queue.sync {
            let outcome = writer.migrate(decodedCount: { Self.decode(segment: $0)?.presses.count ?? -1 })
            writer.closeDays(before: Self.day(of: Moment.now.date, calendar: calendar))
            return outcome
        }
    }

    public func close() {
        queue.sync { writer.closeAll() }
    }

    static func encode(_ press: KeyPress) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(recordSize)
        let micros = UInt64(max(0, press.down.timeIntervalSince1970 * 1e6))
        out.append(contentsOf: DayFile.leBytes(micros))
        let hold: UInt32 = press.hold.map { UInt32(min(Double(UInt32.max - 1), max(0, $0 * 1e6))) } ?? unknownHold
        out.append(contentsOf: DayFile.leBytes(hold))
        out.append(press.hand.rawValue)
        out.append(press.kind.rawValue)
        var flags: UInt8 = 0
        if press.shift {
            flags |= 1
        }
        if press.chord {
            flags |= 2
        }
        if press.gesture {
            flags |= 4
        }
        if press.lens {
            flags |= 8
        }
        if press.repeated {
            flags |= 16
        }
        if press.armed {
            flags |= 32
        }
        out.append(flags)
        out.append(UInt8(min(255, max(0, press.keyboardType))))
        out.append(press.finger.rawValue)
        out.append(press.modifiers.rawValue)
        out.append(contentsOf: DayFile.leBytes(UInt16(min(65535, max(0, press.struck)))))
        out.append(UInt8(min(255, max(0, press.keyboard))))
        out.append(press.lid ? 1 : 0)
        out.append(contentsOf: [0, 0])
        return out
    }

    static func decode(_ bytes: [UInt8]) -> KeyPress {
        let micros = DayFile.readLE(bytes, 0, UInt64.self)
        let hold = DayFile.readLE(bytes, 8, UInt32.self)
        let flags = bytes[14]
        var press = KeyPress(
            down: Date(timeIntervalSince1970: Double(micros) / 1e6),
            hold: hold == unknownHold ? nil : Double(hold) / 1e6,
            hand: Keys.Hand(rawValue: bytes[12]) ?? .other,
            kind: Keys.Kind(rawValue: bytes[13]) ?? .other,
            shift: flags & 1 != 0, chord: flags & 2 != 0, gesture: flags & 4 != 0,
            lens: flags & 8 != 0, repeated: flags & 16 != 0,
            keyboardType: Int(bytes[15]), armed: flags & 32 != 0,
        )
        guard bytes.count >= recordSize else { return press }
        press.finger = Keys.Finger(rawValue: bytes[16]) ?? .unknown
        press.modifiers = Keys.Modifiers(rawValue: bytes[17])
        press.struck = Int(DayFile.readLE(bytes, 18, UInt16.self))
        press.keyboard = Int(bytes[20])
        press.lid = bytes[21] & 1 != 0
        return press
    }

    public static func day(of date: Date, calendar: Calendar) -> String {
        DayFile.day(of: date, calendar: calendar)
    }

    public static func dayStart(of day: String, calendar: Calendar) -> Date? {
        DayFile.dayStart(of: day, calendar: calendar)
    }

    public static func url(for day: String, in directory: URL, compressed: Bool = false) -> URL {
        DayFile.url(prefix: prefix, day: day, in: directory, compressed: compressed)
    }
}
