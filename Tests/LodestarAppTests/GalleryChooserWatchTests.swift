import AppKit
import XCTest
@testable import lodestar
@testable import LodestarCore

final class GalleryChooserWatchTests: XCTestCase {
    func testTheChoosersModelWatchesNoRealApp() throws {
        let (_, keep) = try GalleryBars.chooser(look: .day)
        let model = try XCTUnwrap(keep.compactMap { $0 as? WindowModel }.first)
        XCTAssertEqual(model.windows.count, 4, "its stand-in windows are tracked")
        XCTAssertEqual(model.watchedPids, [], "and no real app is watched for more")
    }
}
