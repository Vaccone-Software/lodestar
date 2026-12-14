import CoreGraphics
@testable import LodestarWindows
import XCTest

final class WindowCaptureTests: XCTestCase {
    func testTheCaptureFunctionIsFoundAtRunTime() {
        XCTAssertTrue(WindowCapture.isAvailable)
    }

    func testACaptureCallsThroughWithTheOriginalArguments() {
        let image = WindowCapture.image(CGRect(x: 0, y: 0, width: 16, height: 16),
                                        .optionOnScreenOnly, kCGNullWindowID, [])
        if CGPreflightScreenCaptureAccess() {
            XCTAssertNotNil(image)
        }
    }
}
