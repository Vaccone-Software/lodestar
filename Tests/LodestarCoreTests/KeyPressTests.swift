@testable import LodestarCore
@testable import LodestarRecords
import XCTest

final class KeyPressTests: XCTestCase {
    func testTheHomeRowSplitsByHand() throws {
        XCTAssertEqual(try Keys.hand(for: XCTUnwrap(Keys.codes["a"])), .left)
        XCTAssertEqual(try Keys.hand(for: XCTUnwrap(Keys.codes["f"])), .left)
        XCTAssertEqual(try Keys.hand(for: XCTUnwrap(Keys.codes["j"])), .right)
        XCTAssertEqual(try Keys.hand(for: XCTUnwrap(Keys.codes[";"])), .right)
        XCTAssertEqual(try Keys.hand(for: XCTUnwrap(Keys.codes["space"])), .thumb)
        XCTAssertEqual(try Keys.hand(for: XCTUnwrap(Keys.codes["return"])), .other)
        XCTAssertEqual(try Keys.hand(for: XCTUnwrap(Keys.codes["6"])), .right)
        XCTAssertEqual(try Keys.hand(for: XCTUnwrap(Keys.codes["5"])), .left)
    }

    func testFingersFollowTheTouchTypingColumns() {
        XCTAssertEqual(Keys.finger(for: 0), .pinky)
        XCTAssertEqual(Keys.finger(for: 1), .ring)
        XCTAssertEqual(Keys.finger(for: 2), .middle)
        XCTAssertEqual(Keys.finger(for: 3), .index)
        XCTAssertEqual(Keys.finger(for: 5), .index)
        XCTAssertEqual(Keys.finger(for: 4), .index)
        XCTAssertEqual(Keys.finger(for: 38), .index)
        XCTAssertEqual(Keys.finger(for: 40), .middle)
        XCTAssertEqual(Keys.finger(for: 37), .ring)
        XCTAssertEqual(Keys.finger(for: 41), .pinky)
        XCTAssertEqual(Keys.finger(for: 49), .thumb)
        XCTAssertEqual(Keys.finger(for: 56), .pinky)
        XCTAssertEqual(Keys.finger(for: 59), .pinky)
        XCTAssertEqual(Keys.finger(for: 58), .ring)
        XCTAssertEqual(Keys.finger(for: 55), .thumb)
        XCTAssertEqual(Keys.finger(for: 123), .unknown, "arrows are not guessed")
    }

    func testModifiersAreTheirOwnKindAndHaveAHand() {
        XCTAssertEqual(Keys.modifier(for: 56), .shift)
        XCTAssertEqual(Keys.modifier(for: 60), .shift)
        XCTAssertEqual(Keys.modifier(for: 55), .command)
        XCTAssertEqual(Keys.modifier(for: 62), .control)
        XCTAssertEqual(Keys.modifier(for: 63), .fn)
        XCTAssertNil(Keys.modifier(for: 0))
        XCTAssertEqual(Keys.kind(for: 56), .modifier)
        XCTAssertEqual(Keys.hand(for: 56), .left)
        XCTAssertEqual(Keys.hand(for: 60), .right)
        XCTAssertFalse(Keys.Kind.modifier.isTyping)
        let press = KeyPress(down: Date(), hold: 2, hand: .left, kind: .modifier, modifiers: .control, struck: 4)
        XCTAssertFalse(press.isTyping)
        XCTAssertEqual(Keys.Modifiers.chording, [.command, .option, .control])
    }

    func testEveryNamedKeyHasAKind() throws {
        for (code, name) in Keys.ansi {
            let kind = Keys.kind(for: code)
            switch name {
            case "space": XCTAssertEqual(kind, .space)
            case "delete", "forwarddelete": XCTAssertEqual(kind, .backspace)
            case "return": XCTAssertEqual(kind, .enter)
            case "tab": XCTAssertEqual(kind, .tab)
            case "escape": XCTAssertEqual(kind, .escape)
            case "left", "right", "up", "down", "home", "end", "pageup", "pagedown": XCTAssertEqual(kind, .navigation)
            default:
                if name.count == 1, try XCTUnwrap(name.first?.isLetter) {
                    XCTAssertEqual(kind, .letter, name)
                } else if name.count == 1, try XCTUnwrap(name.first?.isNumber) {
                    XCTAssertEqual(kind, .digit, name)
                } else {
                    XCTAssertEqual(kind, .punctuation, name)
                }
            }
        }
        XCTAssertEqual(Keys.kind(for: 122), .function)
        XCTAssertEqual(Keys.kind(for: 82), .keypad)
        XCTAssertEqual(Keys.kind(for: 63), .modifier)
    }

    func testTypingIsTheHabitAndNothingElse() {
        let now = Date()
        XCTAssertTrue(KeyPress(down: now, hold: 0.1, hand: .left, kind: .letter).isTyping)
        XCTAssertTrue(KeyPress(down: now, hold: 0.1, hand: .thumb, kind: .space, shift: true).isTyping)
        XCTAssertFalse(KeyPress(down: now, hold: 0.1, hand: .left, kind: .letter, chord: true).isTyping)
        XCTAssertFalse(KeyPress(down: now, hold: 0.1, hand: .left, kind: .letter, gesture: true).isTyping)
        XCTAssertFalse(KeyPress(down: now, hold: 0.1, hand: .left, kind: .letter, repeated: true).isTyping)
        XCTAssertFalse(KeyPress(down: now, hold: 0.1, hand: .other, kind: .backspace).isTyping)
    }

    func testTheInstallIdIsWrittenOnceAndKept() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("install-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = Install.id(in: dir)
        XCTAssertEqual(first.count, 36)
        XCTAssertEqual(Install.id(in: dir), first)
    }

    func testEachHandHoldsTheKeysATouchTypistGivesIt() {
        func typed(_ hand: Set<Int64>) -> Set<String> {
            Set(hand.compactMap { Keys.ansi[$0] })
        }
        let leftModifiers: Set<Int64> = [55, 56, 58, 59, 63], rightModifiers: Set<Int64> = [54, 60, 61, 62]
        XCTAssertEqual(typed(Keys.leftHand), Set("`12345qwertasdfgzxcvb".map(String.init)))
        XCTAssertEqual(typed(Keys.rightHand), Set(#"67890-=yuiop[]\hjkl;'nm,./"#.map(String.init)))
        XCTAssertTrue(Keys.leftHand.isSuperset(of: leftModifiers), "left ⌘ ⇧ ⌥ ⌃ and fn")
        XCTAssertTrue(Keys.rightHand.isSuperset(of: rightModifiers), "right ⌘ ⇧ ⌥ ⌃")
    }
}
