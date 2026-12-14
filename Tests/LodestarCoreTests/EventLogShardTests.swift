@testable import LodestarRecords
import StoicSealed
import StoicStore
import XCTest

final class EventLogShardTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-shards-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory,
                                                 withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private var ring: Vault.Ring {
        SealedFixture.vault(directory).ring(.logbook)
    }

    private func sealed(_ url: URL) -> URL {
        URL(fileURLWithPath: LineStore.journalPath(forPlaintext: url))
    }

    private func makeLog() -> EventLog {
        SealedFixture.eventLog(directory.appendingPathComponent("events.jsonl"))
    }

    private func event(at date: Date) -> ObservationEvent {
        var event = ObservationEvent(t: date, kind: .verb)
        event.verb = "graph"
        return event
    }

    private func day(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        return formatter.date(from: iso)!
    }

    func testCompactionMovesClosedMonthsIntoShards() {
        let log = makeLog()
        let july = day("2026-07-10T12:00:00Z")
        let august = day("2026-08-10T12:00:00Z")
        let september = day("2026-09-05T12:00:00Z")
        for d in [july, august, september] {
            log.append(event(at: d))
        }
        log.flush()
        log.compact(now: september)

        XCTAssertEqual(EventLog.read(file: log.file, ring: ring).count, 1,
                       "the live file keeps only the open month")
        XCTAssertEqual(EventLog.read(file: log.shardFile(for: "2026-07"), ring: ring).count, 1)
        XCTAssertEqual(EventLog.read(file: log.shardFile(for: "2026-08"), ring: ring).count, 1)
        XCTAssertEqual(log.readAll().map(\.t), [july, august, september],
                       "the whole ring reads back, oldest first")
    }

    func testCompactionCarriesLinesItCannotDecode() throws {
        let log = makeLog()
        let august = day("2026-08-10T12:00:00Z").timeIntervalSince1970
        let september = day("2026-09-05T12:00:00Z")
        let unknownKind = #"{"kind":"assist","t":\#(august),"job":"guard"}"#
        let unknownField = #"{"kind":"verb","t":\#(august),"verb":"graph","novel":7}"#
        let unstamped = #"{"kind":"verb","verb":"graph"}"#
        let lines = [unknownKind, unknownField, unstamped].joined(separator: "\n") + "\n"
        try Data(lines.utf8).write(to: log.file)
        log.compact(now: september)

        func text(_ url: URL) -> String {
            String(decoding: LineStore.read(plaintext: url, ring: ring, fileSystem: PosixFileSystem()).bytes, as: UTF8.self)
        }
        let shard = text(log.shardFile(for: "2026-08"))
        XCTAssertTrue(shard.contains(unknownKind), "an unknown kind survives the month closing")
        XCTAssertTrue(shard.contains(unknownField), "an unknown field survives, byte for byte")
        let live = text(log.file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.file.path), "the plaintext was taken in and removed")
        XCTAssertTrue(live.contains(unstamped), "a line with no stamp is kept, never dropped")
    }

    func testShardsAccumulateAcrossCompactions() {
        let log = makeLog()
        let now = day("2026-09-05T12:00:00Z")
        log.append(event(at: day("2026-08-01T12:00:00Z")))
        log.flush()
        log.compact(now: now)
        log.append(event(at: day("2026-08-20T12:00:00Z")))
        log.flush()
        log.compact(now: now)
        XCTAssertEqual(EventLog.read(file: log.shardFile(for: "2026-08"), ring: ring).count, 2,
                       "a month that closes across compactions accumulates")
    }

    private func pulse(at date: Date) -> ObservationEvent {
        var event = ObservationEvent(t: date, kind: .pulse)
        event.keys = 10
        event.holdN = 10
        event.holdSum = 0.9
        return event
    }

    func testTheBoundRetiresTheOldestShardAndArchivesItsHealth() {
        let log = makeLog()
        let now = day("2026-09-05T12:00:00Z")
        log.append(event(at: day("2026-06-10T12:00:00Z")))
        log.append(pulse(at: day("2026-06-10T12:15:00Z")))
        log.append(event(at: day("2026-07-10T12:00:00Z")))
        log.append(event(at: day("2026-09-01T12:00:00Z")))
        log.flush()
        log.compact(now: now)
        let june = log.shardFile(for: "2026-06")
        let july = log.shardFile(for: "2026-07")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealed(june).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealed(july).path))
        func size(_ url: URL) -> Int64 {
            let journal = sealed(url).path
            return [journal, journal + ".snapshot"].reduce(Int64(0)) {
                $0 + (((try? FileManager.default.attributesOfItem(atPath: $1))?[.size] as? NSNumber)?.int64Value ?? 0)
            }
        }
        log.behavioralBound = size(july) + size(log.file)
        log.compact(now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealed(june).path), "the oldest month retired")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealed(july).path), "and only the oldest")
        XCTAssertEqual(log.readAll().count, 2)
        let archived = EventLog.healthArchive(month: "2026-06", beside: log.file, ring: SealedFixture.vault(directory).ring(.health))
        XCTAssertEqual(archived.map(\.kind), [.pulse])
        XCTAssertEqual(archived.first?.holdN, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: log.sealedHealthArchiveFile(for: "2026-06").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.sealedHealthArchiveFile(for: "2026-07").path),
                       "a month still in the ring has no archive yet")
    }

    func testAgeAloneRetiresNothing() {
        let log = makeLog()
        let now = day("2026-09-05T12:00:00Z")
        log.append(event(at: day("2024-06-10T12:00:00Z")))
        log.append(event(at: day("2026-08-10T12:00:00Z")))
        log.flush()
        log.compact(now: now)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealed(log.shardFile(for: "2024-06")).path))
        XCTAssertEqual(log.readAll().count, 2)
    }

    func testRecentBoundsTheRead() {
        let log = makeLog()
        let now = day("2026-09-05T12:00:00Z")
        log.append(event(at: day("2026-01-10T12:00:00Z")))
        log.append(event(at: day("2026-08-20T12:00:00Z")))
        log.append(event(at: day("2026-09-01T12:00:00Z")))
        log.flush()
        log.compact(now: now)
        XCTAssertEqual(log.recent(days: 90, now: now).count, 2)
        XCTAssertEqual(log.snapshot(days: 90, now: now).count, 2)
        XCTAssertEqual(log.snapshot(now: now).count, 3, "nil days reads everything")
    }

    func testClearTakesTheShardsToo() {
        let log = makeLog()
        let now = day("2026-09-05T12:00:00Z")
        log.append(event(at: day("2026-07-10T12:00:00Z")))
        log.flush()
        log.compact(now: now)
        log.clear()
        XCTAssertTrue(log.readAll().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealed(log.shardFile(for: "2026-07")).path))
    }

    private func keep(_ url: URL) -> [String: Data?] {
        let journal = sealed(url).path
        var copies: [String: Data?] = [:]
        for path in [url.path, journal, journal + ".snapshot"] {
            copies[path] = FileManager.default.contents(atPath: path)
        }
        return copies
    }

    private func put(_ copies: [String: Data?]) {
        for (path, bytes) in copies {
            try? FileManager.default.removeItem(atPath: path)
            if let bytes {
                FileManager.default.createFile(atPath: path, contents: bytes)
            }
        }
    }

    func testARotationCutShortBeforeTheLiveRewriteMovesNothingTwice() {
        let now = day("2026-09-05T12:00:00Z")
        let log = makeLog()
        log.append(event(at: day("2026-08-10T12:00:00Z")))
        log.append(event(at: day("2026-08-11T12:00:00Z")))
        log.append(event(at: now))
        log.flush()
        let beforeRewrite = keep(log.file)
        log.compact(now: now)
        put(beforeRewrite)

        let relaunched = makeLog()
        relaunched.compact(now: now)
        XCTAssertEqual(EventLog.read(file: relaunched.shardFile(for: "2026-08"), ring: ring).count, 2,
                       "the month's lines land in its shard once")
        XCTAssertEqual(EventLog.read(file: relaunched.file, ring: ring).count, 1)
        XCTAssertEqual(relaunched.readAll().count, 3)
    }

    func testARetirementCutShortBeforeTheShardIsRemovedArchivesItsHealthOnce() {
        let log = makeLog()
        let now = day("2026-09-05T12:00:00Z")
        log.append(pulse(at: day("2026-06-10T12:15:00Z")))
        log.append(event(at: day("2026-07-10T12:00:00Z")))
        log.append(event(at: day("2026-09-01T12:00:00Z")))
        log.flush()
        log.compact(now: now)
        let june = log.shardFile(for: "2026-06")
        let beforeRemoval = keep(june)
        log.behavioralBound = 1
        log.compact(now: now)
        put(beforeRemoval)

        let relaunched = makeLog()
        relaunched.behavioralBound = 1
        relaunched.compact(now: now)
        let archived = EventLog.healthArchive(month: "2026-06", beside: log.file, ring: SealedFixture.vault(directory).ring(.health))
        XCTAssertEqual(archived.map(\.kind), [.pulse], "the month's health is archived once")
    }

    func testShardMonthParsing() {
        XCTAssertEqual(EventLog.shardMonth(
            of: directory.appendingPathComponent("events-2026-08.jsonl"),
        ), "2026-08")
        XCTAssertNil(EventLog.shardMonth(
            of: directory.appendingPathComponent("events.jsonl"),
        ))
        XCTAssertNil(EventLog.shardMonth(
            of: directory.appendingPathComponent("events-backup.jsonl"),
        ))
    }
}
