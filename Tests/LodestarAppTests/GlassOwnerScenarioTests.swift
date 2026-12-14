@testable import lodestar
@testable import LodestarCore
@testable import LodestarEngine
@testable import LodestarNavigator
@testable import LodestarShell
import XCTest

final class GlassOwnerScenarioTests: XCTestCase {
    func testLiftingLodeLeavesAFlashThatArrivedDuringThePeek() {
        let stage = Stage()
        stage.hold()
        stage.clock.advance(by: 0.5)
        XCTAssertTrue(stage.engine.isPeeking, "held past the wait, the peek is up")
        XCTAssertEqual(stage.hud.owner, .guide)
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

    func testAnOutageResetLeavesAFlash() {
        let stage = Stage()
        stage.hold()
        _ = stage.press("b")
        stage.release()
        XCTAssertTrue(stage.engine.grammarState != .idle, "the chain waits for its letter")
        stage.hud.flash("✕ That disk did not answer in time")
        stage.tapDisabled()
        XCTAssertEqual(stage.engine.grammarState, .idle)
        XCTAssertEqual(stage.hud.owner, .flash, "the flash is not the reset's to take down")
    }

    func testAnOutageResetTakesTheGuideDown() {
        let stage = Stage()
        stage.hold()
        _ = stage.press("b")
        stage.release()
        stage.clock.advance(by: 3)
        XCTAssertEqual(stage.hud.owner, .guide, "the chain's guide is up")
        stage.tapDisabled()
        XCTAssertEqual(stage.hud.owner, SurfaceOwner.none)
    }

    func testTheCoachHidesOnlyItsChip() {
        let stage = Stage()
        stage.hud.flash("✕ That disk did not answer in time")
        stage.coach.hideChip()
        XCTAssertEqual(stage.hud.owner, .flash)
        stage.raiseChip()
        stage.coach.hideChip()
        XCTAssertEqual(stage.hud.owner, SurfaceOwner.none)
    }
}
