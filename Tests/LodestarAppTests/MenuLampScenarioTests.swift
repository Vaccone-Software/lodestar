import XCTest
@testable import lodestar
@testable import LodestarCore

/// The menu bar's lamp is lit while the engine is anywhere but idle, and
/// dark the moment it is idle again, whatever ended the lens: a key, a
/// click, the hand's own wheel, or ⇧⌘V.
final class MenuLampScenarioTests: XCTestCase {

    /// Every value the lamp was sent, in order.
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

    /// Keep opens on ⇧⌘V, outside lode: the lamp lights for it, and a
    /// click that closes it puts the lamp out.
    func testKeepOpenedByShiftCommandVLightsTheLampAndAClickPutsItOut() {
        let stage = Stage()
        stage.seedClip("one")
        let lamp = watchLamp(stage)
        XCTAssertTrue(stage.openStrip())
        XCTAssertEqual(lamp().last, true, "Keep is a lens: the lamp is lit")
        stage.engine.clickedAway()
        XCTAssertEqual(lamp().last, false, "the click closed Keep")
    }

    /// The lamp says each change once: a key that moves within a lens does
    /// not send it again.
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
