@testable import lodestar
@testable import LodestarEngine
@testable import LodestarNavigator
import XCTest

final class ChipAlphabetTests: XCTestCase {
    func testRowsComeInOneFixedOrder() {
        let alphabet = KeyboardLayout.chipAlphabet()
        XCTAssertTrue(alphabet.hasPrefix("jklfdsahg"), "the home row is spent first, the right hand leading")
        XCTAssertEqual(alphabet, "jklfdsahguioprewqytmnvcxzb",
                       "home row, then the top row, then the bottom, each from the right hand out")
    }

    func testEveryLetterIsALetterAndAppearsOnce() {
        let alphabet = KeyboardLayout.chipAlphabet()
        XCTAssertEqual(Set(alphabet).count, alphabet.count)
        XCTAssertTrue(alphabet.allSatisfy { $0.isLetter && $0.isASCII && $0.isLowercase })
        XCTAssertEqual(alphabet.count, 26, "no key of the three rows is left out")
    }

    func testSinglesReachTheWholeAlphabetBeforePairs() {
        let labels = HintLabels.labels(count: 26, alphabet: KeyboardLayout.chipAlphabet())
        XCTAssertTrue(labels.allSatisfy { $0.count == 1 })
        XCTAssertEqual(labels.first, "j")
        XCTAssertEqual(labels[9], "u", "the tenth chip is the top row's first key")
    }
}
