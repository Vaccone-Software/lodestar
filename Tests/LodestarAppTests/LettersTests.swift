@testable import lodestar
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarNavigator
@testable import LodestarShell
import XCTest

final class LettersTests: XCTestCase {
    private final class Rig {
        let world = GalleryWorld()
        let searcher: SearcherController
        var graph: [(letters: [String], target: GraphTarget)] = [(["m"], .app("Mail")), (["n"], .app("Notes"))]
        var placed: [(letters: [String], target: GraphTarget)] = []
        var freed: [[String]] = []
        var refusal: String?
        private var panels: [NSWindow] = []

        init() {
            let world = world
            var made: SearcherController?
            panels = GalleryHost.windows {
                made = SearcherController(appIndex: world.appIndex, actions: world.actions, model: world.model)
            }
            searcher = made!
            searcher.chainsTo = { [unowned self] target in graph.filter { $0.target == target }.map(\.letters) }
            searcher.targetAt = { [unowned self] letters in graph.first { $0.letters == letters }?.target }
            searcher.place = { [unowned self] letters, target in
                placed.append((letters, target))
                return refusal
            }
            searcher.removeFromGraph = { [unowned self] letters in
                freed.append(letters)
                return refusal
            }
            searcher.profilesOf = { _ in [] }
        }

        private var content: NSView? {
            panels.first { $0 is KeyablePanel }?.contentView
        }

        var field: NSTextField? {
            GalleryLauncher.find(NSTextField.self, in: content) { $0.isEditable }
        }

        func type(_ text: String) {
            field?.stringValue = text
            searcher.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }

        @discardableResult
        func press(_ selector: Selector) throws -> Bool {
            try searcher.control(XCTUnwrap(field), textView: NSTextView(), doCommandBy: selector)
        }
    }

    func testAFreeLetterAsksWhichAppAndReturnPutsItThere() throws {
        let rig = Rig()
        var finished = 0
        rig.searcher.showLetter(["c"], opens: false) { finished += 1 }
        XCTAssertEqual(rig.field?.placeholderString ?? rig.field?.placeholderAttributedString?.string, "Which app should it open?")
        rig.type("calendar")
        try rig.press(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(rig.placed.map(\.letters), [["c"]])
        XCTAssertEqual(rig.placed.first?.target, .app("Calendar"))
        XCTAssertEqual(finished, 1)
        XCTAssertFalse(rig.searcher.isVisible)
    }

    func testAppsWithoutALetterThatBeginWithItComeFirst() throws {
        let rig = Rig()
        rig.searcher.showLetter(["c"], opens: false) {}
        try rig.press(#selector(NSResponder.insertNewline(_:)))
        guard case let .app(name) = rig.placed.first?.target else { return XCTFail("an app was offered at once") }
        XCTAssertTrue(name.lowercased().hasPrefix("c"), name)
    }

    func testDeleteFreesATakenLetterAndOnlyAnEmptyFieldDoes() throws {
        let rig = Rig()
        rig.searcher.showLetter(["m"], opens: false) {}
        rig.type("no")
        XCTAssertFalse(try rig.press(#selector(NSResponder.deleteBackward(_:))), "a typed word is edited, as in any field")
        XCTAssertTrue(rig.freed.isEmpty)
        rig.type("")
        XCTAssertTrue(try rig.press(#selector(NSResponder.deleteBackward(_:))))
        XCTAssertEqual(rig.freed, [["m"]])
    }

    func testDeleteOnAFreeLetterDoesNothing() throws {
        let rig = Rig()
        rig.searcher.showLetter(["c"], opens: false) {}
        XCTAssertFalse(try rig.press(#selector(NSResponder.deleteBackward(_:))))
        XCTAssertTrue(rig.freed.isEmpty)
    }

    func testARefusalStaysOnScreenAndNothingOpens() throws {
        let rig = Rig()
        rig.refusal = "the config could not be read"
        var finished = 0
        rig.searcher.showLetter(["c"], opens: true) { finished += 1 }
        try rig.press(#selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(rig.searcher.isVisible)
        XCTAssertEqual(finished, 0)
        rig.searcher.hide()
    }

    func testEscapeChangesNothing() throws {
        let rig = Rig()
        var finished = 0
        rig.searcher.showLetter(["m"], opens: false) { finished += 1 }
        try rig.press(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(rig.searcher.isVisible)
        XCTAssertTrue(rig.placed.isEmpty && rig.freed.isEmpty)
        XCTAssertEqual(finished, 0)
    }

    func testStarAndAFreeLetterOffersTheLetterAndTheNextChoiceOpensIt() {
        let stage = Stage()
        stage.hold()
        XCTAssertTrue(stage.press("q"))
        stage.release()
        XCTAssertEqual(stage.searcher.asked?.letters, ["q"])
        XCTAssertEqual(stage.searcher.asked?.opens, true)
    }

    func testStarEqualsOpensTheLettersAndAgainClosesThem() {
        let stage = Stage()
        stage.hold()
        stage.press("=")
        XCTAssertTrue(stage.engine.letters.isVisible)
        stage.press("=")
        XCTAssertFalse(stage.engine.letters.isVisible)
        stage.release()
    }

    func testALetterOnTheMapIsAskedAboutAndTheMapComesBack() {
        let stage = Stage()
        stage.engine.showLetters()
        stage.engine.letters.press("s")
        XCTAssertEqual(stage.searcher.asked?.letters, ["s"])
        XCTAssertEqual(stage.searcher.asked?.opens, false, "changing a letter never opens the app")
        XCTAssertFalse(stage.engine.letters.isVisible)
        stage.searcher.asked?.done()
        XCTAssertTrue(stage.engine.letters.isVisible)
        stage.engine.letters.hide()
    }

    func testALetterThatLeadsDeeperWaitsForTheNextOne() {
        let board = LettersBoard()
        board.graph = { Stage.graph() }
        var chosen: [[String]] = []
        board.choose = { chosen.append($0) }
        board.show()
        board.press("b")
        XCTAssertEqual(board.path, ["b"])
        XCTAssertTrue(chosen.isEmpty)
        board.press("delete")
        XCTAssertEqual(board.path, [])
        board.press("b")
        board.press("x")
        XCTAssertEqual(chosen, [["b", "x"]])
        XCTAssertFalse(board.isVisible)
    }

    func testAKeyThatIsNoLetterChangesNothingOnTheMap() {
        let board = LettersBoard()
        var chosen = 0
        board.choose = { _ in chosen += 1 }
        board.show()
        board.press(";")
        board.press("1")
        XCTAssertEqual(chosen, 0)
        XCTAssertTrue(board.isVisible)
        board.press("escape")
        XCTAssertFalse(board.isVisible)
    }
}
