@testable import lodestar
@testable import LodestarEngine
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarShell
import XCTest

final class TapRecoveryScenarioTests: XCTestCase {
    private func chainInFlight(_ stage: Stage) {
        stage.hold()
        stage.press("'")
        guard case .chain = stage.engine.grammarState else {
            return XCTFail("a chain is under way: \(stage.engine.grammarState)")
        }
    }

    func testATapOutageMidChainLeavesTheKeyboardFree() {
        let stage = Stage()
        chainInFlight(stage)
        stage.tapDisabled()
        XCTAssertEqual(stage.engine.grammarState, .idle, "what was in flight is forgotten")
        XCTAssertFalse(stage.press("a"), "the next letter reaches the app")
        XCTAssertFalse(stage.press("s"))
    }

    func testAnInterruptionByInputRecoversTheSameWay() {
        let stage = Stage()
        chainInFlight(stage)
        stage.tapDisabled(byTimeout: false)
        XCTAssertEqual(stage.engine.grammarState, .idle)
        XCTAssertFalse(stage.press("a"))
    }

    func testALensLetsTheKeysGoAfterAnOutage() {
        let stage = Stage()
        stage.lode("`")
        XCTAssertEqual(stage.engine.grammarState, .scroll)
        stage.tapDisabled()
        XCTAssertEqual(stage.engine.grammarState, .idle)
        XCTAssertFalse(stage.engine.pill.isVisible, "the lens's pill goes with it")
        XCTAssertFalse(stage.press("j"), "j is a letter again")
    }

    func testLodeHeldThroughAnOutageStartsAFreshGesture() {
        let stage = Stage()
        chainInFlight(stage)
        stage.tapDisabled(lodeStillDown: true)
        XCTAssertEqual(stage.engine.grammarState, .idle)
        stage.press("space")
        stage.pump(until: { stage.searcher.isVisible })
        stage.release()
        stage.press("escape")
        XCTAssertFalse(stage.press("a"), "and after it, letters are letters")
    }

    func testAGestureWorksAgainAfterAnOutage() {
        let stage = Stage()
        stage.hold()
        stage.tapDisabled()
        stage.lode("space")
        stage.pump(until: { stage.searcher.isVisible })
        stage.press("escape")
    }

    private func watching(_ stage: Stage) -> (resets: () -> Int, stranded: () -> [KeyPress]) {
        var resets = 0
        var stranded: [KeyPress] = []
        stage.engine.onTapReset = { resets += 1 }
        stage.engine.onHumanPress = { if $0.hold == nil { stranded.append($0) } }
        return ({ resets }, { stranded })
    }

    func testAWatchdogReviveResetsAsTheTapsOwnNoticeDoes() {
        let stage = Stage()
        let seen = watching(stage)
        XCTAssertFalse(stage.keyDown("j"))
        stage.clock.advance(by: 30)
        stage.engine.watchTap(alive: false, revive: { true }, drop: {}, trusted: { true }, rebuild: { true })
        XCTAssertEqual(seen.resets(), 1, "the outage is counted")
        XCTAssertEqual(seen.stranded().count, 1, "the press whose release was lost leaves with no hold")
    }

    func testARebuiltTapResetsAsTheTapsOwnNoticeDoes() {
        let stage = Stage()
        let seen = watching(stage)
        XCTAssertFalse(stage.keyDown("j"))
        stage.clock.advance(by: 30)
        stage.engine.watchTap(alive: false, revive: { false }, drop: {}, trusted: { true }, rebuild: { true })
        XCTAssertEqual(seen.resets(), 1)
        XCTAssertEqual(seen.stranded().count, 1)
    }

    func testEachKindOfLostTapIsAnnounced() {
        let stage = Stage()
        var lost: [BlindKind] = []
        stage.engine.onTapLost = { kind, _ in lost.append(kind) }
        stage.engine.watchTap(alive: nil, revive: { false }, drop: {}, trusted: { false }, rebuild: { false })
        stage.engine.watchTap(alive: nil, revive: { false }, drop: {}, trusted: { false }, rebuild: { false })
        stage.engine.watchTap(alive: nil, revive: { false }, drop: {}, trusted: { true }, rebuild: { false })
        stage.engine.watchTap(alive: nil, revive: { false }, drop: {}, trusted: { true }, rebuild: { false })
        XCTAssertEqual(lost, [.untrusted, .tapOff], "trust given back with the tap still off is a new outage, said once")
    }

    func testAKeyHeldAndRepeatingIsTimedNotStranded() {
        let stage = Stage()
        var timed: [KeyPress] = []
        stage.engine.onHumanPress = { timed.append($0) }
        stage.keyDown("j")
        stage.clock.advance(by: 6)
        stage.pressRepeat("j")
        stage.clock.advance(by: 1)
        stage.keyUp("j")
        XCTAssertEqual(timed.count, 1, "one press, never stranded")
        XCTAssertEqual(timed.first?.hold ?? 0, 7, accuracy: 0.01, "timed over the whole hold")
    }

    func testPressesInFlightAreStrandedNotTimed() {
        let stage = Stage()
        var stranded: [KeyPress] = []
        stage.engine.onHumanPress = {
            press in if press.hold == nil {
                stranded.append(press)
            }
        }
        var resets = 0
        stage.engine.onTapReset = { resets += 1 }
        XCTAssertFalse(stage.keyDown("j"))
        stage.clock.advance(by: 30)
        stage.tapDisabled()
        XCTAssertEqual(resets, 1, "the outage is counted")
        XCTAssertEqual(stranded.count, 1, "the press whose release was lost leaves with no hold")
        var timed: [KeyPress] = []
        stage.engine.onHumanPress = { timed.append($0) }
        stage.keyUp("j")
        XCTAssertFalse(timed.contains { ($0.hold ?? 0) > 1 }, "no hold measured across the outage")
    }
}
