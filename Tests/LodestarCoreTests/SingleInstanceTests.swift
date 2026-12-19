@testable import LodestarCore
import Stoic
import StoicStore
import XCTest

final class SingleInstanceTests: XCTestCase {
    private final class Machine: InstanceProcesses, @unchecked Sendable {
        private let lock = NSLock()
        private var table: [Int32: ProcessIdentity] = [:]
        private var asked: [Int32] = []
        private var time = Date(timeIntervalSince1970: 1_000_000)
        private var pauses = 0
        var onTerminate: ((Int32) -> Void)?
        var onPause: ((Int) -> Void)?

        func run(_ pid: Int32, started: Int64, name: String = "lodestar") {
            lock.withLock { table[pid] = ProcessIdentity(started: started, name: name) }
        }

        func exit(_ pid: Int32) {
            lock.withLock { table[pid] = nil }
        }

        var asks: [Int32] {
            lock.withLock { asked }
        }

        var waited: TimeInterval {
            lock.withLock { time.timeIntervalSince1970 - 1_000_000 }
        }

        func isAlive(_ pid: Int32) -> Bool {
            lock.withLock { table[pid] != nil }
        }

        func identity(of pid: Int32) -> ProcessIdentity? {
            lock.withLock { table[pid] }
        }

        func terminate(_ pid: Int32) {
            lock.withLock { asked.append(pid) }
            onTerminate?(pid)
        }

        var clock: BlockingClock {
            BlockingClock(now: { [self] in lock.withLock { .seconds(time.timeIntervalSince1970) } }, pause: { [self] pause in
                let count: Int = lock.withLock {
                    time = time.addingTimeInterval(Double(pause.components.seconds)
                        + Double(pause.components.attoseconds) / 1e18)
                    pauses += 1
                    return pauses
                }
                onPause?(count)
            })
        }
    }

    private var folder: URL!
    private var files: SingleInstance.Files!
    private let me: Int32 = 500
    private let myStart: Int64 = 5_000_000_000

    override func setUpWithError() throws {
        folder = try instanceFolder()
        files = .init(lock: folder.appendingPathComponent("data/lodestar.lock"),
                      pid: folder.appendingPathComponent("config/lodestar.pid"))
        try FileManager.default.createDirectory(at: files.pid.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    private func machine() -> Machine {
        let machine = Machine()
        machine.run(me, started: myStart)
        return machine
    }

    private func instance(_ machine: Machine) -> SingleInstance {
        let copy = SingleInstance(files: files, selfPid: me, processes: machine, clock: machine.clock)
        addTeardownBlock { copy.release() }
        return copy
    }

    private func pidFile() -> String? {
        try? String(contentsOf: files.pid, encoding: .utf8)
    }

    private func holding(record: String?) throws -> FileLock {
        try FileManager.default.createDirectory(at: files.lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        let other = FileLock(path: files.lock.path, fileSystem: OwnerOnly.fileSystem)
        XCTAssertTrue(try other.tryAcquire())
        if let record {
            try record.write(to: files.lock, atomically: false, encoding: .utf8)
        }
        return other
    }

    private func recordText(_ pid: Int32, _ started: Int64) -> String {
        "\(pid) \(started)\n"
    }

    private func pidFile(naming pid: Int32, writtenMicros written: Int64) throws {
        try "\(pid)".write(to: files.pid, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: Double(written) / 1_000_000)], ofItemAtPath: files.pid.path,
        )
    }

    func testFirstLaunchTakesTheLockAsksNobodyAndWritesBothFiles() throws {
        let machine = machine()
        let copy = instance(machine)
        let outcome = copy.takeOver()
        XCTAssertEqual(outcome, SingleInstance.Outcome(holdsLock: true))
        XCTAssertTrue(copy.holdsLock)
        XCTAssertEqual(machine.asks, [])
        XCTAssertEqual(pidFile(), "500", "the pid file is the bare pid, as the watchdog reads it")
        let record = try XCTUnwrap(try String(contentsOf: files.lock, encoding: .utf8))
        XCTAssertEqual(record.split(whereSeparator: \.isWhitespace).map(String.init), ["500", "\(myStart)"],
                       "and the lock file says who holds it, and when that process began")
    }

    func testTheLockFileIsOwnerOnlyInAFolderMadeForIt() throws {
        let copy = instance(machine())
        copy.takeOver()
        let mode = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: files.lock.path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode & 0o777, 0o600)
        let folderMode = try XCTUnwrap(
            try FileManager.default.attributesOfItem(atPath: files.lock.deletingLastPathComponent().path)[.posixPermissions] as? Int,
        )
        XCTAssertEqual(folderMode & 0o077, 0, "nobody else can reach it")
    }

    func testTheLockFileIsNeverRemovedAndTheLockLetsGoOnlyWhenTheHolderDoes() throws {
        let copy = instance(machine())
        copy.takeOver()
        let other = FileLock(path: files.lock.path, fileSystem: OwnerOnly.fileSystem)
        XCTAssertFalse(try other.tryAcquire(), "held while the copy lives")
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.lock.path))
        copy.release()
        XCTAssertTrue(try other.tryAcquire(), "the kernel lets go with the descriptor")
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.lock.path), "and the file is still there")
    }

    func testTheLockIsKeptWhetherOrNotTheLaunchKeepsTheInstance() throws {
        let machine = machine()
        weak var dropped: SingleInstance?
        do {
            let copy = SingleInstance(files: files, selfPid: me, processes: machine, clock: machine.clock)
            copy.takeOver()
            dropped = copy
        }
        XCTAssertNotNil(dropped, "the instance is kept for the life of the process")
        let other = FileLock(path: files.lock.path, fileSystem: OwnerOnly.fileSystem)
        XCTAssertFalse(try other.tryAcquire(), "and so is the lock")
        dropped?.release()
        XCTAssertTrue(try other.tryAcquire())
    }

    func testAHolderTheRecordNamesIsAskedOnceAndWaitedFor() throws {
        let machine = machine()
        machine.run(400, started: 4_000_000_000)
        let other = try holding(record: recordText(400, 4_000_000_000))
        machine.onPause = { count in
            if count == 30 {
                try? other.release(); machine.exit(400)
            }
        }
        let outcome = instance(machine).takeOver()
        XCTAssertEqual(outcome, SingleInstance.Outcome(holdsLock: true, replaced: 400))
        XCTAssertEqual(machine.asks, [400], "asked once, not at every poll")
        XCTAssertEqual(machine.waited, 0.75, accuracy: 0.05)
        XCTAssertEqual(pidFile(), "500")
    }

    func testAHolderThatHasNotWrittenItsRecordYetIsWaitedForNotGuessedAt() throws {
        let machine = machine()
        machine.run(300, started: 3_000_000_000)
        let other = try holding(record: recordText(300, 1))
        machine.run(400, started: 4_000_000_000)
        machine.onPause = { count in
            if count == 10 {
                try? self.recordText(400, 4_000_000_000).write(to: self.files.lock, atomically: false, encoding: .utf8)
            }
            if count == 20 {
                try? other.release(); machine.exit(400)
            }
        }
        machine.onTerminate = { pid in XCTAssertEqual(pid, 400, "only the holder is asked") }
        let outcome = instance(machine).takeOver()
        XCTAssertEqual(outcome.replaced, 400)
        XCTAssertEqual(machine.asks, [400])
    }

    func testACrashLeavesNoLockAndAStaleRecordAndPidFileAskNobody() throws {
        let machine = machine()
        try FileManager.default.createDirectory(at: files.lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        try recordText(400, 4_000_000_000).write(to: files.lock, atomically: false, encoding: .utf8)
        try pidFile(naming: 400, writtenMicros: 4_000_000_001)
        let outcome = instance(machine).takeOver()
        XCTAssertEqual(outcome, SingleInstance.Outcome(holdsLock: true))
        XCTAssertEqual(machine.asks, [])
        XCTAssertEqual(pidFile(), "500")
    }

    func testAStalePidNamingAnUnrelatedLiveProcessIsNeverAsked() throws {
        let machine = machine()
        machine.run(400, started: 9_000_000_000, name: "Slack")
        try pidFile(naming: 400, writtenMicros: 9_000_000_500)
        let outcome = instance(machine).takeOver()
        XCTAssertEqual(outcome, SingleInstance.Outcome(holdsLock: true))
        XCTAssertEqual(machine.asks, [])
    }

    func testAStalePidNamingAProcessThatBeganAfterTheFileWasWrittenIsNeverAsked() throws {
        let machine = machine()
        machine.run(400, started: 9_000_000_000)
        try pidFile(naming: 400, writtenMicros: 8_000_000_000)
        XCTAssertEqual(instance(machine).takeOver(), SingleInstance.Outcome(holdsLock: true))
        XCTAssertEqual(machine.asks, [])
    }

    func testARecordWhosePidWasReusedIsNeverAskedAndTheWaitIsBounded() throws {
        let machine = machine()
        machine.run(400, started: 9_000_000_000)
        let other = try holding(record: recordText(400, 4_000_000_000))
        let outcome = instance(machine).takeOver()
        XCTAssertEqual(machine.asks, [], "the stranger was not asked")
        XCTAssertFalse(outcome.holdsLock)
        XCTAssertNil(outcome.standing)
        XCTAssertNotNil(outcome.unlockedBecause)
        XCTAssertEqual(machine.waited, SingleInstance.wait, accuracy: 0.05, "and it is a bounded wait")
        XCTAssertEqual(pidFile(), "500", "the launch goes on, as it always did when it could not replace a copy")
        XCTAssertFalse(try FileLock(path: files.lock.path, fileSystem: OwnerOnly.fileSystem).tryAcquire(), "the holder still holds it")
        _ = other
    }

    func testAHolderThatNeverSaysWhoItIsIsWaitedForAFixedTimeAndNoLongerNobodyIsAsked() throws {
        let machine = machine()
        let other = try holding(record: nil)
        let outcome = instance(machine).takeOver()
        XCTAssertEqual(machine.asks, [])
        XCTAssertEqual(outcome.holdsLock, false)
        XCTAssertEqual(machine.waited, SingleInstance.wait, accuracy: 0.05)
        _ = other
    }

    func testAHolderThatWillNotQuitIsWaitedForFiveSecondsAndTheLaunchGoesOn() throws {
        let machine = machine()
        machine.run(400, started: 4_000_000_000)
        let other = try holding(record: recordText(400, 4_000_000_000))
        let outcome = instance(machine).takeOver()
        XCTAssertEqual(machine.asks, [400])
        XCTAssertEqual(outcome, SingleInstance.Outcome(holdsLock: false, replaced: nil, standing: 400,
                                                       unlockedBecause: "the holder did not exit"))
        XCTAssertEqual(machine.waited, 5.0, accuracy: 0.05)
        XCTAssertEqual(pidFile(), "500")
        _ = other
    }

    func testACopyThatHoldsNoLockIsFoundByThePidFileItWroteAndReplaced() throws {
        let machine = machine()
        machine.run(400, started: 4_000_000_000)
        try pidFile(naming: 400, writtenMicros: 4_000_100_000)
        machine.onTerminate = { pid in machine.onPause = {
            count in if count == 8 {
                machine.exit(pid)
            }
        } }
        let outcome = instance(machine).takeOver()
        XCTAssertEqual(outcome, SingleInstance.Outcome(holdsLock: true, replaced: 400))
        XCTAssertEqual(machine.asks, [400])
        XCTAssertEqual(pidFile(), "500")
    }

    func testAnOlderCopyThatWillNotQuitIsWaitedForFiveSecondsToo() throws {
        let machine = machine()
        machine.run(400, started: 4_000_000_000)
        try pidFile(naming: 400, writtenMicros: 4_000_100_000)
        let outcome = instance(machine).takeOver()
        XCTAssertEqual(outcome.standing, 400)
        XCTAssertTrue(outcome.holdsLock, "the lock is its own all the same")
        XCTAssertEqual(machine.waited, 5.0, accuracy: 0.05)
    }

    func testAHolderThatOutlastsTheLaunchIsWaitedForAndItsLockTakenOnceItGoes() throws {
        let machine = machine()
        machine.run(400, started: 4_000_000_000)
        var other: FileLock? = try holding(record: recordText(400, 4_000_000_000))
        let copy = instance(machine)
        XCTAssertEqual(copy.takeOver().standing, 400)
        machine.onPause = { count in
            if count == 400 {
                machine.exit(400)
                try? other?.release()
                other = nil
            }
        }
        let outcome = copy.awaitStanding(400, upTo: 60)
        XCTAssertEqual(outcome, SingleInstance.Outcome(holdsLock: true, replaced: 400))
        XCTAssertTrue(copy.holdsLock)
        XCTAssertEqual(SingleInstance.record(in: files.lock)?.pid, me, "the lock names the successor")
        XCTAssertEqual(pidFile(), "500")
    }

    func testAHolderThatNeverGoesIsWaitedForOnlySoLong() throws {
        let machine = machine()
        machine.run(400, started: 4_000_000_000)
        let other = try holding(record: recordText(400, 4_000_000_000))
        let copy = instance(machine)
        _ = copy.takeOver()
        let before = machine.waited
        let outcome = copy.awaitStanding(400, upTo: 60)
        XCTAssertEqual(outcome.standing, 400)
        XCTAssertFalse(outcome.holdsLock)
        XCTAssertEqual(machine.waited - before, 60, accuracy: 0.05)
        _ = other
    }

    func testALockThatCannotBeHadIsReportedAndTheLaunchGoesOn() throws {
        let machine = machine()
        try FileManager.default.createDirectory(at: files.lock, withIntermediateDirectories: true)
        machine.run(400, started: 4_000_000_000)
        try pidFile(naming: 400, writtenMicros: 4_000_100_000)
        machine.onTerminate = { pid in machine.exit(pid) }
        let outcome = instance(machine).takeOver()
        XCTAssertFalse(outcome.holdsLock)
        XCTAssertNotNil(outcome.unlockedBecause)
        XCTAssertEqual(outcome.replaced, 400, "the pid file's copy is still replaced")
        XCTAssertEqual(pidFile(), "500")
        XCTAssertLessThan(machine.waited, 1)
    }

    func testTheRunningCopyIsTheHolderOrTheCopyThatWroteThePidFileAndNothingElse() throws {
        let machine = machine()
        XCTAssertNil(SingleInstance.runningCopy(files: files, selfPid: me, processes: machine), "nothing yet")

        machine.run(400, started: 4_000_000_000)
        let other = try holding(record: recordText(400, 4_000_000_000))
        XCTAssertEqual(SingleInstance.runningCopy(files: files, selfPid: me, processes: machine), 400)
        XCTAssertNil(SingleInstance.runningCopy(files: files, selfPid: 400, processes: machine), "not this process")
        try other.release()
        XCTAssertNil(SingleInstance.runningCopy(files: files, selfPid: me, processes: machine),
                     "the lock is free, so the record is a past holder's")

        machine.run(600, started: 6_000_000_000, name: "Safari")
        try pidFile(naming: 600, writtenMicros: 6_000_000_100)
        XCTAssertNil(SingleInstance.runningCopy(files: files, selfPid: me, processes: machine), "a stranger with the number")

        machine.run(700, started: 7_000_000_000)
        try pidFile(naming: 700, writtenMicros: 7_000_000_100)
        XCTAssertEqual(SingleInstance.runningCopy(files: files, selfPid: me, processes: machine), 700, "an older build")
    }

    func testStoppingAndWaitingAreBoundedAndNeverReachAStranger() throws {
        let machine = machine()
        machine.run(400, started: 4_000_000_000)
        let other = try holding(record: recordText(400, 4_000_000_000))
        XCTAssertTrue(SingleInstance.stopRunningCopy(files: files, selfPid: me, processes: machine))
        XCTAssertEqual(machine.asks, [400])
        XCTAssertFalse(SingleInstance.awaitNoRunningCopy(files: files, timeout: 10, selfPid: me, processes: machine,
                                                         clock: machine.clock), "it stays")
        XCTAssertEqual(machine.waited, 10, accuracy: 0.1)
        try other.release()
        machine.exit(400)
        XCTAssertTrue(SingleInstance.awaitNoRunningCopy(files: files, selfPid: me, processes: machine, clock: machine.clock))

        machine.run(600, started: 6_000_000_000, name: "Safari")
        try pidFile(naming: 600, writtenMicros: 6_000_000_100)
        XCTAssertFalse(SingleInstance.stopRunningCopy(files: files, selfPid: me, processes: machine))
        XCTAssertEqual(machine.asks, [400], "nobody else was asked")
    }

    func testTheSystemKnowsWhenThisProcessBeganAndWhatItIsCalled() throws {
        let identity = try XCTUnwrap(SystemProcesses().identity(of: getpid()))
        let now = Int64(Date().timeIntervalSince1970 * 1_000_000)
        XCTAssertLessThan(identity.started, now)
        XCTAssertGreaterThan(identity.started, now - 24 * 3600 * 1_000_000, "it began today")
        XCTAssertFalse(identity.name.isEmpty)
        XCTAssertNil(SystemProcesses().identity(of: 0x7FFF_FFF0), "no such process")
    }

    func testThePidFileStaysWhereTheLastReleasesUpdateWatchdogPollsForIt() {
        XCTAssertEqual(Paths.pidFile, Paths.userHome.appendingPathComponent(".config/lodestar/lodestar.pid"),
                       "elsewhere, the release being replaced never sees its successor and rolls it back")
    }

    func testAClockStepIsTheSameLoginSessionAndAReopenedMacIsNot() throws {
        let boot = try XCTUnwrap(Double(Lodestar.bootSession))
        XCTAssertTrue(Lodestar.isCurrentBootSession("\(Int(boot) - 5)"), "NTP nudges kern.boottime by seconds")
        XCTAssertFalse(Lodestar.isCurrentBootSession("\(Int(boot) - 600)"))
    }
}
