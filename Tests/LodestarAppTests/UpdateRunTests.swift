import Foundation
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarSettings
import Synchronization
import XCTest

final class UpdateRunTests: XCTestCase {
    private var root: URL!
    private var install: URL {
        root.appendingPathComponent("Applications/lodestar.app", isDirectory: true)
    }

    private var refused: URL {
        Paths.update.appendingPathComponent("refused")
    }

    private var updated: URL {
        Paths.update.appendingPathComponent("updated-to")
    }

    override func setUpWithError() throws {
        XCTAssertTrue(Paths.update.standardizedFileURL.path.hasPrefix(TestRun.home.standardizedFileURL.path),
                      "the update directory is the test run's own, not the person's")
        try? FileManager.default.removeItem(at: refused)
        try? FileManager.default.removeItem(at: updated)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("update-run-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: refused)
        try? FileManager.default.removeItem(at: updated)
        try? FileManager.default.removeItem(at: root)
    }

    final class Calls: Sendable {
        private let state = Mutex<(feeds: [URL], downloads: Int, staged: [String], swapped: [String], watched: [String])>(
            ([], 0, [], [], []),
        )
        func feed(_ url: URL) -> Int {
            state.withLock { $0.feeds.append(url); return $0.feeds.count }
        }

        func download() -> Int {
            state.withLock { $0.downloads += 1; return $0.downloads }
        }

        func stage(_ tag: String) {
            state.withLock { $0.staged.append(tag) }
        }

        func swap(_ version: String) {
            state.withLock { $0.swapped.append(version) }
        }

        func watch(_ version: String) {
            state.withLock { $0.watched.append(version) }
        }

        var feeds: [URL] {
            state.withLock { $0.feeds }
        }

        var downloads: Int {
            state.withLock { $0.downloads }
        }

        var staged: [String] {
            state.withLock { $0.staged }
        }

        var swapped: [String] {
            state.withLock { $0.swapped }
        }

        var watched: [String] {
            state.withLock { $0.watched }
        }
    }

    final class Gate: Sendable {
        private let state = Mutex<(open: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))
        func wait() async {
            await withCheckedContinuation { continuation in
                let go = state.withLock { state -> Bool in
                    if state.open {
                        return true
                    }
                    state.waiting.append(continuation)
                    return false
                }
                if go {
                    continuation.resume()
                }
            }
        }

        func open() {
            let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.open = true
                defer { state.waiting = [] }
                return state.waiting
            }
            for continuation in waiting {
                continuation.resume()
            }
        }
    }

    final class Said {
        var flashes: [String] = []
        var voices: [String] = []
    }

    static func stableAnswer(_ version: String) -> Data {
        let tag = "v" + version, name = "lodestar-\(version).zip"
        let url = Updater.downloads + tag + "/" + name
        return Data(#"{"tag":"\#(tag)","version":"\#(version)","zip":{"name":"\#(name)","url":"\#(url)"}}"#.utf8)
    }

    static func previewAnswer(_ version: String) -> Data {
        let tag = "v" + version
        return Data(#"[{"tag_name":"\#(tag)","assets":[{"name":"lodestar-\#(version).zip","browser_download_url":"https://example.com/\#(version).zip"}]}]"#.utf8)
    }

    private func controller(_ calls: Calls, said: Said = Said(),
                            answer: @escaping @Sendable (URL, Int) async throws -> Data,
                            download: @escaping @Sendable (Int) throws -> Void = { _ in },
                            records: ReleaseRecords? = nil) -> UpdateController
    {
        let controller = UpdateController(installURL: install, records: records)
        let staging = root!
        controller.readFeed = { url, _ in try await answer(url, calls.feed(url)) }
        controller.fetchZip = { _, _ in try download(calls.download()) }
        controller.stageRelease = { release, _ in
            calls.stage(release.tag)
            let version = release.tag.hasPrefix("v") ? String(release.tag.dropFirst()) : release.tag
            return .staged(version: version, bundle: staging.appendingPathComponent("staged-\(version)/lodestar.app"))
        }
        controller.swapBundles = { _, _, _ in }
        controller.startWatchdog = { _, _, version in calls.watch(version) }
        controller.handOver = { _, version in calls.swap(version) }
        controller.flash = { said.flashes.append($0) }
        controller.voice = { sentence, _, _, _ in said.voices.append(sentence) }
        controller.engineQuiet = { false }
        return controller
    }

    private func settle(_ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool) {
        let limit = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < limit else { return XCTFail("never settled: \(what)", file: file, line: line) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func pump(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func testUpdatesTurnedOffDuringACheckStageNothingAndAForcedCheckAsksTheFeedAgain() {
        let calls = Calls(), gate = Gate()
        let updater = controller(calls, answer: { _, count in
            if count == 1 {
                await gate.wait()
            }
            return Self.stableAnswer("99.1.0")
        })
        updater.check(force: false)
        settle("the feed is asked") { calls.feeds.count == 1 }
        updater.enabled = false
        gate.open()
        pump(0.5)
        XCTAssertEqual(calls.staged, [], "a run stopped by the switch stages nothing")
        XCTAssertNil(updater.readyVersion)

        updater.check(force: true)
        settle("the forced check installs") { !calls.swapped.isEmpty }
        XCTAssertEqual(calls.feeds.count, 2, "what is installed is what the feed says now")
        XCTAssertEqual(calls.swapped, ["99.1.0"])
    }

    final class Order: Sendable {
        private let state = Mutex<[String]>([])
        func note(_ line: String) {
            state.withLock { $0.append(line) }
        }

        var lines: [String] {
            state.withLock { $0 }
        }
    }

    func testARunStoppedWhileStagingFinishesItsStageBeforeTheNextRunDownloads() throws {
        let calls = Calls(), order = Order(), blocker = DispatchSemaphore(value: 0)
        let updater = controller(calls, answer: { _, _ in Self.stableAnswer("99.1.0") },
                                 download: { count in order.note("download \(count)") })
        let staging = try XCTUnwrap(root)
        let stages = Mutex(0)
        updater.stageRelease = { _, wanted in
            let count = stages.withLock { $0 += 1; return $0 }
            order.note("stage \(count) began")
            if count == 1 {
                blocker.wait()
            }
            order.note("stage \(count) ended, wanted \(wanted())")
            return .staged(version: "99.1.0", bundle: staging.appendingPathComponent("staged/lodestar.app"))
        }
        updater.check(force: false)
        settle("the first stage runs") { order.lines.contains("stage 1 began") }
        updater.enabled = false
        updater.enabled = true
        updater.check(force: false)
        settle("the new run reads the feed") { calls.feeds.count == 2 }
        pump(0.3)
        blocker.signal()
        settle("the new run is ready") { updater.readyVersion == "99.1.0" }
        XCTAssertEqual(order.lines, ["download 1", "stage 1 began", "stage 1 ended, wanted false",
                                     "download 2", "stage 2 began", "stage 2 ended, wanted true"])
    }

    func testADownloadWaitsForAWedgedStageOnlySoLong() {
        let calls = Calls(), blocker = DispatchSemaphore(value: 0)
        let updater = controller(calls, answer: { _, _ in Self.stableAnswer("99.1.0") })
        updater.workerWait = .milliseconds(200)
        let stages = Mutex(0)
        updater.stageRelease = { _, _ in
            if stages.withLock({ $0 += 1; return $0 }) == 1 {
                blocker.wait()
            }
            return .failed("unpack failed")
        }
        defer { blocker.signal() }
        updater.check(force: false)
        settle("the first stage runs") { stages.withLock { $0 } == 1 }
        updater.enabled = false
        updater.enabled = true
        updater.check(force: false)
        settle("the download gives up waiting") { updater.retryPending }
        XCTAssertEqual(calls.downloads, 1, "the second zip was never fetched over a stage still running")
        XCTAssertEqual(updater.failuresInARow, 1)
    }

    func testTheClearingOfAStoppedRunNeverRemovesWhatTheNextRunStaged() {
        let calls = Calls(), blocker = DispatchSemaphore(value: 0)
        let updater = controller(calls, answer: { _, _ in Self.stableAnswer("99.1.0") })
        let staged = Paths.update.appendingPathComponent("staged/lodestar.app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
        let stages = Mutex(0)
        updater.stageRelease = { _, _ in
            let count = stages.withLock { $0 += 1; return $0 }
            if count == 1 {
                blocker.wait()
            }
            Log.attempt("test: could not make the staged bundle") {
                try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
            }
            return .staged(version: "99.1.0", bundle: staged)
        }
        updater.check(force: false)
        settle("the first stage runs") { stages.withLock { $0 } == 1 }
        updater.enabled = false
        updater.enabled = true
        updater.check(force: false)
        let limit = Date().addingTimeInterval(5)
        while calls.feeds.count < 2, Date() < limit {
            Thread.sleep(forTimeInterval: 0.005)
        }
        Thread.sleep(forTimeInterval: 0.1)
        blocker.signal()
        while stages.withLock({ $0 }) < 2 || updater.readyVersion == nil, Date() < limit {
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertEqual(updater.readyVersion, "99.1.0")
        pump(0.3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path), "the new run's staged build is where it was put")
    }

    func testAStageNoLongerWantedTakesNoFurtherStep() throws {
        let release = Updater.Release(tag: "v99.1.0", version: [99, 1, 0], zipName: "lodestar-99.1.0.zip", zipURL: "https://example.com/z")
        try FileManager.default.createDirectory(at: UpdateController.zipPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a zip".utf8).write(to: UpdateController.zipPath)
        defer { try? FileManager.default.removeItem(at: UpdateController.zipPath) }
        XCTAssertEqual(UpdateController.unpackAndVerify(release, ambient: .current, wanted: { false }),
                       .failed("the run stopped before staging finished"))
        let asked = Mutex(0)
        let thenStopped: @Sendable () -> Bool = { asked.withLock { $0 += 1; return $0 == 1 } }
        XCTAssertEqual(UpdateController.unpackAndVerify(release, ambient: .current, wanted: thenStopped),
                       .failed("the run stopped before unpack"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: UpdateController.zipPath.path), "the zip is left where it was")
    }

    func testAStageStoppedDuringTheUnpackLeavesTheZip() throws {
        let release = Updater.Release(tag: "v99.1.0", version: [99, 1, 0], zipName: "lodestar-99.1.0.zip", zipURL: "https://example.com/z")
        let source = root.appendingPathComponent("zipped/lodestar.app", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("a build".utf8).write(to: source.appendingPathComponent("Info.plist"))
        try FileManager.default.createDirectory(at: UpdateController.zipPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: UpdateController.zipPath)
            try? FileManager.default.removeItem(at: Paths.update.appendingPathComponent("staged"))
        }
        XCTAssertEqual(UpdateController.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", source.path, UpdateController.zipPath.path]),
                       .succeeded)
        let asked = Mutex(0)
        let stopsAfterUnpack: @Sendable () -> Bool = { asked.withLock { $0 += 1; return $0 <= 2 } }
        XCTAssertEqual(UpdateController.unpackAndVerify(release, ambient: .current, wanted: stopsAfterUnpack),
                       .failed("the run stopped before staging finished"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: Paths.update.appendingPathComponent("staged/lodestar.app").path),
                      "the unpack ran")
        XCTAssertTrue(FileManager.default.fileExists(atPath: UpdateController.zipPath.path), "the zip is left for the clearing")
    }

    func testADownloadThatKeepsFailingWalksTheRetryScheduleToItsEnd() {
        let calls = Calls()
        let updater = controller(calls, answer: { _, _ in Self.stableAnswer("99.1.0") },
                                 download: { _ in throw URLError(.networkConnectionLost) })
        for attempt in 1 ... 2 {
            updater.check(force: false)
            settle("download \(attempt) fails") { calls.downloads == attempt && !updater.running }
            XCTAssertEqual(updater.failuresInARow, attempt)
            XCTAssertTrue(updater.retryPending, "after failure \(attempt)")
        }
        updater.check(force: false)
        settle("download 3 fails") { calls.downloads == 3 && !updater.running }
        XCTAssertFalse(updater.retryPending, "the schedule is spent: the daily check has it")
    }

    func testAPressBetweenAFailureAndItsEffectsIsStillAnswered() {
        let calls = Calls(), said = Said()
        let updater = controller(calls, said: said, answer: { _, count in
            if count == 1 {
                throw URLError(.timedOut)
            }
            return Self.stableAnswer(Lodestar.version)
        })
        updater.check(force: false)
        let limit = Date().addingTimeInterval(5)
        while !updater.retryPending, Date() < limit {
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertTrue(updater.retryPending)
        updater.check(force: true)
        settle("the pressed check ends") { calls.feeds.count == 2 && !updater.running && !said.voices.isEmpty }
        XCTAssertEqual(said.voices, [UpdateController.Voice.newest(Lodestar.version).0])
    }

    func testAChannelSwitchWhileReadyNeverInstallsTheOldChannelsBuild() {
        let calls = Calls()
        let updater = controller(calls, answer: { url, _ in
            url == Updater.stableURL ? Self.stableAnswer("99.1.0") : Self.previewAnswer("99.2.0")
        })
        updater.channel = .preview
        updater.check(force: false)
        settle("the preview build is ready") { updater.readyVersion == "99.2.0" }
        updater.channel = .stable
        updater.check(force: true)
        settle("the press installs") { !calls.swapped.isEmpty }
        XCTAssertEqual(calls.swapped, ["99.1.0"])
    }

    func testAPressDuringThePeriodicCheckJoinsItAndHearsTheAnswer() {
        let calls = Calls(), gate = Gate(), said = Said()
        let updater = controller(calls, said: said, answer: { _, _ in
            await gate.wait()
            return Self.stableAnswer(Lodestar.version)
        })
        updater.check(force: false)
        settle("the feed is asked") { calls.feeds.count == 1 }
        updater.check(force: true)
        gate.open()
        settle("the check ends") { !updater.running && calls.feeds.count >= 1 && !said.voices.isEmpty }
        XCTAssertEqual(said.voices, [UpdateController.Voice.newest(Lodestar.version).0])
        XCTAssertEqual(said.flashes, [], "joined, not refused")
    }

    private func records() -> ReleaseRecords {
        ReleaseRecords(path: root.appendingPathComponent("releases").path, lockWait: .seconds(4))
    }

    private func rows(_ records: ReleaseRecords) -> [ReleaseRecords.Row] {
        let read = expectation(description: "the rows")
        let box = Mutex<[ReleaseRecords.Row]>([])
        DispatchQueue.main.async {
            Task {
                await records.settled()
                let rows = await records.rows() ?? []
                box.withLock { $0 = rows }
                read.fulfill()
            }
        }
        wait(for: [read], timeout: 5)
        return box.withLock { $0 }
    }

    func testASwapThatFailsSaysSoAndLeavesTheReleaseOnOffer() {
        let calls = Calls(), said = Said(), records = records()
        let updater = controller(calls, said: said, answer: { _, _ in Self.stableAnswer("99.1.0") }, records: records)
        updater.swapBundles = { _, _, _ in throw CocoaError(.fileWriteNoPermission) }
        updater.check(force: true)
        settle("the swap fails") { said.flashes.contains("✕ The update did not install") }
        XCTAssertFalse(updater.running)
        XCTAssertNil(updater.readyVersion, "the staged build goes with the failed swap")
        XCTAssertEqual(calls.swapped, [], "nothing was handed over")
        let all = rows(records)
        XCTAssertEqual(all.map(\.state), [.offered])
        XCTAssertTrue(all.first?.because?.hasPrefix("the swap failed: ") == true, "\(all)")
    }

    func testAnInstallThatCanNoLongerBeSwappedDropsTheStagedBuild() throws {
        let calls = Calls(), said = Said(), records = records()
        let updater = controller(calls, said: said, answer: { _, _ in Self.stableAnswer("99.1.0") }, records: records)
        updater.check(force: false)
        settle("the build is ready") { updater.readyVersion == "99.1.0" }
        try FileManager.default.removeItem(at: install)
        updater.check(force: true)
        XCTAssertEqual(said.flashes, ["✕ The installed Lodestar is missing\nDownload it again from the site"])
        XCTAssertNil(updater.readyVersion)
        XCTAssertEqual(calls.swapped, [])
        settle("the dropped build is recorded") { rows(records).map(\.because) == ["the install can no longer be swapped"] }
        XCTAssertEqual(rows(records).map(\.state), [.offered])
    }

    func testAStageThatFailsItsCheckIsRecordedAndNotRetried() {
        let calls = Calls(), said = Said(), records = records()
        let updater = controller(calls, said: said, answer: { _, _ in Self.stableAnswer("99.1.0") }, records: records)
        updater.stageRelease = { _, _ in .failed("codesign integrity check failed") }
        updater.check(force: true)
        settle("the stage fails") { !said.flashes.isEmpty && !updater.running }
        XCTAssertEqual(said.flashes, ["✕ The update failed its check and was not installed"])
        XCTAssertFalse(updater.retryPending, "a build that fails its check is not fetched again within the hour")
        let all = rows(records)
        XCTAssertEqual(all.map(\.state), [.offered])
        XCTAssertEqual(all.map(\.because), ["codesign integrity check failed"])
    }

    func testABuildThisMacCannotRunIsRefusedForGood() {
        let calls = Calls(), said = Said(), records = records()
        let updater = controller(calls, said: said, answer: { _, _ in Self.stableAnswer("99.1.0") }, records: records)
        updater.stageRelease = { _, _ in .incompatible(version: "99.1.0", why: "needs macOS 28") }
        updater.check(force: false)
        settle("the build is refused") { !said.flashes.isEmpty && !updater.running }
        XCTAssertEqual(said.flashes, ["⚠ Lodestar 99.1.0 needs macOS 28, so this Mac stays on \(Lodestar.version)"])
        XCTAssertEqual(try? String(contentsOf: refused, encoding: .utf8), "v99.1.0")
        XCTAssertEqual(rows(records).map(\.state), [.refused])
        updater.check(force: false)
        settle("the next check ends") { calls.feeds.count == 2 && !updater.running }
        XCTAssertEqual(calls.downloads, 1, "a refused build is not downloaded again")
    }

    func testAPressOnAWaitingBuildSwapsItInAtOnce() {
        let calls = Calls(), said = Said(), records = records()
        let updater = controller(calls, said: said, answer: { _, _ in Self.stableAnswer("99.1.0") }, records: records)
        updater.check(force: false)
        settle("the build is ready") { updater.readyVersion == "99.1.0" }
        XCTAssertEqual(calls.swapped, [], "not quiet: it waits")
        updater.check(force: true)
        settle("the build is handed over") { calls.swapped == ["99.1.0"] }
        settle("the takeover is said") { !said.voices.isEmpty }
        XCTAssertEqual(said.voices, [UpdateController.Voice.takingOver("99.1.0").0])
        XCTAssertEqual(rows(records).map(\.state), [.applying])
    }

    func testAPressBeforeMainHearsAQuietCheckSaysOnlyTheTakeover() {
        let calls = Calls(), said = Said(), records = records()
        let updater = controller(calls, said: said, answer: { _, _ in Self.stableAnswer("99.1.0") }, records: records)
        updater.check(force: false)
        let limit = ContinuousClock.now + .seconds(5)
        while updater.readyVersion == nil, ContinuousClock.now < limit {}
        XCTAssertEqual(updater.readyVersion, "99.1.0")
        updater.check(force: true)
        settle("the build is handed over") { calls.swapped == ["99.1.0"] }
        settle("the takeover is said") { !said.voices.isEmpty }
        XCTAssertEqual(said.voices, [UpdateController.Voice.takingOver("99.1.0").0],
                       "what the quiet check found stays quiet, though main heard it after the press")
    }

    func testAPressBeforeMainHearsTheBuildIsReadyRecordsItAsApplied() throws {
        let calls = Calls(), said = Said(), records = records(), gate = DispatchSemaphore(value: 0)
        let updater = controller(calls, said: said, answer: { _, _ in Self.stableAnswer("99.1.0") }, records: records)
        let staging = try XCTUnwrap(root)
        updater.stageRelease = { _, _ in
            gate.wait()
            return .staged(version: "99.1.0", bundle: staging.appendingPathComponent("staged-99.1.0/lodestar.app"))
        }
        updater.check(force: false)
        settle("the download is recorded") { rows(records).map(\.state) == [.downloading] }
        // From here main does not turn its run loop until the press is made, so
        // every effect the run posts to main is still waiting when it lands.
        gate.signal()
        let limit = ContinuousClock.now + .seconds(5)
        while updater.readyVersion == nil, ContinuousClock.now < limit {}
        XCTAssertEqual(updater.readyVersion, "99.1.0")
        updater.check(force: true)
        settle("the build is handed over") { calls.swapped == ["99.1.0"] }
        XCTAssertEqual(rows(records).map(\.state), [.applying])
    }

    func testASwapLeavesItsMarkerAndWatchdogBeforeThePressReturns() {
        let calls = Calls(), records = records()
        let updater = controller(calls, answer: { _, _ in Self.stableAnswer("99.1.0") }, records: records)
        updater.check(force: false)
        settle("the build is ready") { updater.readyVersion == "99.1.0" }
        XCTAssertNil(try? String(contentsOf: updated, encoding: .utf8))
        updater.check(force: true)
        XCTAssertEqual(try? String(contentsOf: updated, encoding: .utf8), "99.1.0",
                       "a quit before main turns again still leaves the marker")
        XCTAssertEqual(calls.watched, ["99.1.0"], "and the watchdog that rolls back a build that cannot boot")
        XCTAssertEqual(calls.swapped, [], "the successor starts once the apply is recorded")
        settle("the build is handed over") { calls.swapped == ["99.1.0"] }
    }

    func testACheckDuringTheSwapRefusesAndNamesTheVersion() {
        let calls = Calls(), said = Said()
        let updater = controller(calls, said: said, answer: { _, _ in Self.stableAnswer("99.1.0") })
        updater.check(force: true)
        settle("the swap is made") { calls.swapped == ["99.1.0"] }
        XCTAssertTrue(updater.running)
        said.flashes = []
        updater.check(force: true)
        updater.check(force: false)
        XCTAssertEqual(said.flashes, ["⟲ Already updating to 99.1.0\nThe new build takes over on its own"])
        XCTAssertEqual(calls.feeds.count, 1)
        XCTAssertEqual(calls.swapped, ["99.1.0"])
    }

    func testAnEarlierUpdateLeftBehindDuringABusyCheckDoesNotBlockTheNextInstall() throws {
        let calls = Calls(), said = Said(), gate = Gate()
        let updater = controller(calls, said: said, answer: { _, _ in
            await gate.wait()
            return Self.stableAnswer("99.1.0")
        })
        let previous = install.deletingLastPathComponent().appendingPathComponent("lodestar.app.previous")
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        updater.check(force: false)
        settle("the check is asking") { calls.feeds.count == 1 }
        updater.handoverSettled()
        XCTAssertTrue(FileManager.default.fileExists(atPath: previous.path), "a busy run keeps it for now")
        gate.open()
        settle("the build is ready") { updater.readyVersion == "99.1.0" }
        updater.check(force: true)
        settle("the build is handed over") { calls.swapped == ["99.1.0"] }
        XCTAssertFalse(said.flashes.contains { $0.hasPrefix("⟲ An earlier update is still finishing") }, "\(said.flashes)")
    }
}
