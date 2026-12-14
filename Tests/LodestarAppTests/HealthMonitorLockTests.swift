import CoreGraphics
@testable import lodestar
@testable import LodestarRecords
import XCTest

final class HealthMonitorLockTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-health-lock-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func human(_ event: CGEvent) -> CGEvent {
        event.setIntegerValueField(.eventSourceStateID, value: Coach.hidSystemStateID)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        return event
    }

    private func click() -> CGEvent {
        human(CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: .leftMouseDown,
                      mouseCursorPosition: CGPoint(x: 10, y: 10), mouseButton: .left)!)
    }

    private func scroll() -> CGEvent {
        human(CGEvent(scrollWheelEvent2Source: CGEventSource(stateID: .hidSystemState), units: .pixel,
                      wheelCount: 1, wheel1: -3, wheel2: 0, wheel3: 0)!)
    }

    private func assertReturns(_ label: String, _ work: @escaping () -> Void) {
        let returned = expectation(description: label)
        Thread { work(); returned.fulfill() }.start()
        wait(for: [returned], timeout: 3)
    }

    func testAClickNeverBlocksTheTapThread() {
        let monitor = HealthMonitor(directory: directory, vault: SealedFixture.vault(directory))
        let event = click()
        assertReturns("click") { monitor.sawMouse(type: .leftMouseDown, event: event) }
        let again = click()
        assertReturns("second click") { monitor.sawMouse(type: .leftMouseDown, event: again) }
    }

    func testAScrollNeverBlocksTheTapThread() {
        let monitor = HealthMonitor(directory: directory, vault: SealedFixture.vault(directory))
        let event = scroll()
        assertReturns("scroll") { monitor.sawMouse(type: .scrollWheel, event: event) }
    }

    func testAClickThenAKeyOnAnotherThreadBothReturn() {
        let monitor = HealthMonitor(directory: directory, vault: SealedFixture.vault(directory))
        let event = click()
        assertReturns("click") { monitor.sawMouse(type: .leftMouseDown, event: event) }
        let key = expectation(description: "key")
        DispatchQueue.main.async {
            monitor.noteKey(backspace: false)
            key.fulfill()
        }
        wait(for: [key], timeout: 3)
    }

    func testTheInstallNameWaitsForTheFirstDayFile() {
        _ = HealthMonitor(directory: directory, vault: SealedFixture.vault(directory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("install-id").path))
    }
}
