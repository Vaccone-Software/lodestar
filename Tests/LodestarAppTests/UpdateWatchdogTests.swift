@testable import lodestar
@testable import LodestarSettings
@testable import LodestarShell
import XCTest

final class UpdateWatchdogTests: XCTestCase {
    func testTheWatchdogProbesTheSocketBeforeBlessing() throws {
        let script = UpdateController.watchdogScript
        XCTAssertTrue(script.contains("state --json"), "the successor must answer a verb")
        XCTAssertTrue(script.contains("alarm shift; exec @ARGV' 3"), "with a three-second alarm")
        let probe = try XCTUnwrap(script.range(of: "state --json")?.lowerBound)
        let bless = try XCTUnwrap(script.range(of: "rm -rf \"$PREVIOUS\"\n        exit 0")?.lowerBound)
        let pid = try XCTUnwrap(script.range(of: "kill -0 \"$PID\"")?.lowerBound)
        XCTAssertLessThan(pid, probe)
        XCTAssertLessThan(probe, bless)
        let after = script[probe...]
        XCTAssertTrue(after.contains("continue"))
        XCTAssertTrue(script.contains("mv \"$PREVIOUS\" \"$APP\""), "the rollback is still there")
    }

    func testNoLaunchOfLodestarComesForward() throws {
        let successor = UpdateController.successorLaunch
        XCTAssertTrue(successor.createsNewApplicationInstance, "a new instance, or the old one only comes forward")
        XCTAssertFalse(successor.activates, "the successor launches behind the app in front")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let smoke = try String(contentsOf: root.appendingPathComponent("scripts/smoke.sh"), encoding: .utf8)
        for (name, text) in [("the rollback", UpdateController.watchdogScript), ("smoke.sh", smoke)] {
            let lines = text.split(separator: "\n").filter { $0.contains("open ") && $0.contains("$APP") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            XCTAssertFalse(lines.isEmpty, "\(name) still launches the app")
            for line in lines {
                XCTAssertTrue(line.contains("open -g"), "\(name): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
    }

    func testTheScriptIsValidBash() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("watchdog-\(UUID().uuidString).sh")
        try UpdateController.watchdogScript.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-n", file.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testASurfaceThatOnlyShowsNeverTakesKeys() throws {
        XCTAssertFalse(Ceramic.makePanel(level: .statusBar, takesKeys: false).canBecomeKey)
        XCTAssertTrue(Ceramic.makePanel(level: .statusBar).canBecomeKey, "a surface that types still can")
        for name in ["HUD", "ModePill", "SelectOverlay", "IndexBadges", "LinkChip", "CheatSheet"] {
            let source = try String(contentsOf: SourceTree.file("\(name).swift"), encoding: .utf8)
            XCTAssertTrue(source.contains("takesKeys: false"), "\(name) only shows, so its panel never takes keys")
        }
    }
}

final class UpdateWatchdogRunTests: XCTestCase {
    private var root: URL!
    private var app: URL {
        root.appendingPathComponent("Lodestar.app")
    }

    private var previous: URL {
        root.appendingPathComponent("Lodestar.previous.app")
    }

    private var markers: URL {
        root.appendingPathComponent("markers")
    }

    private var pidFile: URL {
        root.appendingPathComponent("lodestar.pid")
    }

    private var opened: URL {
        root.appendingPathComponent("opened.log")
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("watchdog-run-\(UUID().uuidString)")
        let fm = FileManager.default
        for dir in [app.appendingPathComponent("Contents/MacOS"), previous.appendingPathComponent("Contents/MacOS"),
                    markers, root.appendingPathComponent("bin")]
        {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try "new".write(to: app.appendingPathComponent("Contents/which"), atomically: true, encoding: .utf8)
        try "old".write(to: previous.appendingPathComponent("Contents/which"), atomically: true, encoding: .utf8)
        try "0.0.1".write(to: markers.appendingPathComponent("updated-to"), atomically: true, encoding: .utf8)
        try executable("bin/sleep", "#!/bin/bash\nexit 0\n")
        try executable("bin/open", "#!/bin/bash\necho \"$*\" >> \"\(opened.path)\"\n")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func executable(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func successorAnswers(_ status: Int32) throws {
        try executable("Lodestar.app/Contents/MacOS/lodestar", "#!/bin/bash\nexit \(status)\n")
    }

    private func run(pid: String, routing: Bool = false) throws -> Int32 {
        try pid.write(to: pidFile, atomically: true, encoding: .utf8)
        let script = root.appendingPathComponent("watchdog.sh")
        try UpdateController.watchdogScript.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, app.path, previous.path, "1", "0.0.2", markers.path, pidFile.path,
                             routing ? "1" : "0"]
        process.environment = ["PATH": root.appendingPathComponent("bin").path + ":/usr/bin:/bin"]
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private var which: String? {
        try? String(contentsOf: app.appendingPathComponent("Contents/which"), encoding: .utf8)
    }

    private var rolledBack: String? {
        try? String(contentsOf: markers.appendingPathComponent("rolled-back"), encoding: .utf8)
    }

    private var opens: [String] {
        ((try? String(contentsOf: opened, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private var alive: String {
        String(ProcessInfo.processInfo.processIdentifier)
    }

    func testASuccessorThatBootsAndAnswersIsBlessed() throws {
        try successorAnswers(0)
        XCTAssertEqual(try run(pid: alive), 0)
        XCTAssertEqual(which, "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: previous.path), "the old build is let go")
        XCTAssertNil(rolledBack)
        XCTAssertEqual(opens, [], "nothing relaunched")
        XCTAssertTrue(FileManager.default.fileExists(atPath: markers.appendingPathComponent("updated-to").path),
                      "the success marker stays for the new build to announce")
    }

    func testASuccessorThatNeverBootsIsRolledBack() throws {
        try successorAnswers(0)
        XCTAssertEqual(try run(pid: "1"), 0, "the pid file never changed hands")
        XCTAssertEqual(which, "old", "the old build is back in place")
        XCTAssertFalse(FileManager.default.fileExists(atPath: previous.path))
        XCTAssertEqual(rolledBack, "0.0.2")
        XCTAssertFalse(FileManager.default.fileExists(atPath: markers.appendingPathComponent("updated-to").path),
                       "no false 'updated' when that version boots some day")
        XCTAssertEqual(opens, ["-g -n \(app.path)"], "relaunched, behind the app in front")
    }

    func testASuccessorThatNeverAnswersIsRolledBack() throws {
        try successorAnswers(1)
        _ = try run(pid: alive)
        XCTAssertEqual(which, "old")
        XCTAssertEqual(rolledBack, "0.0.2")
    }

    func testWhileRoutingTheSuccessorMustSayItsRouterAnswered() throws {
        try successorAnswers(0)
        try "12345".write(to: markers.appendingPathComponent("routes-ok"), atomically: true, encoding: .utf8)
        _ = try run(pid: alive, routing: true)
        XCTAssertEqual(which, "old", "a stale marker from another pid blesses nothing")
    }

    func testWhileRoutingASuccessorThatSaysSoIsBlessed() throws {
        try successorAnswers(0)
        try alive.write(to: markers.appendingPathComponent("routes-ok"), atomically: true, encoding: .utf8)
        _ = try run(pid: alive, routing: true)
        XCTAssertEqual(which, "new")
        XCTAssertNil(rolledBack)
    }

    private func recordRemovesAndMoves(failingToMoveTheOldBuild failing: Bool = false) throws {
        let log = root.appendingPathComponent("calls.log").path
        try executable("bin/rm", "#!/bin/bash\necho \"rm $*\" >> \"\(log)\"\nexec /bin/rm \"$@\"\n")
        let refuse = failing ? "[ \"$1\" = \"\(previous.path)\" ] && exit 1\n" : ""
        try executable("bin/mv", "#!/bin/bash\necho \"mv $*\" >> \"\(log)\"\n\(refuse)exec /bin/mv \"$@\"\n")
    }

    private var calls: [String] {
        ((try? String(contentsOf: root.appendingPathComponent("calls.log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    func testTheRollbackNeverLeavesThePathWithoutAnApp() throws {
        try successorAnswers(0)
        try recordRemovesAndMoves()
        XCTAssertEqual(try run(pid: "1"), 0)
        XCTAssertEqual(which, "old")
        XCTAssertEqual(rolledBack, "0.0.2")
        XCTAssertFalse(calls.contains { $0.hasPrefix("rm") && $0.hasSuffix(" \(app.path)") },
                       "the install path is never removed: \(calls)")
        let stepAside = try XCTUnwrap(calls.firstIndex { $0.hasPrefix("mv \(app.path) ") }, "\(calls)")
        let putBack = try XCTUnwrap(calls.firstIndex(of: "mv \(previous.path) \(app.path)"), "\(calls)")
        XCTAssertLessThan(stepAside, putBack)
        let removesOfTheFailed = calls.indices.filter { calls[$0].hasPrefix("rm") && calls[$0].contains("failed") && $0 > stepAside }
        XCTAssertFalse(removesOfTheFailed.isEmpty, "the failed build is deleted: \(calls)")
        XCTAssertTrue(removesOfTheFailed.allSatisfy { $0 > putBack }, "only after the old one is back: \(calls)")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.contains("failed") }
        XCTAssertEqual(leftovers, [], "nothing of the failed build is left behind")
    }

    func testARollbackThatCannotMoveTheOldBuildPutsTheAppBack() throws {
        try successorAnswers(0)
        try recordRemovesAndMoves(failingToMoveTheOldBuild: true)
        XCTAssertNotEqual(try run(pid: "1"), 0)
        XCTAssertEqual(which, "new", "an app still stands at the path")
        XCTAssertTrue(FileManager.default.fileExists(atPath: previous.path), "and the old build is kept")
        XCTAssertNil(rolledBack)
        XCTAssertEqual(opens, [])
    }

    func testWithNothingToPutBackTheAppIsLeftAlone() throws {
        try successorAnswers(0)
        try FileManager.default.removeItem(at: previous)
        XCTAssertEqual(try run(pid: "1"), 0)
        XCTAssertEqual(which, "new")
        XCTAssertNil(rolledBack)
        XCTAssertEqual(opens, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: markers.appendingPathComponent("updated-to").path),
                       "the handover failed, so no boot may announce it, with or without a build to put back")
    }
}
