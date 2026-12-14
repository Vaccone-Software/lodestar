import CoreGraphics
@testable import lodestar
@testable import LodestarRecords
import XCTest

final class HealthMonitorStressTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-health-stress-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func mouse(_ type: CGEventType, at point: CGPoint) -> CGEvent {
        let source = CGEventSource(stateID: .hidSystemState)
        let event = if type == .scrollWheel {
            CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                    wheel1: -3, wheel2: 0, wheel3: 0)!
        } else {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                    mouseButton: .left)!
        }
        event.setIntegerValueField(.eventSourceStateID, value: Coach.hidSystemStateID)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        return event
    }

    func testBothTapsAtOnceNeverBlockAndTheStoresFill() {
        let monitor = HealthMonitor(directory: directory, vault: SealedFixture.vault(directory))
        monitor.listensToTheMouse = false
        monitor.setEnabled(true)
        let iterations = 2000
        let mouseDone = expectation(description: "mouse side")
        let keyDone = expectation(description: "key side")
        let base = Date()

        Thread {
            let point = CGPoint(x: 40, y: 40)
            for i in 0 ..< iterations {
                let type: CGEventType = [.mouseMoved, .mouseMoved, .leftMouseDown, .leftMouseUp, .scrollWheel][i % 5]
                monitor.sawMouse(type: type, event: self.mouse(type, at: point))
            }
            mouseDone.fulfill()
        }.start()

        Thread {
            for i in 0 ..< iterations {
                let now = base.addingTimeInterval(Double(i) * 0.15)
                monitor.noteKey(backspace: i % 9 == 0, at: now)
                monitor.notePress(KeyPress(down: now, hold: 0.09, hand: i % 2 == 0 ? .left : .right,
                                           kind: .letter, finger: .index))
                monitor.noteHold(0.09, at: now)
            }
            keyDone.fulfill()
        }.start()

        wait(for: [mouseDone, keyDone], timeout: 10)
        monitor.drainForTesting()
        monitor.tick(now: base.addingTimeInterval(600))
        monitor.drainForTesting()
        monitor.setEnabled(false)

        let keyDir = directory.appendingPathComponent(KeyStore.subdirectory)
        let keyDays = KeyStore.days(in: keyDir)
        XCTAssertFalse(keyDays.isEmpty)
        let presses = keyDays.flatMap { KeyStore.presses(day: $0, in: keyDir, ring: SealedFixture.vault(directory).ring(.health)) }
        XCTAssertEqual(presses.count, iterations)
        let pointerDir = directory.appendingPathComponent(PointerStore.subdirectory)
        let records = PointerStore.days(in: pointerDir).flatMap { PointerStore.records(day: $0, in: pointerDir, ring: SealedFixture.vault(directory).ring(.health)) }
        let clicks = records.filter {
            if case .click = $0 {
                true
            } else {
                false
            }
        }
        XCTAssertEqual(clicks.count, iterations / 5)
    }
}
