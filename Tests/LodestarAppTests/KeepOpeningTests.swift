import AppKit
@testable import lodestar
@testable import LodestarClipboard
@testable import LodestarEngine
@testable import LodestarNavigator
@testable import LodestarShell
import XCTest

final class KeepOpeningTests: XCTestCase {
    private func copy(_ text: String) {
        let board = SystemEvents.pasteboard
        board.clearContents()
        board.setString(text, forType: .string)
    }

    func testACopyMadeJustBeforeOpeningIsOnTheCardsFromTheFirstFrame() {
        let stage = Stage()
        for text in ["one", "two"] {
            stage.seedClip(text)
        }
        copy("fresh from the board")
        XCTAssertEqual(stage.clipboard.history.clips.count, 2)
        stage.openStrip()
        XCTAssertEqual(stage.engine.grammarState, .paste(searching: false))
        XCTAssertEqual(stage.engine.strip.shownRecents.map(\.preview),
                       ["fresh from the board", "two", "one"],
                       "the copy stands on J as drawn, and nothing moves afterwards")
        stage.press("escape")
    }

    func testAnEmptyHistoryOpensOnACopyNotYetPolled() {
        let stage = Stage()
        copy("the very first copy")
        stage.openStrip()
        XCTAssertEqual(stage.engine.grammarState, .paste(searching: false), "not 'nothing copied yet'")
        XCTAssertEqual(stage.engine.strip.shownRecents.map(\.preview), ["the very first copy"])
        stage.press("escape")
    }

    func testNothingNewOnTheBoardLeavesTheCardsAsTheyWere() {
        let stage = Stage()
        for text in ["one", "two"] {
            stage.seedClip(text)
        }
        stage.clipboard.capture()
        stage.openStrip()
        XCTAssertEqual(stage.engine.strip.shownRecents.map(\.preview), ["two", "one"])
        stage.press("escape")
    }

    func testOpeningAfterItsOwnPasteTakesNothingIn() {
        for _ in 0 ..< 7 {
            SystemEvents.pasteboard.clearContents()
        }
        copy("left behind by an earlier test")
        let stage = Stage()
        for text in ["one", "two"] {
            stage.seedClip(text)
        }
        stage.openStrip()
        stage.press("j")
        XCTAssertEqual(SystemEvents.pasteboard.string(forType: .string), "two", "pasted onto the board copies come from")
        stage.openStrip()
        XCTAssertEqual(stage.engine.strip.shownRecents.map(\.preview), ["two", "one"])
        stage.press("k")
        XCTAssertEqual(SystemEvents.pasteboard.string(forType: .string), "one")
    }
}
