@testable import lodestar
@testable import LodestarRecords
import XCTest

final class HealthScenarioTests: XCTestCase {
    private var stage: Stage!

    override func setUp() {
        super.setUp()
        stage = Stage()
    }

    override func tearDown() {
        stage = nil
        super.tearDown()
    }

    func testARawPressNamesTheHandAndTheKindAndNeverTheKey() throws {
        stage.pressHeld("a", for: 0.085)
        stage.pressHeld("j", for: 0.11, shift: true)
        stage.pressHeld("space", for: 0.07)
        XCTAssertEqual(stage.presses.count, 3)
        let a = stage.presses[0], j = stage.presses[1], space = stage.presses[2]
        XCTAssertEqual(a.hand, .left)
        XCTAssertEqual(a.kind, .letter)
        XCTAssertEqual(try XCTUnwrap(a.hold), 0.085, accuracy: 0.002)
        XCTAssertFalse(a.gesture)
        XCTAssertFalse(a.shift)
        XCTAssertEqual(j.hand, .right)
        XCTAssertTrue(j.shift)
        XCTAssertFalse(j.chord)
        XCTAssertEqual(space.hand, .thumb)
        XCTAssertEqual(space.kind, .space)
        XCTAssertTrue(space.isTyping)
    }

    func testADeclaredKeyLandsInTheStoreUnderItsFinger() {
        stage.health.setFingerMap(FingerMap(["kb": [.enter: FingerMap.Placement(.right, .thumb)]]))
        stage.health.forceKeyboardForTesting("kb")
        stage.pressHeld("return", for: 0.08)
        stage.pressHeld("a", for: 0.085)
        stage.health.drainForTesting()
        stage.health.flush()
        let keys = stage.directory.appendingPathComponent(KeyStore.subdirectory)
        let presses = KeyStore.days(in: keys).flatMap { KeyStore.presses(day: $0, in: keys, ring: SealedFixture.vault(stage.directory).ring(.health)) }
        XCTAssertEqual(presses.count, 2)
        XCTAssertEqual(presses[0].kind, .enter)
        XCTAssertEqual(presses[0].finger, .thumb, "declared")
        XCTAssertEqual(presses[0].hand, .other, "the hand column is not the map's to move")
        XCTAssertEqual(presses[1].finger, .pinky, "a letter keeps its column")
        XCTAssertEqual(presses[0].relabeled(by: FingerMap(), keyboard: "kb").finger, .thumb,
                       "the stored finger is what the tap wrote")
    }

    func testTheRealMonitorKeepsThePressesInItsRawStore() {
        stage.pressHeld("a", for: 0.085)
        stage.pressHeld("j", for: 0.11, shift: true)
        stage.health.drainForTesting()
        stage.health.flush()
        let keys = stage.directory.appendingPathComponent(KeyStore.subdirectory)
        let presses = KeyStore.days(in: keys).flatMap { KeyStore.presses(day: $0, in: keys, ring: SealedFixture.vault(stage.directory).ring(.health)) }
        XCTAssertEqual(presses.count, 2)
        XCTAssertEqual(presses.map(\.finger), [.pinky, .index])
        XCTAssertEqual(presses.map(\.hand), [.left, .right])
        XCTAssertTrue(presses[1].modifiers.contains(.shift))
    }

    func testTheWindowAQuitClosesIsDressedLikeAnyOther() throws {
        for key in ["a", "s", "d", "f", "j", "k", "l"] {
            stage.pressHeld(key, for: 0.09)
        }
        stage.health.drainForTesting()
        stage.health.flush()
        stage.observations.flush()
        let window = try XCTUnwrap(stage.observations.healthLog.recent(days: 30, now: stage.clock.now.addingTimeInterval(1))
            .last { $0.kind == .window }?.window)
        XCTAssertNotNil(window.keyboards, "the devices attached")
        XCTAssertNotNil(window.pointers)
    }

    func testAGestureIsARawPressMarkedAsOne() {
        _ = stage.lode("a")
        XCTAssertTrue(stage.presses.contains { $0.gesture },
                      "a swallowed press should be recorded as a gesture")
        XCTAssertFalse(stage.presses.contains { $0.gesture && $0.isTyping })
    }

    func testAPressIsTimedFromItsOwnKeyDown() throws {
        stage.pressHeld("a", for: 0.085)
        stage.pressHeld("s", for: 0.11)
        XCTAssertEqual(stage.holds.count, 2)
        XCTAssertEqual(stage.holds[0], 0.085, accuracy: 0.002)
        XCTAssertEqual(stage.holds[1], 0.11, accuracy: 0.002)
        let pulse = try XCTUnwrap(stage.pulse.flush(now: stage.clock.now))
        XCTAssertEqual(pulse.holdN, 2)
        XCTAssertEqual(pulse.keys, 2)
        XCTAssertEqual(pulse.holdHist?.total, 2)
    }

    func testARepeatedKeyIsNeverTimed() {
        stage.pressRepeatedThenRelease("j", for: 2.5)
        XCTAssertTrue(stage.holds.isEmpty,
                      "the hand made one press; the OS made the rest, and neither has a hold")
    }

    func testASwallowedKeyIsStillAPressAHandMade() throws {
        stage.hold()
        let swallowed = stage.pressHeld("g", for: 0.07)
        stage.release()
        XCTAssertTrue(swallowed, "a chain letter is swallowed, which is the point of the case")
        XCTAssertEqual(stage.holds.count, 1)
        XCTAssertEqual(try XCTUnwrap(stage.holds.first), 0.07, accuracy: 0.002)
    }

    func testPostedInputIsNotAHand() {
        stage.pressHeld("a", for: 0.09, posted: true)
        XCTAssertTrue(stage.holds.isEmpty)
        XCTAssertNil(stage.pulse.flush(now: stage.clock.now),
                     "nothing a process posted ever opened a window")
    }

    func testAQuietStretchEndsTheBout() throws {
        stage.pressHeld("a", for: 0.08)
        stage.clock.advance(by: 60)
        stage.pressHeld("s", for: 0.08)
        stage.clock.advance(by: HealthPulse.boutGap + 30)
        stage.pressHeld("d", for: 0.08)
        let first = try XCTUnwrap(stage.pulses.first)
        XCTAssertEqual(first.keys, 2, "the bout that ended, closed whole")
        XCTAssertEqual(first.boutIndex, 0)
        let second = try XCTUnwrap(stage.pulse.flush(now: stage.clock.now))
        XCTAssertEqual(second.keys, 1)
        XCTAssertEqual(second.boutIndex, 0, "and the new bout counts from zero")
        XCTAssertEqual(second.ikN, 0)
        XCTAssertNil(second.ikTailN, "ten minutes of nothing is not a gap of typing")
    }

    func testTheCorrectionKeyIsStillTheOnlyNamedOne() throws {
        stage.pressHeld("a", for: 0.08)
        stage.pressHeld("delete", for: 0.06)
        stage.pressHeld("delete", for: 0.06)
        let pulse = try XCTUnwrap(stage.pulse.flush(now: stage.clock.now))
        XCTAssertEqual(pulse.keys, 3)
        XCTAssertEqual(pulse.backspaces, 2)
        XCTAssertEqual(pulse.holdN, 3, "every press timed, and not one of them named")
    }
}
