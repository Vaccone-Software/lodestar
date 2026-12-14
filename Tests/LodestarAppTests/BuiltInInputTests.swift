import AVFoundation
@testable import lodestar
@testable import LodestarDraft
import XCTest

final class BuiltInInputTests: XCTestCase {
    func testThisMacHasOneAndItIsAnInput() throws {
        let builtIn = try XCTUnwrap(AudioInput.builtInInput(),
                                    "every Mac has a built-in microphone")
        let inputs = AudioInput.inputDevices().map(\.id)
        XCTAssertTrue(inputs.contains(builtIn),
                      "and the fallback must be a device that can actually be opened")
    }
}
