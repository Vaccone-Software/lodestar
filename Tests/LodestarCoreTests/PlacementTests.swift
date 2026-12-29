@testable import LodestarWindows
import XCTest

final class PlacementTests: XCTestCase {
    func testBesideAlwaysArranges() {
        XCTAssertEqual(Placement.decide(beside: true, memberOfDisplay: 2, activeDisplay: 1), .add)
        XCTAssertEqual(Placement.decide(beside: true, memberOfDisplay: nil, activeDisplay: 1), .add)
        XCTAssertEqual(Placement.decide(beside: true, memberOfDisplay: 1, activeDisplay: 1), .add)
    }

    func testPlainVisitsCrossDisplay() {
        XCTAssertEqual(Placement.decide(beside: false, memberOfDisplay: 2, activeDisplay: 1), .visit)
    }

    func testPlainReplacesLocallyAndForHidden() {
        XCTAssertEqual(Placement.decide(beside: false, memberOfDisplay: 1, activeDisplay: 1), .replace)
        XCTAssertEqual(Placement.decide(beside: false, memberOfDisplay: nil, activeDisplay: 1), .replace)
    }

    func testReorderInsertAndShift() {
        XCTAssertEqual(Placement.reorder([10, 20, 30, 40], move: 40, toDigit: 1), [40, 10, 20, 30])
        XCTAssertEqual(Placement.reorder([10, 20, 30, 40], move: 10, toDigit: 3), [20, 30, 10, 40])
    }

    func testReorderNineMeansLast() {
        XCTAssertEqual(Placement.reorder([10, 20, 30], move: 10, toDigit: 9), [20, 30, 10])
    }

    func testPlacesAreStandardOrUnsubroled() {
        XCTAssertTrue(Placement.isPlace(subrole: "AXStandardWindow"))
        XCTAssertTrue(Placement.isPlace(subrole: nil), "some apps never set one")
        for event in ["AXDialog", "AXSystemDialog", "AXFloatingWindow", "AXUnknown"] {
            XCTAssertFalse(Placement.isPlace(subrole: event),
                           "\(event) is an event, never a destination")
        }
    }

    func testReorderRejectsNoopsAndInvalid() {
        XCTAssertNil(Placement.reorder([10, 20, 30], move: 10, toDigit: 1), "already there")
        XCTAssertNil(Placement.reorder([10, 20, 30], move: 99, toDigit: 1), "not a member")
        XCTAssertNil(Placement.reorder([10, 20, 30], move: 10, toDigit: 5), "out of range")
        XCTAssertNil(Placement.reorder([10, 20, 30], move: 30, toDigit: 9), "already last")
    }

    func testAPlaceIsPreferredToAPanelAndAPanelToNothing() {
        func window(_ id: CGWindowID, subrole: String?) -> WindowModel.Window {
            var made = WindowModel.Window(id: id, element: AXUIElementCreateApplication(1), pid: 1, appName: "App",
                                          bundleID: nil, title: "", frame: .zero, isMinimized: false, isAlive: true,
                                          lastFocused: nil, deadAt: nil)
            made.subrole = subrole
            return made
        }
        let panel = window(1, subrole: "AXFloatingWindow"), place = window(2, subrole: "AXStandardWindow")
        XCTAssertEqual(Placement.places(among: [panel, place]).map(\.id), [2])
        XCTAssertEqual(Placement.places(among: [panel]).map(\.id), [1], "an app with only a panel is still reached")
    }
}
