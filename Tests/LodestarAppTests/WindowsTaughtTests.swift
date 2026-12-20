@testable import lodestar
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarNavigator
@testable import LodestarShell
import XCTest

final class WindowsTaughtTests: XCTestCase {
    func testTheMapNamesEachPlaceOnlyOnceWindowsShareTheScreen() {
        XCTAssertEqual(StarMap.windowPlaces(["Mail"], disabled: []), [:], "one window has no places to tell apart")
        let two = StarMap.windowPlaces(["Mail", "Notes"], disabled: [])
        XCTAssertEqual(two["1"], "Mail")
        XCTAssertEqual(two["2"], "Notes")
        XCTAssertEqual(two["0"], "Fill")
        XCTAssertNil(two["3"])
        XCTAssertNil(StarMap.windowPlaces(["Mail", "Notes"], disabled: ["0"])["0"])
    }

    func testTheEngineMapCarriesTheWindowsOnTheScreen() {
        let stage = Stage()
        stage.actions.placed = ["Mail", "Notes"]
        let names = stage.engine.starMap().names
        XCTAssertEqual(names["1"], "Mail")
        XCTAssertEqual(names["2"], "Notes")
        XCTAssertEqual(names["0"], "Fill")
        XCTAssertEqual(names[";"], "Click", "the doors keep their names")
    }

    func testTheFirstOpeningTeachesBesideAndTheEditorEitherWay() {
        let letter = Opening.lodestar.scenes()[1]
        XCTAssertEqual(letter.steps, [.press("m", star: true), .press("n", star: true, shift: true)])
        XCTAssertTrue(letter.sub.contains("beside"))
        let read = Opening.lodestar.scenes(readsKeys: true)
        let editor = read.first { $0.say.hasPrefix("The editor") }
        XCTAssertEqual(editor?.steps, [.press("return")], "before Accessibility, star and Tab is macOS’s app switcher")
        let tapped = Opening.lodestar.scenes().first { $0.say.hasPrefix("The editor") }
        XCTAssertEqual(tapped?.steps, [.press("tab", star: true), .press("return")])
    }

    func testTheEditorIsOnUntilSomeoneTurnsItOff() {
        XCTAssertTrue(Config().editorEnabled)
    }
}
