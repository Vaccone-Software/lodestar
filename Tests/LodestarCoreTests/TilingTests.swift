@testable import LodestarCore
import XCTest

final class TilingTests: XCTestCase {
    let bounds = CGRect(x: 0, y: 30, width: 3008, height: 1662)

    func testSingleWindowFillsBounds() {
        XCTAssertEqual(Tiling.frames(count: 1, in: bounds, orientation: .horizontal), [bounds])
    }

    func testHorizontalSplitCoversAxisExactly() throws {
        for count in 2 ... 10 {
            let frames = Tiling.frames(count: count, in: bounds, orientation: .horizontal)
            XCTAssertEqual(frames.count, count)
            XCTAssertEqual(frames.first?.minX, bounds.minX)
            XCTAssertEqual(try XCTUnwrap(frames.last?.maxX), bounds.maxX, accuracy: 1.0, "count \(count)")
            for frame in frames {
                XCTAssertEqual(frame.minY, bounds.minY)
                XCTAssertEqual(frame.height, bounds.height)
            }
            let widths = frames.map(\.width)
            XCTAssertLessThanOrEqual(try XCTUnwrap(widths.max()) - XCTUnwrap(widths.min()), 1, "equal-sized within a pixel")
        }
    }

    func testVerticalSplitCoversAxisExactly() throws {
        let frames = Tiling.frames(count: 3, in: bounds, orientation: .vertical)
        XCTAssertEqual(try XCTUnwrap(frames.last?.maxY), bounds.maxY, accuracy: 1.0)
        for frame in frames {
            XCTAssertEqual(frame.width, bounds.width)
        }
    }

    func testAdjacentFramesDoNotOverlap() {
        let frames = Tiling.frames(count: 4, in: bounds, orientation: .horizontal)
        for i in 1 ..< frames.count {
            XCTAssertEqual(frames[i].minX, frames[i - 1].maxX, accuracy: 0.5)
        }
    }

    func testIndexOrderLeftToRightThenTopToBottom() {
        let order = Tiling.indexOrder([
            (id: 3, frame: CGRect(x: 2000, y: 0, width: 100, height: 100)),
            (id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100)),
            (id: 2, frame: CGRect(x: 0, y: 500, width: 100, height: 100)),
        ], orientation: .horizontal)
        XCTAssertEqual(order, [1, 2, 3])
    }

    func testIndexOrderInAStackFollowsTheCenterNotTheEdge() {
        let order = Tiling.indexOrder([
            (id: 2, frame: CGRect(x: 0, y: 450, width: 1600, height: 450)),
            (id: 1, frame: CGRect(x: 500, y: 0, width: 600, height: 450)),
        ], orientation: .vertical)
        XCTAssertEqual(order, [1, 2])
    }

    func testIndexOrderInARowFollowsTheCenter() {
        let order = Tiling.indexOrder([
            (id: 2, frame: CGRect(x: 1000, y: 300, width: 400, height: 300)),
            (id: 1, frame: CGRect(x: 0, y: 0, width: 800, height: 900)),
        ], orientation: .horizontal)
        XCTAssertEqual(order, [1, 2])
    }

    private let slice = CGRect(x: 800, y: 0, width: 800, height: 900)

    func testAWindowThatFilledItsSliceIsNotMoved() {
        XCTAssertNil(Tiling.settledOrigin(of: slice, in: slice))
        XCTAssertNil(Tiling.settledOrigin(of: CGRect(x: 800, y: 0, width: 798, height: 898), in: slice))
    }

    func testAShortWindowIsCenteredOnEachShortAxis() {
        XCTAssertEqual(Tiling.settledOrigin(of: CGRect(x: 800, y: 0, width: 400, height: 300), in: slice),
                       CGPoint(x: 1000, y: 300))
    }

    func testOneShortAxisCentersThatAxisAlone() {
        XCTAssertEqual(Tiling.settledOrigin(of: CGRect(x: 800, y: 0, width: 700, height: 900), in: slice),
                       CGPoint(x: 850, y: 0))
    }

    func testAnOverflowingAxisIsLeftWhereItIs() {
        XCTAssertEqual(Tiling.settledOrigin(of: CGRect(x: 800, y: 0, width: 1000, height: 300), in: slice),
                       CGPoint(x: 800, y: 300))
    }

    func testAlreadyCenteredNeverWrites() {
        XCTAssertNil(Tiling.settledOrigin(of: CGRect(x: 1000, y: 300, width: 400, height: 300), in: slice))
        XCTAssertNil(Tiling.settledOrigin(of: CGRect(x: 1000.5, y: 299.5, width: 400, height: 300), in: slice))
    }

    func testAFilledAxisThatDriftedReturnsToTheEdge() {
        XCTAssertEqual(Tiling.settledOrigin(of: CGRect(x: 1000, y: 300, width: 800, height: 900), in: slice),
                       CGPoint(x: 800, y: 0))
    }

    func testCenteringLandsOnWholePoints() {
        let origin = Tiling.settledOrigin(of: CGRect(x: 800, y: 0, width: 715, height: 900), in: slice)
        XCTAssertEqual(origin?.x, 843)
        XCTAssertEqual(origin?.x.rounded(), origin?.x)
    }

    func testOrientationFlip() {
        XCTAssertEqual(Orientation.horizontal.flipped, .vertical)
        XCTAssertEqual(Orientation.vertical.flipped, .horizontal)
    }
}
