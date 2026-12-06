@testable import LodestarCore
import StoicStore
import XCTest

final class SingleInstanceProcessTests: XCTestCase {
    private var folder: URL!
    private var lock: URL {
        folder.appendingPathComponent("data/lodestar.lock")
    }

    private var pid: URL {
        folder.appendingPathComponent("config/lodestar.pid")
    }

    private var files: SingleInstance.Files {
        .init(lock: lock, pid: pid)
    }

    override func setUpWithError() throws {
        folder = try instanceFolder()
        for sub in ["data", "config"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
    }

    private func startCopy(locked: Bool = true, quitSeconds: Double = 0, wait: Double? = nil, extra: [String] = []) throws -> InstanceProbe {
        var arguments = ["copy", "--pid-file", pid.path, "--quit-seconds", "\(quitSeconds)"]
        if locked {
            arguments += ["--lock", lock.path]
        }
        if let wait {
            arguments += ["--wait", "\(wait)"]
        }
        return try InstanceProbe(arguments + extra, from: Self.self)
    }

    private func pidFile() -> String? {
        try? String(contentsOf: pid, encoding: .utf8)
    }

    private func lockIsHeld() throws -> Bool {
        let other = FileLock(path: lock.path, fileSystem: OwnerOnly.fileSystem)
        return try !other.tryAcquire()
    }

    private func recorded() -> [String] {
        ((try? String(contentsOf: lock, encoding: .utf8)) ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private func signalsReceived(_ log: URL) -> String {
        (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    }

    private func shellStranger(log: URL) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        let traps = ["TERM", "HUP", "INT", "USR1", "USR2", "QUIT"].map { "trap 'echo \($0) >> \"\(log.path)\"' \($0);" }.joined(separator: " ")
        process.arguments = ["-c", traps + " while :; do sleep 0.1; done"]
        try process.run()
        addTeardownBlock {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        usleep(300_000)
        return process
    }

    func testANormalLaunchHoldsTheLockAndNamesItselfInBothFiles() throws {
        let first = try startCopy()
        XCTAssertNotNil(first.wait(for: "READY"), "\(first.lines)")
        XCTAssertTrue(first.lines.contains("TOOK holds=true replaced=- standing=-"), "\(first.lines)")
        XCTAssertTrue(try lockIsHeld(), "held for as long as it runs")
        XCTAssertEqual(pidFile(), "\(first.pid)")
        let identity = try XCTUnwrap(SystemProcesses().identity(of: first.pid))
        XCTAssertEqual(recorded(), ["\(first.pid)", "\(identity.started)"], "the lock file says who, and the process's own start time")
        XCTAssertEqual(SingleInstance.runningCopy(files: files, selfPid: getpid()), first.pid)
    }

    func testASecondLaunchAsksTheHolderToQuitAndTakesTheLockWhenItGoes() throws {
        let first = try startCopy(quitSeconds: 0.3)
        XCTAssertNotNil(first.wait(for: "READY"))
        let second = try startCopy()
        XCTAssertNotNil(second.wait(for: "READY"), "\(second.lines)")

        XCTAssertEqual(first.waitForExit(), 0, "it shut down, it was not killed")
        XCTAssertTrue(first.lines.contains("TERMED \(first.pid)"), "\(first.lines)")
        XCTAssertTrue(second.lines.contains("TOOK holds=true replaced=\(first.pid) standing=-"), "\(second.lines)")
        XCTAssertLessThan(try XCTUnwrap(first.moment(of: "EXITING")), try XCTUnwrap(second.moment(of: "READY")),
                          "the second is not ready until the first has gone")
        XCTAssertTrue(try lockIsHeld(), "and the second holds it")
        XCTAssertEqual(recorded().first, "\(second.pid)")
        XCTAssertEqual(pidFile(), "\(second.pid)", "the first did not clear the file the second wrote")
        XCTAssertTrue(FileManager.default.fileExists(atPath: lock.path), "the lock file outlives the holder that quit")
    }

    func testThisProcessTakesOverFromARealHolder() throws {
        let holder = try startCopy(quitSeconds: 0.3)
        XCTAssertNotNil(holder.wait(for: "READY"))
        let launching = SingleInstance(files: files)
        addTeardownBlock { launching.release() }
        let outcome = launching.takeOver()
        XCTAssertEqual(outcome, SingleInstance.Outcome(holdsLock: true, replaced: holder.pid))
        XCTAssertEqual(holder.waitForExit(), 0)
        XCTAssertTrue(launching.holdsLock)
        XCTAssertEqual(pidFile(), "\(getpid())")
    }

    func testALaunchAfterACrashFindsTheLockFreeAndAsksNobody() throws {
        let crashed = try startCopy()
        XCTAssertNotNil(crashed.wait(for: "READY"))
        crashed.crash()
        XCTAssertFalse(try lockIsHeld(), "the kernel let go of it with the process")
        XCTAssertEqual(pidFile(), "\(crashed.pid)", "the pid file is stale, as a crash leaves it")

        let launch = try startCopy()
        XCTAssertNotNil(launch.wait(for: "READY"), "\(launch.lines)")
        XCTAssertTrue(launch.lines.contains("TOOK holds=true replaced=- standing=-"), "\(launch.lines)")
        XCTAssertEqual(pidFile(), "\(launch.pid)")
    }

    func testAHelperThatOutlivesACrashedHolderDoesNotKeepTheLock() throws {
        let holder = try startCopy(extra: ["--spawn-child"])
        let childLine = try XCTUnwrap(holder.wait(for: "CHILD"), "\(holder.lines)")
        let child = try XCTUnwrap(Int32(childLine.split(separator: " ").last ?? ""))
        addTeardownBlock { kill(child, SIGKILL) }
        XCTAssertNotNil(holder.wait(for: "READY"))
        XCTAssertTrue(try lockIsHeld())
        holder.crash()
        XCTAssertEqual(kill(child, 0), 0, "the helper is still running")
        XCTAssertFalse(try lockIsHeld(), "and the lock is free all the same")
    }

    func testAStalePidFileNamingAnUnrelatedLiveProcessSignalsNothing() throws {
        let signals = folder.appendingPathComponent("stranger.signals")
        let stranger = try shellStranger(log: signals)
        try "\(stranger.processIdentifier)".write(to: pid, atomically: true, encoding: .utf8)

        let launch = try startCopy(wait: 1)
        XCTAssertNotNil(launch.wait(for: "READY"), "\(launch.lines)")
        XCTAssertTrue(launch.lines.contains("TOOK holds=true replaced=- standing=-"), "\(launch.lines)")
        usleep(500_000)
        XCTAssertEqual(signalsReceived(signals), "", "the stranger was sent nothing")
        XCTAssertTrue(stranger.isRunning)
        XCTAssertEqual(pidFile(), "\(launch.pid)")
    }

    func testAStalePidFileNamingAProcessOfTheSameNameThatBeganLaterSignalsNothing() throws {
        let signals = folder.appendingPathComponent("stranger.signals")
        let stranger = try InstanceProbe(["stranger", "--signal-log", signals.path], from: Self.self)
        XCTAssertNotNil(stranger.wait(for: "READY"))
        try "\(stranger.pid)".write(to: pid, atomically: true, encoding: .utf8)
        let before = Date().addingTimeInterval(-60)
        try FileManager.default.setAttributes([.modificationDate: before], ofItemAtPath: pid.path)

        let launch = try startCopy(wait: 1)
        XCTAssertNotNil(launch.wait(for: "READY"), "\(launch.lines)")
        usleep(500_000)
        XCTAssertEqual(signalsReceived(signals), "")
        XCTAssertTrue(stranger.isRunning)
    }

    func testAnOlderBuildAsksTheStrangerToQuitToday() throws {
        let signals = folder.appendingPathComponent("stranger.signals")
        let stranger = try shellStranger(log: signals)
        try "\(stranger.processIdentifier)".write(to: pid, atomically: true, encoding: .utf8)

        let older = try startCopy(locked: false, wait: 1)
        XCTAssertNotNil(older.wait(for: "READY"), "\(older.lines)")
        XCTAssertTrue(signalsReceived(signals).contains("TERM"), "the stranger was asked to quit")
    }

    func testTheUpdateSuccessorEndsUpHoldingTheLockAndTheOldCopyExits() throws {
        let old = try startCopy(quitSeconds: 1.0)
        XCTAssertNotNil(old.wait(for: "READY"))
        let oldIdentity = try XCTUnwrap(SystemProcesses().identity(of: old.pid))

        let successor = try startCopy()
        XCTAssertNotNil(successor.wait(for: "BOOT"))
        XCTAssertNotNil(old.wait(for: "TERMED"), "asked to quit: \(old.lines)")
        XCTAssertTrue(old.isRunning)
        XCTAssertNil(successor.moment(of: "READY"), "the successor is waiting")
        XCTAssertEqual(recorded(), ["\(old.pid)", "\(oldIdentity.started)"])
        XCTAssertTrue(try lockIsHeld())
        XCTAssertEqual(pidFile(), "\(old.pid)")

        XCTAssertNotNil(successor.wait(for: "READY"), "\(successor.lines)")
        XCTAssertEqual(old.waitForExit(), 0)
        XCTAssertLessThan(try XCTUnwrap(old.moment(of: "EXITING")), try XCTUnwrap(successor.moment(of: "READY")))
        let identity = try XCTUnwrap(SystemProcesses().identity(of: successor.pid))
        XCTAssertEqual(recorded(), ["\(successor.pid)", "\(identity.started)"], "the successor holds it")
        XCTAssertEqual(pidFile(), "\(successor.pid)")
        XCTAssertTrue(try lockIsHeld())

        successor.crash()
        XCTAssertFalse(try lockIsHeld())
    }

    func testANewBuildTakesOverFromAnOlderOneThatHoldsNoLock() throws {
        let older = try startCopy(locked: false, quitSeconds: 0.3)
        XCTAssertNotNil(older.wait(for: "READY"))
        XCTAssertFalse(try lockIsHeld(), "an older build holds nothing")

        let newer = try startCopy()
        XCTAssertNotNil(newer.wait(for: "READY"), "\(newer.lines)")
        XCTAssertEqual(older.waitForExit(), 0)
        XCTAssertTrue(newer.lines.contains("TOOK holds=true replaced=\(older.pid) standing=-"), "\(newer.lines)")
        XCTAssertTrue(try lockIsHeld())
        XCTAssertEqual(pidFile(), "\(newer.pid)")
    }

    func testAnOlderBuildTakesOverFromANewOneAndANewerOneThenFromIt() throws {
        let newer = try startCopy(quitSeconds: 0.3)
        XCTAssertNotNil(newer.wait(for: "READY"))
        XCTAssertEqual(pidFile(), "\(newer.pid)", "written as every build before it wrote it")

        let older = try startCopy(locked: false, quitSeconds: 0.3)
        XCTAssertNotNil(older.wait(for: "READY"), "\(older.lines)")
        XCTAssertEqual(newer.waitForExit(), 0, "the new build quit on the old one's SIGTERM")
        XCTAssertFalse(try lockIsHeld(), "and the older one holds no lock")
        XCTAssertEqual(pidFile(), "\(older.pid)")

        let again = try startCopy()
        XCTAssertNotNil(again.wait(for: "READY"), "\(again.lines)")
        XCTAssertEqual(older.waitForExit(), 0)
        XCTAssertTrue(again.lines.contains("TOOK holds=true replaced=\(older.pid) standing=-"), "\(again.lines)")
        XCTAssertTrue(try lockIsHeld())
    }

    func testALaunchThatCannotHaveTheLockInTheWaitGoesOnWithoutIt() throws {
        let holder = try startCopy(extra: ["--ignore-term"])
        XCTAssertNotNil(holder.wait(for: "READY"))
        let began = Date()
        let launch = try startCopy(wait: 1)
        XCTAssertNotNil(launch.wait(for: "READY", timeout: 15), "\(launch.lines)")
        XCTAssertLessThan(Date().timeIntervalSince(began), 12, "bounded")
        XCTAssertTrue(launch.lines.contains("TOOK holds=false replaced=- standing=\(holder.pid)"), "\(launch.lines)")
        XCTAssertTrue(holder.lines.contains("TERMED \(holder.pid)"), "it was asked, once")
        XCTAssertEqual(holder.lines.filter { $0.hasPrefix("TERMED") }.count, 1)
        XCTAssertTrue(holder.isRunning)
        XCTAssertEqual(pidFile(), "\(launch.pid)")
    }
}
