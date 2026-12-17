import Darwin
import Foundation
import LodestarCore
import LodestarRecords
import Stoic
import StoicProcess
import StoicSealed
import StoicTime
import Synchronization

func runMemory(_ args: inout [String], rollup: Bool, coach: Bool = false) {
    var events = rollup ? 350_000 : 220_000
    var legacy = false
    var index = 0
    while index < args.count {
        switch args[index] {
        case "--events": index += 1; events = Int(args[index]) ?? events
        case "--legacy": legacy = true
        default: break
        }
        index += 1
    }
    let started = ContinuousClock.now
    func say(_ text: String) {
        let (current, peak) = MemoryProbe.footprint()
        FileHandle.standardError.write(Data(String(
            format: "%6.1fs footprint %d MB interval-peak %d MB  %@\n", started.secondsElapsed,
            current >> 20, peak >> 20, text,
        ).utf8))
    }

    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("lodestar-memprobe-\(getpid())", isDirectory: true)
    func removeScratch() {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            fputs("probe: could not remove \(directory.path): \(error)\n", stderr)
        }
    }
    defer { removeScratch() }
    // exit runs no defer, so a failure removes the folder first.
    func fail(_ why: String) -> Never {
        fputs("probe: \(why)\n", stderr)
        removeScratch()
        exit(1)
    }
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
        fail("could not make \(directory.path): \(error)")
    }

    let writer = Command((Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).path,
                         ["memory-prepare", "--dir", directory.path, "--events", "\(events)",
                          "--span-days", rollup ? "395" : "80", "--rotate"] + (rollup ? ["--health"] : []),
                         environment: Programs.environment, output: .inherit, errors: .inherit)
    let written: ProcessResult
    switch Programs.runBlocking(writer, timeout: .seconds(1800)) {
    case let .success(result): written = result
    case let .failure(error): fail("could not start the writer: \(error)")
    }
    guard written.succeeded, let key = MemoryProbe.readKey(in: directory) else {
        fail(written.timedOut ? "the writer did not finish in half an hour" : "the writer did not finish")
    }
    let vault = Vault(custody: InMemoryKeyCustody(key), directory: directory)
    let store = ObservationStore(file: directory.appendingPathComponent(RecordFiles.observationsFile), vault: vault)
    let now = Moment.now.date
    say("written \(events) events, by the child")

    MemoryProbe.letGo()
    let baseline = MemoryProbe.footprint().current
    MemoryProbe.restartPeak()
    say("baseline")

    var detail = ""
    var held: [ObservationEvent] = []
    if coach {
        held = store.log.snapshot(days: EventLog.advisorWindowDays)
        detail = "\"held\":\(held.count)"
    } else if rollup {
        let ring = vault.ring(.logbook)
        let file = store.rollupFile
        if legacy {
            let outcome = Rollup.roll(events: store.allEvents(), file: file, ring: ring, now: now)
            detail = "\"archived\":\(outcome.added.count)"
        } else {
            let outcome = store.roll(now: now)
            detail = "\"archived\":\(outcome.added.count)"
        }
    } else if legacy {
        let all = store.log.snapshot(days: EventLog.advisorWindowDays)
        let tuning = NextApp.tune(events: all)
        let scores = NextApp.evaluate(events: all, tuning: tuning)
        var seeded = NextApp(tuning: tuning)
        for event in all.filter({ $0.kind == .focus }).sorted(by: { $0.t < $1.t }) {
            if let app = event.app {
                seeded.observe(app)
            }
        }
        detail = "\"switches\":\(scores.first?.switches ?? 0),\"history\":\(seeded.history.count)"
    } else {
        let learned = NextApp.seed(from: store.log, retune: true, current: NextApp.Tuning())
        detail = "\"switches\":\(learned.scores.first?.switches ?? 0),\"history\":\(learned.model.history.count)"
    }
    let (after, peak) = MemoryProbe.footprint()
    say("done \(held.count)")
    print("RESULT {\"mode\":\"\(coach ? "coach" : rollup ? "rollup" : "seed")\",\"path\":\"\(coach ? "whole" : legacy ? "legacy" : "stream")\","
        + "\"events\":\(events),\"baseline\":\(baseline),\"peak\":\(max(peak, baseline)),\"after\":\(after),"
        + "\"stride\":\(MemoryLayout<ObservationEvent>.stride),\(detail)}")
}

func runMemoryPrepare(_ args: inout [String]) {
    var directory: URL?
    var events = 0
    var spanDays = 80.0
    var rotate = false
    var health = false
    var index = 0
    while index < args.count {
        switch args[index] {
        case "--health": health = true
        case "--dir": index += 1; directory = URL(fileURLWithPath: args[index], isDirectory: true)
        case "--events": index += 1; events = Int(args[index]) ?? events
        case "--span-days": index += 1; spanDays = Double(args[index]) ?? spanDays
        case "--rotate": rotate = true
        default: break
        }
        index += 1
    }
    guard let directory else { fputs("probe: memory-prepare needs --dir\n", stderr); exit(2) }
    let custody = InMemoryKeyCustody()
    let vault = Vault(custody: custody, directory: directory)
    let store = ObservationStore(file: directory.appendingPathComponent(RecordFiles.observationsFile), vault: vault)
    let now = Moment.now.date
    MemoryProbe.write(events: events, spanDays: spanDays, now: now, store: store, health: health)
    if rotate {
        store.log.compact(now: now)
        store.healthLog.compact(now: now)
    }
    store.log.close()
    store.healthLog.close()
    MemoryProbe.writeKey(custody, in: directory)
}

enum MemoryProbe {
    static func writeKey(_ custody: InMemoryKeyCustody, in directory: URL) {
        var items: [String: String] = [:]
        for name in custody.names {
            items[name] = (custody.contents(of: name) ?? []).map { String(format: "%02x", $0) }.joined()
        }
        do {
            try JSONEncoder().encode(items).write(to: directory.appendingPathComponent("memprobe-key.json"))
        } catch {
            fputs("probe: could not write the key: \(error)\n", stderr)
        }
    }

    static func readKey(in directory: URL) -> [String: [UInt8]]? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("memprobe-key.json")),
              let items = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        return items.mapValues { hex in
            stride(from: 0, to: hex.count, by: 2).compactMap { offset in
                let start = hex.index(hex.startIndex, offsetBy: offset)
                return UInt8(hex[start ..< hex.index(start, offsetBy: 2)], radix: 16)
            }
        }
    }

    static func footprint() -> (current: UInt64, peak: UInt64) {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        guard status == 0 else { return (0, 0) }
        return (info.ri_phys_footprint, peakRestarted.withLock { $0 } ? info.ri_interval_max_phys_footprint : info.ri_lifetime_max_phys_footprint)
    }

    private static let peakRestarted = Mutex(false)

    /// proc_reset_footprint_interval is exported by libproc but not declared in its header.
    static func restartPeak() {
        typealias Reset = @convention(c) (Int32) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "proc_reset_footprint_interval") else { return }
        let reset = unsafeBitCast(symbol, to: Reset.self)(getpid()) == 0
        peakRestarted.withLock { $0 = reset }
    }

    static func letGo() {
        for _ in 0 ..< 3 {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    static func write(events: Int, spanDays: Double, now: Date, store: ObservationStore, health: Bool) {
        let apps = ["Brave Browser", "T3 Code (Beta)", "Rex Beta", "Claude", "Finder", "Mail", "Messages", "Notes"]
        let span = spanDays * 86400
        var batch = 0
        for i in 0 ..< events {
            let t = now.addingTimeInterval(-Double(events - i) * span / Double(events))
            var event = ObservationEvent(t: t, kind: i % 5 < 2 ? .focus : (health ? .pulse : .chain))
            if event.kind == .focus || event.kind == .chain {
                if event.kind == .focus {
                    event.app = apps[i % apps.count]
                }
                event.source = "chain"
                event.chain = ["a", "b"]
                event.gaps = [0.12, 0.2]
                store.log.append(event)
            } else {
                event.keys = 120 + i % 50
                event.backspaces = 4
                event.clicks = 3
                event.activeMinutes = 1
                event.ikN = 100
                event.ikSum = 18.2
                event.ikSumSq = 4.1
                event.holdN = 100
                event.holdSum = 9.1
                event.holdSumSq = 0.9
                event.keyboards = ["Adv360"]
                event.roles = ["text": 3, "code": 1]
                store.healthLog.append(event)
            }
            batch += 1
            if batch == 2000 {
                store.log.flush()
                store.healthLog.flush()
                batch = 0
            }
        }
        store.log.flush()
        store.healthLog.flush()
    }
}
