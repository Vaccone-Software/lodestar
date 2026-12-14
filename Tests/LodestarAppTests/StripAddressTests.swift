import AppKit
@testable import lodestar
@testable import LodestarNavigator
@testable import LodestarShell
import XCTest

final class StripAddressTests: XCTestCase {
    func testEveryCardWearsTheSharedCap() {
        let stage = Stage()
        stage.seedClip("one")
        stage.seedClip("two")
        stage.openStrip()
        for card in stage.engine.strip.shownCards.values {
            let cap = card.subviews.first { $0 is Key }
            XCTAssertNotNil(cap, "the address is a key")
            XCTAssertEqual(cap?.frame.height, BarTheme.keyHeight)
        }
        stage.press("escape")
    }

    func testTheBandIsTheFieldRole() {
        XCTAssertEqual(BarTheme.Role.field.size, BarTheme.Scale.input)
        XCTAssertFalse(BarTheme.Role.field.font(night: false).isFixedPitch)
    }
}
