import AppKit
import XCTest
@testable import lodestar
@testable import LodestarCore

/// The glass skips a draw that would change nothing, by remembering what it
/// last drew. Whatever empties the glass must forget that too: a sticky
/// rescan puts up the scanning glass, then the same harvest arrives, and
/// the chips must stand again. Read from what is on the glass, never from
/// the memo, which is what was wrong.
final class SelectOverlayMemoTests: XCTestCase {
    private let frame = CGRect(x: 120, y: 140, width: 420, height: 300)
    private let chips = [SelectOverlay.Chip(label: "af", frames: [CGRect(x: 160, y: 200, width: 48, height: 14)]),
                         SelectOverlay.Chip(label: "ag", frames: [CGRect(x: 240, y: 260, width: 52, height: 14)])]

    func testTheSameChipsStandAgainAfterTheScanningGlass() {
        let overlay = SelectOverlay()
        defer { overlay.hide() }
        overlay.show(chips: chips, anchor: [], over: frame)
        let drawn = overlay.drawnForTesting
        XCTAssertGreaterThan(drawn, 0, "the chips are on the glass")
        overlay.showScanning(over: frame)
        XCTAssertEqual(overlay.drawnForTesting, 0, "the scanning glass is empty")
        overlay.show(chips: chips, anchor: [], over: frame)
        XCTAssertEqual(overlay.drawnForTesting, drawn, "the same harvest is drawn again, not taken as already standing")
    }

    func testTheSameChipsStandAgainAfterAHeldSpan() {
        let overlay = SelectOverlay()
        defer { overlay.hide() }
        overlay.show(chips: chips, anchor: [], over: frame)
        let drawn = overlay.drawnForTesting
        overlay.hold(spans: [CGRect(x: 160, y: 200, width: 48, height: 14)], over: frame)
        XCTAssertEqual(overlay.drawnForTesting, 1, "only the held span's line stands")
        overlay.show(chips: chips, anchor: [], over: frame)
        XCTAssertEqual(overlay.drawnForTesting, drawn)
    }
}
