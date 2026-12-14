@testable import LodestarWindows
import XCTest

final class ParkingTests: XCTestCase {
    private final class Mover: WindowMoving, @unchecked Sendable {
        var positions: [(id: CGWindowID, point: CGPoint)] = []
        var frames: [(id: CGWindowID, frame: CGRect)] = []

        func setFrame(_ window: WindowModel.Window, _ frame: CGRect) -> Bool {
            frames.append((window.id, frame))
            return true
        }

        func setPosition(_ window: WindowModel.Window, _ point: CGPoint) -> Bool {
            positions.append((window.id, point))
            return true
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

    func testParkFallsBackToARealDisplayNotTheUnion() {
        let mover = Mover()
        let lot = ParkingLot(mover: mover, bounds: { [self.main, self.external] })
        let stray = window(10, frame: CGRect(x: 9000, y: 9000, width: 400, height: 300))

        XCTAssertTrue(lot.park(stray))
        let point = try? XCTUnwrap(mover.positions.first?.point)
        XCTAssertTrue(main.contains(CGPoint(x: point?.x ?? -1, y: main.midY))
            || external.contains(CGPoint(x: point?.x ?? -1, y: external.midY)),
            "parked at \(String(describing: point)), which is on no display")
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
}
