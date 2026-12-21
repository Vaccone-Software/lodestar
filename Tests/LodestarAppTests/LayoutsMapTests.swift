@testable import lodestar
@testable import LodestarNavigator
@testable import LodestarShell
import XCTest

final class LayoutsMapTests: XCTestCase {
    private let saved = [
        StarMap.Layout(path: "w", apps: ["Mail", "Notes"], latest: true),
        StarMap.Layout(path: "t", apps: ["Terminal", "Terminal"]),
        StarMap.Layout(path: "b", apps: ["Brave Browser", "Slack"]),
        StarMap.Layout(path: "ga", apps: ["Mail"]),
        StarMap.Layout(path: "gb", apps: ["Notes", "Mail"]),
    ]

    private func keys(_ map: StarMap) -> [String: String] {
        StarMapView(map).drawn
    }

    func testEachLayoutStandsOnItsOwnKey() {
        let keys = keys(StarMap.layouts(saved))
        XCTAssertEqual(keys["w"], "Mail, Notes")
        XCTAssertEqual(keys["b"], "Brave, Slack")
        XCTAssertEqual(keys["g"], "2 layouts")
        XCTAssertEqual(keys["'"], "Save over w")
        XCTAssertEqual(keys["shift"], "Save")
        XCTAssertEqual(keys["delete"], "Delete")
        XCTAssertNil(keys["e"], "a letter with no layout is sunk, as on the map")
    }

    func testTwoWindowsOfOneAppAreCounted() {
        let map = StarMap.layouts(saved)
        XCTAssertEqual(StarMapView.lines(map.apps["t"] ?? [], room: 60).map(\.text), ["Terminal", "2 windows"])
    }

    func testTheNextLetterStandsAlone() {
        let keys = keys(StarMap.layouts(saved, after: ["g"]))
        XCTAssertEqual(keys, ["a": "Mail", "b": "Notes, Mail", "shift": "Save", "delete": "Delete"])
        XCTAssertEqual(StarMap.layoutsSentence(any: true, after: ["g"], deleting: false, note: nil),
                       "[lode]['][g] then the next letter")
    }

    func testDeletingNamesOnlyWhatItCanDelete() {
        let keys = keys(StarMap.layouts(saved, deleting: true))
        XCTAssertEqual(Set(keys.keys), ["w", "t", "b", "g", "delete"])
        XCTAssertEqual(keys["delete"], "Back")
    }

    func testWithNothingSavedTheMapSaysHowToSave() {
        XCTAssertEqual(keys(StarMap.layouts([])), ["shift": "Save"])
        XCTAssertEqual(StarMap.layoutsSentence(any: false, after: [], deleting: false, note: nil),
                       "No layouts yet. Hold [⇧] and press a letter to save these windows")
    }

    func testAMissSaysWhatToDoNext() {
        XCTAssertEqual(StarMap.layoutsSentence(any: true, after: [], deleting: false,
                                               note: "✕ No layout on e yet\nHold Shift and press e to save one"),
                       "No layout on e yet. Hold Shift and press e to save one")
    }

    func testAFastHandNeverSeesTheMapAndAWaitingOneDoes() {
        let stage = Stage()
        stage.hold()
        stage.press("'")
        stage.release()
        XCTAssertNotEqual(stage.hud.owner, .guide, "the layouts wait as long as the map does")
        stage.clock.advance(by: 0.5)
        XCTAssertEqual(stage.hud.owner, .guide)
        XCTAssertEqual(stage.hud.titleText, "layouts")
        stage.press("escape")
        XCTAssertEqual(stage.hud.owner, .none)
    }

    func testTheMapTurnsIntoTheLayoutsAtOnce() {
        let stage = Stage()
        stage.hold()
        stage.clock.advance(by: 0.5)
        XCTAssertEqual(stage.hud.titleText, "star")
        stage.press("'")
        XCTAssertEqual(stage.hud.owner, .guide)
        XCTAssertEqual(stage.hud.titleText, "layouts")
    }

    func testAMissShowsTheLayoutsAtOnce() {
        let stage = Stage()
        stage.hold()
        stage.press("'")
        stage.release()
        stage.press("e")
        XCTAssertEqual(stage.hud.owner, .guide)
        XCTAssertEqual(stage.hud.titleText, "layouts")
    }

    private func beside(_ width: CGFloat, _ height: CGFloat, _ check: (HUD, NSRect) -> Void) throws {
        try withPresentationFrame(Stage.screen(width, height)) {
            let hud = HUD()
            let keys = DoorPanel()
            keys.show(.layouts)
            let taken = try XCTUnwrap(keys.frame)
            hud.showLayouts(StarMap.layouts(saved), sentence: "Hold", clear: taken)
            check(hud, taken)
            hud.hide()
            keys.hide()
            XCTAssertNil(keys.frame)
        }
    }

    func testTheLayoutsStepDownForTheDoorsKeys() throws {
        try beside(1512, 900) { hud, keys in
            XCTAssertEqual(hud.owner, .guide)
            XCTAssertFalse(hud.window.paneFrame.intersects(keys))
        }
    }

    func testTheDoorsKeysStandAloneWhereBothDoNotFit() throws {
        try beside(1280, 700) { hud, _ in
            XCTAssertEqual(hud.owner, .none, "a map cut short or covered says less than the keys alone")
        }
    }

    func testClosingTheDoorsKeysBringsTheLayoutsBack() {
        let stage = Stage()
        withPresentationFrame(Stage.screen(1280, 700)) {
            stage.hold()
            stage.press("'")
            stage.clock.advance(by: 0.5)
            XCTAssertEqual(stage.hud.owner, .guide)
            stage.press("/", shift: true)
            XCTAssertTrue(stage.engine.doorPanel.isVisible)
            XCTAssertEqual(stage.hud.owner, .none)
            stage.press("/", shift: true)
            XCTAssertFalse(stage.engine.doorPanel.isVisible)
            XCTAssertEqual(stage.hud.owner, .guide)
            stage.press("escape")
        }
    }
}
