import CoreGraphics
@testable import LodestarEngine
import XCTest

final class KeyGateTests: XCTestCase {
    private let a: Int64 = 0
    private let v: Int64 = 9
    private let quiet = KeyQuiet.Reading(quiet: true, trigger: .rightCommand, keepsShortcut: true)
    private let busy = KeyQuiet.Reading(quiet: false, trigger: .rightCommand, keepsShortcut: true)
    private let rightLode = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | EngineCore.rightCommandBit)
    private let leftCommand = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | EngineCore.leftCommandBit)

    func testTypingWhileLodestarIsQuietPassesWithoutAsking() {
        var gate = KeyGate()
        XCTAssertEqual(gate.verdict(.keyDown, flags: [], keycode: a, quiet: quiet), .pass)
        XCTAssertEqual(gate.verdict(.keyUp, flags: [], keycode: a, quiet: quiet), .pass)
        XCTAssertEqual(gate.verdict(.flagsChanged, flags: .maskShift, keycode: 56, quiet: quiet), .pass)
        XCTAssertEqual(gate.verdict(.keyDown, flags: .maskShift, keycode: a, quiet: quiet), .pass)
        XCTAssertEqual(gate.verdict(.keyDown, flags: leftCommand, keycode: a, quiet: quiet), .pass)
    }

    func testAnOpenSurfaceAsksForEveryKeyButModifiersStillPass() {
        var gate = KeyGate()
        XCTAssertEqual(gate.verdict(.keyDown, flags: [], keycode: a, quiet: busy), .ask)
        XCTAssertEqual(gate.verdict(.keyUp, flags: [], keycode: a, quiet: busy), .ask)
        XCTAssertEqual(gate.verdict(.flagsChanged, flags: .maskShift, keycode: 56, quiet: busy), .pass)
    }

    func testAKeyUnderTheLodeAsks() {
        var gate = KeyGate()
        XCTAssertEqual(gate.verdict(.flagsChanged, flags: rightLode, keycode: 54, quiet: quiet), .pass)
        XCTAssertEqual(gate.verdict(.keyDown, flags: rightLode, keycode: a, quiet: quiet), .ask)
        XCTAssertEqual(gate.verdict(.keyDown, flags: EngineCore.meh, keycode: a, quiet: quiet), .ask)
    }

    func testTheKeyAfterTheLodeIsLetGoAsksOnceForATap() {
        var gate = KeyGate()
        _ = gate.verdict(.flagsChanged, flags: rightLode, keycode: 54, quiet: quiet)
        _ = gate.verdict(.flagsChanged, flags: [], keycode: 54, quiet: quiet)
        XCTAssertEqual(gate.verdict(.flagsChanged, flags: .maskShift, keycode: 56, quiet: quiet), .pass)
        XCTAssertEqual(gate.verdict(.keyDown, flags: .maskShift, keycode: a, quiet: quiet), .ask)
        XCTAssertEqual(gate.verdict(.keyDown, flags: [], keycode: a, quiet: quiet), .pass)
    }

    func testTheTriggerDecidesWhichCommandIsTheLode() {
        var gate = KeyGate()
        let left = KeyQuiet.Reading(quiet: true, trigger: .leftCommand, keepsShortcut: false)
        XCTAssertEqual(gate.verdict(.keyDown, flags: leftCommand, keycode: a, quiet: left), .ask)
        XCTAssertEqual(gate.verdict(.keyDown, flags: rightLode, keycode: a, quiet: left), .pass)
    }

    func testKeepsShortcutAsksOnlyWhenKeepIsOn() {
        var gate = KeyGate()
        let shortcut: CGEventFlags = [.maskCommand, .maskShift]
        XCTAssertEqual(gate.verdict(.keyDown, flags: shortcut, keycode: v, quiet: quiet), .ask)
        XCTAssertEqual(gate.verdict(.keyDown, flags: .maskCommand, keycode: v, quiet: quiet), .pass)
        let off = KeyQuiet.Reading(quiet: true, trigger: .rightCommand, keepsShortcut: false)
        XCTAssertEqual(gate.verdict(.keyDown, flags: shortcut, keycode: v, quiet: off), .pass)
    }

    func testAnEventTheGateDoesNotKnowAsks() {
        var gate = KeyGate()
        XCTAssertEqual(gate.verdict(.scrollWheel, flags: [], keycode: 0, quiet: quiet), .ask)
    }

    func testTheReadingRoundTrips() {
        let store = KeyQuiet()
        for reading in [quiet, busy, KeyQuiet.Reading(quiet: true, trigger: .leftCommand, keepsShortcut: false)] {
            store.publish(reading)
            XCTAssertEqual(store.reading, reading)
        }
    }
}
