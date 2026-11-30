import XCTest
@testable import lodestar
@testable import LodestarCore

/// Taking the glass down is its owner's to do: the peek takes down the
/// peek's guide, never a flash that arrived on its own while lode was held.
final class GlassOwnerScenarioTests: XCTestCase {

    func testLiftingLodeLeavesAFlashThatArrivedDuringThePeek() {
        let stage = Stage()
        stage.hold()
        stage.clock.advance(by: 0.5)
        XCTAssertTrue(stage.engine.isPeeking, "held past the wait, the peek is up")
        XCTAssertEqual(stage.hud.owner, .guide)
        // Something off the keyboard speaks while the thumb is down.
        stage.hud.flash("✕ That disk did not answer in time")
        XCTAssertEqual(stage.hud.owner, .flash)
        stage.release()
        XCTAssertFalse(stage.engine.isPeeking)
        XCTAssertEqual(stage.hud.owner, .flash, "the flash is not the peek's to take down")
        XCTAssertEqual(stage.hud.titleText, "That disk did not answer in time")
    }

    func testLiftingLodeStillTakesThePeekDown() {
        let stage = Stage()
        stage.hold()
        stage.clock.advance(by: 0.5)
        XCTAssertEqual(stage.hud.owner, .guide)
        stage.release()
        XCTAssertEqual(stage.hud.owner, SurfaceOwner.none)
    }

    func testHidingForAnOwnerLeavesAnotherOwnersGlass() {
        let stage = Stage()
        stage.hud.flash("✕ Nothing kept")
        stage.hud.hide(.guide)
        XCTAssertEqual(stage.hud.owner, .flash)
        stage.hud.hide(.flash)
        XCTAssertEqual(stage.hud.owner, SurfaceOwner.none)
    }
}
