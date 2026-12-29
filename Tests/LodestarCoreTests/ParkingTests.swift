@testable import LodestarWindows
import XCTest

final class ParkingTests: XCTestCase {
    private final class Mover: WindowMoving, @unchecked Sendable {
        var positions: [(id: CGWindowID, point: CGPoint)] = []
        var frames: [(id: CGWindowID, frame: CGRect)] = []
        var refuses = false

        func setFrame(_ window: WindowModel.Window, _ frame: CGRect) -> Bool {
            frames.append((window.id, frame))
            return true
        }

        func setPosition(_ window: WindowModel.Window, _ point: CGPoint) -> Bool {
            positions.append((window.id, point))
            return !refuses
        }

        func raise(_: WindowModel.Window) {}
    }

    private let main = CGRect(x: 0, y: 0, width: 1600, height: 900)
    private let external = CGRect(x: 1600, y: 0, width: 1920, height: 1080)

    private func window(_ id: CGWindowID, frame: CGRect) -> WindowModel.Window {
        WindowModel.Window(id: id, element: AXUIElementCreateApplication(1), pid: 1,
                           appName: "Test", bundleID: "com.test", title: "",
                           frame: frame, isMinimized: false, isAlive: true,
                           lastFocused: nil, deadAt: nil)
    }

    func testParkWithNoDisplaysRefusesInsteadOfMovingToInfinity() {
        let mover = Mover()
        let lot = ParkingLot(mover: mover, bounds: { [] })
        let w = window(10, frame: CGRect(x: 100, y: 100, width: 400, height: 300))

        XCTAssertFalse(lot.park(w))
        XCTAssertFalse(lot.isParked(10), "a park that did not happen must not be recorded")
        XCTAssertTrue(mover.positions.isEmpty, "nothing should have been moved")
    }

    func testParkFallsBackToARealDisplayNotTheUnion() throws {
        let mover = Mover()
        let lot = ParkingLot(mover: mover, bounds: { [self.main, self.external] })
        let stray = window(10, frame: CGRect(x: 9000, y: 9000, width: 400, height: 300))

        XCTAssertTrue(lot.park(stray))
        let landing = try CGRect(origin: XCTUnwrap(mover.positions.first?.point), size: stray.frame.size)
        XCTAssertEqual([main, external].map { $0.intersection(landing) }.filter { !$0.isEmpty }.map(\.size),
                       [CGSize(width: 1, height: 30)],
                       "parked at \(landing), which must reach one display by its sliver alone")
    }

    func testUnparkRestoresTheRememberedFrameWhenItStillFits() {
        let mover = Mover()
        let lot = ParkingLot(mover: mover, bounds: { [self.main] })
        let frame = CGRect(x: 100, y: 100, width: 400, height: 300)
        let w = window(10, frame: frame)

        XCTAssertTrue(lot.park(w))
        XCTAssertTrue(lot.unpark(w))
        XCTAssertEqual(mover.frames.first?.frame, frame)
        XCTAssertFalse(lot.isParked(10))
    }

    func testUnparkPullsAFrameFromADepartedDisplayBackOnScreen() throws {
        let mover = Mover()
        var screens = [main, external]
        let lot = ParkingLot(mover: mover, bounds: { screens })
        let onExternal = window(10, frame: CGRect(x: 2000, y: 200, width: 600, height: 400))

        XCTAssertTrue(lot.park(onExternal))
        screens = [main]
        XCTAssertTrue(lot.unpark(onExternal))

        let restored = try? XCTUnwrap(mover.frames.first?.frame)
        XCTAssertNotNil(restored)
        XCTAssertTrue(try main.contains(XCTUnwrap(restored)), "restored to \(restored!), off every live display")
    }

    func testUnparkLeavesAWindowStraddlingTwoDisplaysWhereItWas() {
        let mover = Mover()
        let lot = ParkingLot(mover: mover, bounds: { [self.main, self.external] })
        let straddling = CGRect(x: 1400, y: 200, width: 800, height: 500)
        let w = window(10, frame: straddling)

        XCTAssertTrue(lot.park(w))
        XCTAssertTrue(lot.unpark(w))
        XCTAssertEqual(mover.frames.first?.frame, straddling,
                       "a frame that still reaches a live display is the user's own arrangement")
    }

    func testUnparkDoesNotEnlargeASmallButRealWindow() {
        let mover = Mover()
        let lot = ParkingLot(mover: mover, bounds: { [self.main] })
        let small = CGRect(x: 40, y: 40, width: 200, height: 120)
        let w = window(10, frame: small)

        XCTAssertTrue(lot.park(w))
        XCTAssertTrue(lot.unpark(w))
        XCTAssertEqual(mover.frames.first?.frame, small, "200x120 is a palette, not a sliver")
    }

    func testUnparkGivesADegenerateFrameAUsableSize() throws {
        let mover = Mover()
        let lot = ParkingLot(mover: mover, bounds: { [self.main] })
        let sliver = window(10, frame: CGRect(x: 1599, y: 870, width: 1, height: 30))

        XCTAssertTrue(lot.park(sliver))
        XCTAssertTrue(lot.unpark(sliver))

        let restored = try? XCTUnwrap(mover.frames.first?.frame)
        XCTAssertNotNil(restored)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(restored?.width), 320)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(restored?.height), 240)
        XCTAssertTrue(try main.contains(XCTUnwrap(restored)))
    }

    private func assertParksOutOfSight(_ displays: [CGRect], _ message: String, line: UInt = #line) {
        for home in displays {
            for size in [home.size, CGSize(width: 400, height: 300), CGSize(width: 3000, height: 2000)] {
                let landing = CGRect(origin: ParkingLot.parkPosition(for: size, on: home, among: displays), size: size)
                let showing = displays.map { $0.intersection(landing) }.filter { !$0.isEmpty }
                XCTAssertEqual(showing.map(\.size), [CGSize(width: 1, height: 30)],
                               "\(message): \(size) from \(home) landed at \(landing)", line: line)
            }
        }
    }

    func testAParkedWindowShowsOnlyItsSliverInAnyArrangement() {
        let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
        func dell(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(x: x, y: y, width: 1920, height: 1080)
        }
        assertParksOutOfSight([laptop], "alone")
        assertParksOutOfSight([laptop, dell(1512, 0)], "monitor on the right")
        assertParksOutOfSight([laptop, dell(-1920, 0)], "monitor on the left")
        assertParksOutOfSight([laptop, dell(1512, -500)], "monitor on the right, raised")
        assertParksOutOfSight([laptop, dell(1512, 500)], "monitor on the right, lowered")
        assertParksOutOfSight([laptop, dell(-204, -1080)], "monitor above")
        assertParksOutOfSight([laptop, dell(-204, 982)], "monitor below")
        assertParksOutOfSight([main, main.offsetBy(dx: 0, dy: 900)], "twins stacked")
        assertParksOutOfSight([laptop, dell(-1920, 0), dell(1512, 0)], "monitors on both sides")
        assertParksOutOfSight([laptop, dell(-1920, 0), dell(1512, 0), dell(-204, 982)], "monitors on three sides")
    }

    func testParkingKeepsToTheBottomRightWhenItIsClearThenTheBottomLeft() {
        let size = CGSize(width: 800, height: 600)
        XCTAssertEqual(ParkingLot.parkPosition(for: size, on: main, among: [main]), CGPoint(x: 1599, y: 870))
        XCTAssertEqual(ParkingLot.parkPosition(for: size, on: main, among: [main, external]), CGPoint(x: -799, y: 870))
        XCTAssertEqual(ParkingLot.parkPosition(for: size, on: external, among: [main, external]),
                       CGPoint(x: 3519, y: 1050))
    }

    private func parkedOnMain(_ mover: Mover, _ screens: @escaping () -> [CGRect]) -> (ParkingLot, WindowModel.Window) {
        let lot = ParkingLot(mover: mover, bounds: screens)
        var w = window(10, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        XCTAssertTrue(lot.park(w))
        w.frame.origin = CGPoint(x: 1599, y: 868)
        mover.positions = []
        return (lot, w)
    }

    func testAMonitorPluggedInMovesTheParkedWindowsItWouldShow() {
        let mover = Mover()
        var screens = [main]
        var (lot, w) = parkedOnMain(mover) { screens }

        lot.followDisplays { _ in w }
        XCTAssertTrue(mover.positions.isEmpty, "nothing changed, and macOS's own nudge is no reason to move")

        screens = [main, external]
        lot.followDisplays { _ in w }
        XCTAssertEqual(mover.positions.map(\.point), [CGPoint(x: -799, y: 870)])
        w.frame.origin = CGPoint(x: -799, y: 868)
        lot.followDisplays { _ in w }
        XCTAssertEqual(mover.positions.count, 1, "once it lands it is left alone")
        XCTAssertEqual(lot.snapshot(), [10: CGRect(x: 0, y: 0, width: 800, height: 600)],
                       "it still goes home to where it was")
    }

    func testAParkedWindowThatGrewIsPlacedByTheSizeItHasNow() {
        let mover = Mover()
        var screens = [main]
        var (lot, w) = parkedOnMain(mover) { screens }
        w.frame.size.width = 1000

        screens = [main, external]
        lot.followDisplays { _ in w }
        XCTAssertEqual(mover.positions.map(\.point), [CGPoint(x: -999, y: 870)])
    }

    func testAParkedWindowMacOSPulledIntoViewGoesBackToItsCorner() {
        let mover = Mover()
        var (lot, w) = parkedOnMain(mover) { [self.main] }
        w.frame.origin = CGPoint(x: 300, y: 200)

        lot.followDisplays { _ in w }
        XCTAssertEqual(mover.positions.map(\.point), [CGPoint(x: 1599, y: 870)])
    }

    func testAMoveTheAppRefusesIsTriedAgainAndTheWindowStaysParked() {
        let mover = Mover()
        var screens = [main]
        let (lot, w) = parkedOnMain(mover) { screens }

        screens = [main, external]
        mover.refuses = true
        lot.followDisplays { _ in w }
        XCTAssertTrue(lot.isParked(10))
        mover.refuses = false
        lot.followDisplays { _ in w }
        XCTAssertEqual(mover.positions.count, 2)
    }
}
