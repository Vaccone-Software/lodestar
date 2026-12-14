@testable import lodestar
@testable import LodestarEngine
@testable import LodestarNavigator
import XCTest

final class MenuLampScenarioTests: XCTestCase {
    private func watchLamp(_ stage: Stage) -> () -> [Bool] {
        var sent: [Bool] = []
        stage.engine.onChainActive = { sent.append($0) }
        return { sent }
    }

    func testAClickThatEndsScrollPutsTheLampOut() {
        let stage = Stage()
        let lamp = watchLamp(stage)
        stage.lode("`")
        XCTAssertEqual(lamp().last, true, "scroll lights the lamp")
        stage.engine.pointerInterrupted(.click)
        XCTAssertTrue(stage.engine.grammarState == .idle)
        XCTAssertEqual(lamp().last, false, "the click ended the lens, so the lamp is out")
    }

    func testTheHandsWheelThatEndsScrollPutsTheLampOut() {
        let stage = Stage()
        let lamp = watchLamp(stage)
        stage.lode("`")
        stage.engine.pointerInterrupted(.wheel)
        XCTAssertEqual(lamp().last, false)
    }

    func testKeepOpenedByShiftCommandVLightsTheLampAndAClickPutsItOut() {
        let stage = Stage()
        stage.seedClip("one")
        let lamp = watchLamp(stage)
        XCTAssertTrue(stage.openStrip())
        XCTAssertEqual(lamp().last, true, "Keep is a lens: the lamp is lit")
        stage.engine.clickedAway()
        XCTAssertEqual(lamp().last, false, "the click closed Keep")
    }

    func testTheLampIsSentOncePerChange() {
        let stage = Stage()
        let lamp = watchLamp(stage)
        stage.lode("`")
        _ = stage.press("j")
        _ = stage.press("k")
        _ = stage.press("escape")
        XCTAssertEqual(lamp(), [true, false])
    }
}
