@testable import lodestar
@testable import LodestarCore
@testable import LodestarSettings
import StoicStore
import XCTest

final class UninstallInstanceTests: XCTestCase {
    private var folder: URL!
    private var files: SingleInstance.Files!

    override func setUpWithError() throws {
        folder = try instanceFolder()
        files = .init(lock: folder.appendingPathComponent("lodestar.lock"), pid: folder.appendingPathComponent("lodestar.pid"))
    }

    private struct AsTheProbe: InstanceProcesses {
        private let system = SystemProcesses()
        func isAlive(_ pid: Int32) -> Bool {
            system.isAlive(pid)
        }

        func terminate(_ pid: Int32) {
            system.terminate(pid)
        }

        func identity(of pid: Int32) -> ProcessIdentity? {
            pid == getpid() ? system.identity(of: pid).map { ProcessIdentity(started: $0.started, name: "probe") }
                : system.identity(of: pid)
        }
    }

    private func startCopy(locked: Bool, quitSeconds: Double = 0) throws -> InstanceProbe {
        var arguments = ["copy", "--pid-file", files.pid.path, "--quit-seconds", "\(quitSeconds)"]
        if locked {
            arguments += ["--lock", files.lock.path]
        }
        return try InstanceProbe(arguments, from: Self.self)
    }

    func testACopyHoldingTheLockIsFoundAskedToQuitAndWaitedFor() throws {
        let running = try startCopy(locked: true, quitSeconds: 0.5)
        XCTAssertNotNil(running.wait(for: "READY"))
        UninstallPlan.stopInstance(files)
        XCTAssertNotNil(running.wait(for: "TERMED"), "\(running.lines)")
        XCTAssertTrue(UninstallPlan.awaitInstanceExit(files), "it went")
        XCTAssertTrue(running.hasExited, "and the wait did not end before it had")
        XCTAssertEqual(running.waitForExit(), 0, "it shut down, it was not killed")
        XCTAssertTrue(running.lines.contains("EXITING \(running.pid)"), "\(running.lines)")
    }

    func testACopyOfAnOlderBuildIsFoundByThePidFile() throws {
        let running = try startCopy(locked: false, quitSeconds: 0.3)
        XCTAssertNotNil(running.wait(for: "READY"))
        UninstallPlan.stopInstance(files, processes: AsTheProbe())
        XCTAssertNotNil(running.wait(for: "TERMED"), "\(running.lines)")
        XCTAssertTrue(UninstallPlan.awaitInstanceExit(files, processes: AsTheProbe()))
        XCTAssertEqual(running.waitForExit(), 0)
    }

    func testWithNothingRunningTheStopAsksNobodyAndTheWaitReturnsAtOnce() throws {
        UninstallPlan.stopInstance(files)
        XCTAssertTrue(UninstallPlan.awaitInstanceExit(files))

        try "\(getpid())".write(to: files.pid, atomically: true, encoding: .utf8)
        UninstallPlan.stopInstance(files)
        XCTAssertTrue(UninstallPlan.awaitInstanceExit(files))

        try FileManager.default.removeItem(at: files.pid)
        let crashed = try startCopy(locked: true)
        XCTAssertNotNil(crashed.wait(for: "READY"))
        crashed.crash()
        UninstallPlan.stopInstance(files)
        XCTAssertTrue(UninstallPlan.awaitInstanceExit(files))
    }

    func testAStalePidFileNamingAnUnrelatedLiveProcessSignalsNothing() throws {
        let signals = folder.appendingPathComponent("stranger.signals")
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "trap 'echo TERM >> \"\(signals.path)\"' TERM; while :; do sleep 0.1; done"]
        try shell.run()
        addTeardownBlock {
            if shell.isRunning {
                kill(shell.processIdentifier, SIGKILL)
            }
        }
        usleep(300_000)
        try "\(shell.processIdentifier)".write(to: files.pid, atomically: true, encoding: .utf8)

        UninstallPlan.stopInstance(files)
        let began = Date()
        XCTAssertTrue(UninstallPlan.awaitInstanceExit(files), "no copy of Lodestar is there to wait for")
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        usleep(500_000)
        XCTAssertFalse(((try? String(contentsOf: signals, encoding: .utf8)) ?? "").contains("TERM"), "the stranger was sent nothing")
        XCTAssertTrue(shell.isRunning)
    }

    func testThePlanStopsTheInstanceThroughTheFilesItNames() {
        var seen: [SingleInstance.Files] = []
        var actions = UninstallPlan.Actions()
        actions.stopInstance = { seen.append($0) }
        actions.stopAgent = {}
        actions.forgetPermissions = { _ in }
        let world = UninstallPlan.World(
            agentPlist: folder.appendingPathComponent("a.plist"), bundles: [], links: [],
            alertSound: folder.appendingPathComponent("a.aiff"), alertSelected: false, dataRoots: [], keychainItems: "",
            pidFile: files.pid, lockFile: files.lock, bundleID: "x", browserToRestore: nil, exists: { _ in false },
        )
        UninstallPlan.make(world: world, purge: false, actions: actions).steps.forEach { $0.run() }
        XCTAssertEqual(seen, [files], "the lock and the pid file, together")
    }
}
