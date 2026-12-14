import AppKit
@testable import LodestarEngine
import XCTest

final class ListKeysTests: XCTestCase {
    private func delta(_ selector: Selector, letter: String? = nil, control: Bool = false) -> Int? {
        ListKeys.delta(for: selector, letter: letter, control: control)
    }

    func testArrowsMove() {
        XCTAssertEqual(delta(#selector(NSResponder.moveDown(_:))), 1)
        XCTAssertEqual(delta(#selector(NSResponder.moveUp(_:))), -1)
    }

    func testKillToEndIsPrevious() {
        XCTAssertEqual(delta(#selector(NSResponder.deleteToEndOfParagraph(_:))), -1)
        XCTAssertEqual(delta(#selector(NSResponder.deleteToEndOfParagraph(_:)),
                             letter: "k", control: true), -1)
    }

    func testControlJIsNextAndNothingElseInTheBucketIs() {
        XCTAssertEqual(delta(ListKeys.noop, letter: "j", control: true), 1)
        XCTAssertEqual(delta(ListKeys.noop, letter: "J", control: true), 1)
        XCTAssertNil(delta(ListKeys.noop, letter: "g", control: true))
        XCTAssertNil(delta(ListKeys.noop, letter: "z", control: true))
        XCTAssertNil(delta(ListKeys.noop, letter: "j", control: false))
        XCTAssertNil(delta(ListKeys.noop, letter: nil, control: true))
    }

    func testTheRestPassesThrough() {
        for selector in [#selector(NSResponder.insertNewline(_:)),
                         #selector(NSResponder.cancelOperation(_:)),
                         #selector(NSResponder.insertTab(_:)),
                         #selector(NSResponder.deleteForward(_:)),
                         #selector(NSResponder.deleteBackward(_:)),
                         #selector(NSResponder.moveToBeginningOfParagraph(_:)),
                         #selector(NSResponder.moveToEndOfParagraph(_:)),
                         #selector(NSResponder.moveForward(_:)),
                         #selector(NSResponder.moveBackward(_:))]
        {
            XCTAssertNil(delta(selector, letter: "x", control: true),
                         "\(NSStringFromSelector(selector)) is not the list's key")
        }
    }

    func testTheLetterIsReadFromAKeyEventAndNothingElse() throws {
        let key = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\n", charactersIgnoringModifiers: "j",
            isARepeat: false, keyCode: 38,
        ))
        XCTAssertEqual(ListKeys.letter(of: key), "j")
        XCTAssertNil(ListKeys.letter(of: nil))
        for type in [NSEvent.EventType.systemDefined, .appKitDefined, .applicationDefined] {
            let other = try XCTUnwrap(NSEvent.otherEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, subtype: 0, data1: 0, data2: 0,
            ), "\(type)")
            XCTAssertNil(ListKeys.letter(of: other), "\(type) is not a key event")
        }
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1,
        ))
        XCTAssertNil(ListKeys.letter(of: click))
    }
}
