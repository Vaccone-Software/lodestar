import AppKit
@testable import lodestar
@testable import LodestarNavigator
import XCTest

final class HintOwnerTests: XCTestCase {
    private func target(_ rect: CGRect, viaAction: Bool = false) -> HintTargets.Target {
        HintTargets.Target(element: AXUIElementCreateSystemWide(), frame: rect,
                           isTextInput: false, viaAction: viaAction)
    }

    func testTheSmallestEnclosingTargetOwnsThePoint() {
        let wrapper = target(CGRect(x: 0, y: 0, width: 600, height: 200), viaAction: true)
        let button = target(CGRect(x: 500, y: 20, width: 67, height: 28))
        let elsewhere = target(CGRect(x: 0, y: 300, width: 50, height: 50))
        let owner = HintTargets.owner(of: CGPoint(x: 533, y: 34), among: [wrapper, button, elsewhere])
        XCTAssertEqual(owner?.frame, button.frame, "the button, not the wrapper listed before it")
    }

    func testAtEqualSizeTheRoleNamedTargetWins() {
        let byAction = target(CGRect(x: 10, y: 10, width: 40, height: 40), viaAction: true)
        let byRole = target(CGRect(x: 10, y: 10, width: 40, height: 40))
        XCTAssertEqual(HintTargets.owner(of: CGPoint(x: 30, y: 30), among: [byAction, byRole])?.viaAction, false)
    }

    func testAPressLandsOnThePartThatCanBeSeen() {
        let window = CGRect(x: 100, y: 100, width: 800, height: 600)
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let whole = CGRect(x: 200, y: 200, width: 100, height: 40)
        XCTAssertEqual(HintTargets.point(on: whole, within: window, displays: [screen]), CGPoint(x: 250, y: 220))

        let tall = CGRect(x: 200, y: 600, width: 100, height: 900)
        let point = HintTargets.point(on: tall, within: window, displays: [screen])
        XCTAssertTrue(window.contains(point), "a list taller than its window is pressed inside it, not below: \(point)")

        let acrossTheEdge = CGRect(x: 1500, y: 200, width: 400, height: 40)
        let wide = CGRect(x: 1000, y: 100, width: 1000, height: 600)
        XCTAssertTrue(screen.contains(HintTargets.point(on: acrossTheEdge, within: wide, displays: [screen])))
    }

    func testATargetOutsideItsWindowIsStillPressedWhereItIs() {
        let menu = CGRect(x: 2000, y: 20, width: 100, height: 20)
        XCTAssertEqual(HintTargets.point(on: menu, within: CGRect(x: 0, y: 0, width: 50, height: 50), displays: []),
                       CGPoint(x: 2050, y: 30))
    }

    func testNoTargetUnderThePointMeansNone() {
        XCTAssertNil(HintTargets.owner(of: CGPoint(x: 5, y: 5),
                                       among: [target(CGRect(x: 100, y: 100, width: 10, height: 10))]))
    }
}
