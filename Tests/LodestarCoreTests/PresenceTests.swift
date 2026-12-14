@testable import LodestarWindows
import XCTest

final class PresenceTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testAClosedDeviceHoldsNothing() {
        XCTAssertFalse(Presence.microphoneHolds(openSince: nil, now: now))
    }

    func testAnOpenDeviceHolds() {
        XCTAssertTrue(Presence.microphoneHolds(openSince: now, now: now))
        XCTAssertTrue(Presence.microphoneHolds(openSince: now.addingTimeInterval(-3600),
                                               now: now))
    }

    func testPastTheCeilingItStopsCounting() {
        let stuck = now.addingTimeInterval(-Presence.microphoneCeiling - 1)
        XCTAssertFalse(Presence.microphoneHolds(openSince: stuck, now: now))
    }

    func testTheCeilingIsInclusive() {
        let exactly = now.addingTimeInterval(-Presence.microphoneCeiling)
        XCTAssertTrue(Presence.microphoneHolds(openSince: exactly, now: now))
    }

    func testTheCeilingOutlastsAnyPlausibleCall() {
        XCTAssertGreaterThanOrEqual(Presence.microphoneCeiling, 3 * 3600)
    }
}
