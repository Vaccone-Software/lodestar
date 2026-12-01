import AppKit
import XCTest
@testable import lodestar
@testable import LodestarCore

/// The focus record is the transition structure: which app follows which.
/// The focus going unknown and coming back to the window it left (an app
/// with no window in front between) is no transition and is not recorded.
final class ActionsFocusLedgerTests: XCTestCase {
    private var world: StandInActionsWorld!

    override func setUpWithError() throws {
        try super.setUpWithError()
        world = try StandInActionsWorld()
        world.actions.attach()
    }

    override func tearDown() {
        world?.close()
        world = nil
        super.tearDown()
    }

    private var focusRecords: [String] {
        world.observations.flush()
        return world.observations.log.recent(days: 30, now: Date().addingTimeInterval(1))
            .filter { $0.kind == .focus }.compactMap(\.app)
    }

    /// Finder over the desktop comes to the front: it names no window, so
    /// nothing is focused.
    private func windowlessAppInFront() {
        let finder: pid_t = 989_898
        world.model.frontmostPid = { finder }
        world.model.activatedForTesting(.init(pid: finder, name: "Finder", bundleID: "com.apple.finder"))
        XCTAssertNil(world.model.focusedID)
    }

    private func focus(_ index: Int) {
        let id = world.ids[index]
        guard let window = world.model.window(id) else { return XCTFail("no window \(id)") }
        world.model.frontmostPid = { window.pid }
        world.model.stand(window)
    }

    func testComingBackToTheSameWindowIsNotRecordedAgain() {
        focus(0)
        windowlessAppInFront()
        focus(0)
        XCTAssertEqual(focusRecords, ["ghostty"], "Ghostty after Ghostty is no transition")
        focus(1)
        windowlessAppInFront()
        focus(0)
        XCTAssertEqual(focusRecords, ["ghostty", "brave", "ghostty"])
    }

    /// A window parked meanwhile and reached again by an outside road is
    /// pulled back into view: that return is recorded, as a pull.
    func testComingBackToAParkedWindowIsRecordedAsAPull() throws {
        let (g, s) = (world.ids[0], world.ids[2])
        world.actions.summon(.app("Ghostty"), beside: false, via: .graph)
        focus(0)
        world.actions.summon(.app("Slack"), beside: false, via: .graph)
        XCTAssertEqual(world.members, [s])
        XCTAssertTrue(world.parking.isParked(g), "the replace parked Ghostty")
        windowlessAppInFront()
        focus(0)
        XCTAssertFalse(world.parking.isParked(g), "the outside road unparked it")
        world.observations.flush()
        let last = world.observations.log.recent(days: 30, now: Date().addingTimeInterval(1))
            .last { $0.kind == .focus }
        XCTAssertEqual(last?.app, "ghostty")
        XCTAssertEqual(last?.pulled, true, "the return pulled it back into view")
    }
}
