import AppKit
@testable import LodestarShell
@testable import LodestarWindows
import XCTest

final class BarPlacementTests: XCTestCase {
    private func screen(_ width: CGFloat, _ height: CGFloat, menu: CGFloat, dockLeft: CGFloat = 0) -> Screens.Screen {
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let visible = NSRect(x: dockLeft, y: 0, width: width - dockLeft, height: height - menu)
        return Screens.Screen(frame: frame, visibleFrame: visible, id: nil)
    }

    func testTheFieldKeepsItsLineWhateverTheListHolds() {
        let desk = screen(1920, 1080, menu: 30)
        let short = BarTheme.barFrame(width: 640, height: 84, on: desk)
        let long = BarTheme.barFrame(width: 640, height: 590, on: desk)
        XCTAssertEqual(short.maxY, long.maxY, "the field does not move as rows arrive")
        XCTAssertEqual(short.maxY, (1050 * BarTheme.topLine).rounded())
        XCTAssertLessThan(desk.frame.maxY - short.maxY, desk.frame.height / 3, "the field sits in the upper third")
    }

    func testABarCentresOnTheWholeScreenNotBesideTheDock() {
        let docked = screen(1920, 1080, menu: 30, dockLeft: 70)
        XCTAssertEqual(BarTheme.barFrame(width: 640, height: 300, on: docked).midX, 960)
    }

    func testATallBarStaysAboveTheBottomEdge() {
        let laptop = screen(1512, 982, menu: 37)
        let tall = BarTheme.barFrame(width: 640, height: 760, on: laptop)
        XCTAssertEqual(tall.minY, BarTheme.floorRoom, "raised just enough to keep its room")
        let taller = BarTheme.barFrame(width: 640, height: 2000, on: laptop)
        XCTAssertEqual(taller.maxY, laptop.visibleFrame.maxY, "never under the menu bar")
    }
}
