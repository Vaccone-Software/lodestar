@testable import lodestar
@testable import LodestarRecords
import XCTest

final class HealthEraTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-health-era-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testAHungSettingsReadNeverHoldsTheMainThread() {
        let observations = ObservationStore(file: directory.appendingPathComponent("observations.json"), vault: SealedFixture.vault(directory.appendingPathComponent("observations.json").deletingLastPathComponent()),
                                            log: SealedFixture.eventLog(directory.appendingPathComponent("events.jsonl")))
        observations.setHealthEnabled(true)
        let health = HealthMonitor(directory: directory, vault: SealedFixture.vault(directory))
        health.observations = observations
        health.listensToTheMouse = false
        let hung = DispatchSemaphore(value: 0)
        let reads = NSLock()
        var readCount = 0
        var answered = 0
        health.readSettings = {
            reads.withLock { readCount += 1 }
            _ = hung.wait(timeout: .now() + 5)
            reads.withLock { answered += 1 }
            return InputSettings()
        }

        let started = Date()
        health.setEnabled(true)
        for minute in 1 ... 3 {
            health.tick(now: started.addingTimeInterval(Double(minute) * 60))
        }
        XCTAssertEqual(reads.withLock { answered }, 0, "main came straight back")

        hung.signal()
        health.drainErasForTesting()
        Stage.pump()
        XCTAssertEqual(reads.withLock { readCount }, 1, "one check out at a time; the minutes behind it skipped")
        observations.flush()
        let eras = observations.healthLog.recent(days: 30, now: Date().addingTimeInterval(1)).filter { $0.kind == .era }
        XCTAssertEqual(eras.count, 1, "the check that did return is written down")
        health.setEnabled(false)
    }

    private func world() -> (health: HealthMonitor, observations: ObservationStore) {
        let observations = ObservationStore(file: directory.appendingPathComponent("observations.json"),
                                            vault: SealedFixture.vault(directory),
                                            log: SealedFixture.eventLog(directory.appendingPathComponent("events.jsonl")))
        observations.setHealthEnabled(true)
        let health = HealthMonitor(directory: directory, vault: SealedFixture.vault(directory))
        health.observations = observations
        health.listensToTheMouse = false
        health.readSettings = { InputSettings() }
        return (health, observations)
    }

    private func written(_ kind: ObservationEvent.Kind, in observations: ObservationStore) -> [ObservationEvent] {
        observations.flush()
        return observations.healthLog.recent(days: 30, now: Date().addingTimeInterval(1)).filter { $0.kind == kind }
    }

    func testARecordStartedAfterAClearSaysWhichKeyboardItIsAbout() {
        let (health, observations) = world()
        health.setEnabled(true)
        health.drainErasForTesting()
        Stage.pump()
        XCTAssertEqual(written(.era, in: observations).count, 1)

        health.forgetBuffered()
        observations.clearHealth()
        XCTAssertEqual(written(.era, in: observations).count, 0)
        health.startOver()
        health.drainErasForTesting()
        Stage.pump()
        XCTAssertEqual(written(.era, in: observations).count, 1, "the new record opens with its era")
        health.setEnabled(false)
    }

    func testKeysCountedBeforeANewRecordNeverReachIt() {
        let (health, observations) = world()
        health.setEnabled(true)
        let now = Date()
        for index in 0 ..< 50 {
            health.noteKey(backspace: false, at: now.addingTimeInterval(Double(index) * 0.1 - 60))
            health.notePress(KeyPress(down: now.addingTimeInterval(Double(index) * 0.1 - 60), hold: 0.09, hand: .left,
                                      kind: .letter, finger: .index))
        }
        health.drainForTesting()
        health.forgetBuffered()
        health.startOver()
        health.flush()
        Stage.pump()
        XCTAssertEqual(written(.pulse, in: observations).count, 0, "what the hand did before is gone with the rest")
        XCTAssertEqual(written(.window, in: observations).count, 0)
        health.setEnabled(false)
    }

    func testAnEraReadBeforeAClearIsReadAgainAfterIt() {
        let (health, observations) = world()
        let gate = DispatchSemaphore(value: 0)
        let reads = NSLock()
        var count = 0
        health.readSettings = {
            if reads.withLock({ count += 1; return count }) == 1 {
                _ = gate.wait(timeout: .now() + 20)
            }
            return InputSettings()
        }
        health.setEnabled(true)
        health.forgetBuffered()
        observations.clearHealth()
        health.startOver()
        gate.signal()
        for _ in 0 ..< 3 {
            health.drainErasForTesting()
            Stage.pump()
        }
        XCTAssertEqual(reads.withLock { count }, 2)
        XCTAssertEqual(written(.era, in: observations).count, 1, "the new record opens with one era")
        health.setEnabled(false)
    }
}
