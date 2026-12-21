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
        XCTAssertNil(two["3"])
        XCTAssertNil(StarMap.windowPlaces(["Mail", "Notes"], disabled: ["1"])["1"])
        XCTAssertEqual(StarMap.names(disabled: [], editor: true)["0"], "Fill", "one window can fill the display too")
        XCTAssertNil(StarMap.names(disabled: ["0"], editor: true)["0"])
    }

    func testEveryStarKeyIsNamedOnTheMap() {
        let stage = Stage()
        stage.actions.placed = ["Mail", "Notes"]
        stage.engine.displayCount = { 2 }
        let named = Set(stage.engine.starMap().names.keys)
        let letters = Set(Gestures.graphLetters)
        for verb in Gestures.roster {
            for key in verb.keys where !letters.contains(key) && Int(key).map({ $0 < 1 || $0 > 2 }) != true {
                XCTAssertTrue(named.contains(key), "star \(key), \(verb.name), is on the map")
            }
        }
    }

    func testTheDisplayKeysStandOnlyWithSomewhereToSendAWindow() {
        let stage = Stage()
        stage.engine.displayCount = { 1 }
        XCTAssertNil(stage.engine.starMap().names["["])
        stage.engine.displayCount = { 2 }
        XCTAssertEqual(stage.engine.starMap().names["["], "Previous")
        XCTAssertEqual(stage.engine.starMap().names["]"], "Next")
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
        func scene(_ beat: Opening.Beat, readsKeys: Bool = false) -> Opening.Scene? {
            Opening.lodestar.scenes(readsKeys: readsKeys).first { $0.beat == beat }
        }
        XCTAssertEqual(scene(.letter)?.steps, [.press("m", star: true)])
        XCTAssertEqual(scene(.beside)?.steps, [.press("n", star: true, shift: true)])
        XCTAssertEqual(scene(.beside)?.say.contains("beside"), true)
        XCTAssertEqual(scene(.marked, readsKeys: true)?.steps, [.press("return")], "before Accessibility, star and Tab is macOS’s app switcher")
        XCTAssertNil(scene(.mark, readsKeys: true))
        XCTAssertEqual(scene(.mark)?.steps, [.press("tab", star: true)])
        XCTAssertEqual(scene(.fix)?.steps, [.press("return")])
    }

    func testTheEditorIsOnUntilSomeoneTurnsItOff() {
        XCTAssertTrue(Config().editorEnabled)
    }
}
