import Foundation
@testable import LodestarCore
import XCTest

final class DraftUTF16OffsetsTests: XCTestCase {
    private let characters: [Character] = Array("a😀é\n👍🏽b")

    private func slow(_ index: Int) -> Int {
        (String(characters[..<index]) as NSString).length
    }

    func testEveryPrefixMatchesTheStringItWouldBuild() {
        let offsets = Draft.UTF16Offsets(characters)
        for index in 0 ... characters.count {
            XCTAssertEqual(offsets[index], slow(index), "prefix \(index)")
        }
        XCTAssertEqual(offsets.total, (String(characters) as NSString).length)
        XCTAssertEqual(offsets[-1], 0)
        XCTAssertEqual(offsets[99], offsets.total)
    }

    func testARangeCoversItsCharacters() {
        let offsets = Draft.UTF16Offsets(characters)
        XCTAssertEqual(offsets.range(1 ..< 2), NSRange(location: 1, length: 2))
        XCTAssertEqual(offsets.range(4 ..< 5), NSRange(location: 5, length: 4))
    }

    func testAUTF16OffsetFindsItsCharacter() {
        let offsets = Draft.UTF16Offsets(characters)
        for index in 0 ... characters.count {
            XCTAssertEqual(offsets.character(atUTF16: slow(index)), index)
        }
        XCTAssertEqual(offsets.character(atUTF16: 2), 2, "inside a character counts it, as a cut string would")
        XCTAssertEqual(offsets.character(atUTF16: 999), characters.count)
    }

    func testAnEmptyDraftHasOneOffset() {
        let offsets = Draft.UTF16Offsets([Character]())
        XCTAssertEqual(offsets[0], 0)
        XCTAssertEqual(offsets.total, 0)
        XCTAssertEqual(offsets.character(atUTF16: 3), 0)
    }
}
