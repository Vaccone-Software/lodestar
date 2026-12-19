@testable import lodestar
@testable import LodestarCore
@testable import LodestarEngine
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarShell
import XCTest

final class ScrollScenarioTests: XCTestCase {
    private func enterScroll(_ stage: Stage, file: StaticString = #filePath, line: UInt = #line) {
        stage.lode("`")
        XCTAssertTrue(stage.engine.pill.isVisible, "scroll mode wears the pill", file: file, line: line)
    }

    func testShiftMidGlideTriplesTheWheelAndSettlesOnRelease() {
        let stage = Stage()
        enterScroll(stage)

        XCTAssertTrue(stage.keyDown("j"), "a direction key is swallowed")
        stage.pump(until: { !stage.wheel.isEmpty })
        let slow = Set(stage.wheel.map { abs($0.dy) })
        XCTAssertEqual(slow, [15], "1800 px/s over 120 ticks")

        stage.wheel = []
        stage.shift(true)
        XCTAssertTrue(stage.scroller.fast)
        stage.pump(until: { !stage.wheel.isEmpty })
        XCTAssertEqual(Set(stage.wheel.map { abs($0.dy) }), [45])

        stage.wheel = []
        stage.shift(false)
        XCTAssertFalse(stage.scroller.fast)
        stage.pump(until: { !stage.wheel.isEmpty })
        XCTAssertEqual(Set(stage.wheel.map { abs($0.dy) }), [15])

        stage.keyUp("j")
        stage.wheel = []
        stage.settle(turns: 5)
        XCTAssertTrue(stage.wheel.isEmpty, "the glide stops the instant the key lifts")
    }

    func testShiftedDirectionIsFastFromTheFirstTick() {
        let stage = Stage()
        enterScroll(stage)

        stage.shift(true)
        stage.keyDown("j", shift: true)
        stage.pump(until: { !stage.wheel.isEmpty })
        XCTAssertEqual(Set(stage.wheel.map { abs($0.dy) }), [45])
        stage.keyUp("j", shift: true)
        stage.shift(false)
    }

    func testAimedRecordsThePointAndNamesTheWordInTheGuide() {
        let stage = Stage()
        enterScroll(stage)
        stage.scroller.aimed(at: CGPoint(x: 300, y: 400), label: "Threads")
        XCTAssertEqual(stage.scroller.aimPoint, CGPoint(x: 300, y: 400))
        XCTAssertEqual(stage.scroller.aimLabel, "Threads")
        XCTAssertTrue(stage.wheel.isEmpty, "an aim posts no wheel and no click")
    }

    func testSlashWithoutAWindowStaysInScroll() {
        let stage = Stage()
        enterScroll(stage)
        XCTAssertTrue(stage.press("/"), "swallowed by the mode")
        XCTAssertTrue(stage.press("d"), "still scroll's key")
        XCTAssertEqual(stage.wheel.count, 1, "the half page landed: scroll mode is still on")
    }

    func testZeroAndDollarGlideToTheHorizontalEdges() {
        let stage = Stage()
        enterScroll(stage)
        XCTAssertTrue(stage.press("0"))
        stage.pump(until: { !stage.wheel.isEmpty })
        XCTAssertTrue(stage.wheel.allSatisfy { $0.dy == 0 && $0.dx != 0 }, "horizontal only")
        let leftward = stage.wheel[0].dx
        stage.wheel = []
        XCTAssertTrue(stage.press("4", shift: true))
        stage.pump(until: { !stage.wheel.isEmpty })
        XCTAssertTrue(stage.wheel.allSatisfy { $0.dy == 0 && $0.dx != 0 })
        XCTAssertEqual(stage.wheel[0].dx, -leftward, "$ is the other edge")
    }

    func testAClickEndsScrollModeAndTheRecordSaysSo() {
        let stage = Stage()
        enterScroll(stage)
        _ = stage.press("d")
        _ = stage.press("k")
        stage.engine.pointerInterrupted(.click)
        XCTAssertNotEqual(stage.hud.owner, .guide, "the guide is down")
        XCTAssertFalse(stage.press("j"), "j passes through: the mode is over")
        let record = stage.lastScroll
        XCTAssertEqual(record?.action, "click")
        XCTAssertEqual(record?.pages, 1)
        XCTAssertEqual(record?.keys, 1)
        XCTAssertEqual(record?.aims, 0)
    }

    func testAHumanWheelEndsScrollMode() {
        let stage = Stage()
        enterScroll(stage)
        stage.engine.pointerInterrupted(.wheel)
        XCTAssertFalse(stage.press("j"), "the mode is over")
        XCTAssertEqual(stage.lastScroll?.action, "wheel")
    }

    func testEscapeRecordCountsEndsAndAims() {
        let stage = Stage()
        enterScroll(stage)
        _ = stage.press("g", shift: true)
        stage.scroller.noteAimOpened()
        stage.scroller.aimed(at: CGPoint(x: -5000, y: -5000), label: "Elsewhere")
        _ = stage.press("escape")
        let record = stage.lastScroll
        XCTAssertEqual(record?.action, "escape")
        XCTAssertEqual(record?.ends, 1)
        XCTAssertEqual(record?.aims, 1)
        XCTAssertEqual(record?.aimsLanded, 1)
        XCTAssertGreaterThanOrEqual(record?.seconds ?? -1, 0)
    }

    func testEntryWearsTheStandingPill() throws {
        let stage = Stage()
        enterScroll(stage)
        let state = stage.engine.pill.state
        XCTAssertEqual(state?.mode, .scroll)
        XCTAssertEqual(state?.listening, false)
        XCTAssertNil(state?.text)
        XCTAssertEqual(try ModePill.layout(for: XCTUnwrap(state)).first, .symbol(.scroll))
        XCTAssertFalse(try ModePill.layout(for: XCTUnwrap(state)).contains(.caret), "scroll is not listening")
    }

    func testALandedAimFoldsThePillToTheWord() throws {
        let stage = Stage()
        enterScroll(stage)
        stage.scroller.aimed(at: CGPoint(x: 300, y: 400), label: "Threads")
        let state = stage.engine.pill.state
        XCTAssertEqual(state?.text, "Threads")
        XCTAssertEqual(try ModePill.layout(for: XCTUnwrap(state)),
                       try [.symbol(.scroll), .text("Threads"), state?.icon == nil ? .appWord(XCTUnwrap(state?.app)) : .appIcon])
    }

    func testLeavingHidesThePill() {
        let stage = Stage()
        enterScroll(stage)
        _ = stage.press("escape")
        XCTAssertFalse(stage.engine.pill.isVisible)
        XCTAssertNil(stage.engine.pill.state)
    }

    func testTheSheetInsideScrollMode() {
        let stage = Stage()
        enterScroll(stage)
        XCTAssertTrue(stage.press("/", shift: true), "a plain ? is swallowed by the lens, never a door")
        XCTAssertFalse(stage.engine.cheatVisible, "and opens nothing")
        stage.hold()
        XCTAssertTrue(stage.press("/", shift: true), "lode ? is the one door")
        stage.release()
        XCTAssertTrue(stage.engine.doorPanel.isVisible, "the panel is up beside the page")
        XCTAssertEqual(stage.engine.doorPanel.door, .scroll)
        XCTAssertTrue(stage.engine.pill.isVisible, "and the mode is still up")
        XCTAssertTrue(stage.press("d"), "and still owns its keys")
        XCTAssertEqual(stage.wheel.count, 1)
        XCTAssertTrue(stage.engine.doorPanel.isVisible, "a key does not take the panel down")
        XCTAssertTrue(stage.press("escape"), "escape ends everything")
        XCTAssertFalse(stage.engine.doorPanel.isVisible)
        XCTAssertFalse(stage.engine.pill.isVisible)
    }

    func testStarQuestionMarkTakesTheScrollPanelDownAgain() {
        let stage = Stage()
        enterScroll(stage)
        for up in [true, false] {
            stage.hold()
            stage.press("/", shift: true)
            stage.release()
            XCTAssertEqual(stage.engine.doorPanel.isVisible, up)
        }
        XCTAssertTrue(stage.engine.pill.isVisible, "and the mode stays")
    }

    func testShiftDIsAFullPage() {
        let stage = Stage()
        enterScroll(stage)

        stage.press("d")
        XCTAssertEqual(stage.wheel.count, 1)
        let half = abs(stage.wheel[0].dy)
        XCTAssertGreaterThan(half, 0)

        stage.wheel = []
        stage.press("d", shift: true)
        XCTAssertEqual(stage.wheel.count, 1)
        let full = abs(stage.wheel[0].dy)
        XCTAssertLessThanOrEqual(abs(full - 2 * half), 1)
    }

    func testEveryVerbScrollsTheWayItNames() {
        let stage = Stage()
        enterScroll(stage)

        func first(_ verb: String, _ act: () -> Void) -> (dx: Int32, dy: Int32) {
            stage.wheel = []
            act()
            stage.pump(until: { !stage.wheel.isEmpty })
            XCTAssertFalse(stage.wheel.isEmpty, "\(verb) posted nothing")
            return stage.wheel.first ?? (0, 0)
        }
        func held(_ key: String) -> (dx: Int32, dy: Int32) {
            let tick = first(key) { stage.keyDown(key) }
            stage.keyUp(key)
            stage.settle(turns: 3)
            return tick
        }
        func edge(_ verb: String, _ act: () -> Void) -> (dx: Int32, dy: Int32) {
            stage.press("escape")
            stage.settle(turns: 3)
            enterScroll(stage)
            return first(verb, act)
        }

        XCTAssertLessThan(held("j").dy, 0, "j goes down the page")
        XCTAssertGreaterThan(held("k").dy, 0, "k goes up the page")
        XCTAssertLessThan(held("l").dx, 0, "l goes right")
        XCTAssertGreaterThan(held("h").dx, 0, "h goes left")
        XCTAssertLessThan(first("d") { stage.press("d") }.dy, 0, "d goes down half a page")
        XCTAssertGreaterThan(first("u") { stage.press("u") }.dy, 0, "u goes up half a page")
        XCTAssertLessThan(edge("G") { stage.press("g", shift: true) }.dy, 0, "G goes to the end")
        XCTAssertGreaterThan(edge("gg") { stage.press("g"); stage.press("g") }.dy, 0, "gg goes to the start")
        XCTAssertLessThan(edge("$") { stage.press("4", shift: true) }.dx, 0, "$ goes to the right edge")
        XCTAssertGreaterThan(edge("0") { stage.press("0") }.dx, 0, "0 goes to the left edge")
    }
}
