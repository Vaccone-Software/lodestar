import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarSettings
import XCTest

final class SettingsPlacesTests: XCTestCase {
    private func controller() -> SettingsController {
        let controller = SettingsController.preview(-1)
        controller.rerender()
        return controller
    }

    func testItOpensOnTheOverviewAndADigitOpensAPlace() {
        let settings = controller()
        XCTAssertNil(settings.placeForTesting, "the overview is home")
        settings.pressForTesting("a")
        XCTAssertNil(settings.placeForTesting, "letters are rows, and the overview has none")
        settings.pressForTesting("3")
        XCTAssertEqual(settings.placeForTesting, 3, "3 is Keep")
        settings.pressForTesting("8")
        XCTAssertEqual(settings.placeForTesting, 8, "a digit works from inside a place too")
        settings.close()
    }

    func testEscapeStepsBackOneLevel() throws {
        let settings = controller()
        settings.pressForTesting("1")
        let write = SettingsModel.catalog(config: Config(), machine: .init())[1]
        try settings.pressForTesting(SettingsModel.labelAlphabet[XCTUnwrap(write.rows.firstIndex { $0.path == "draft.words" })])
        XCTAssertEqual(settings.pageForTesting, SettingsModel.wordsPage)
        settings.pressForTesting("escape")
        XCTAssertNil(settings.pageForTesting)
        XCTAssertEqual(settings.placeForTesting, 1, "back to the place it was opened from")
        settings.pressForTesting("escape")
        XCTAssertNil(settings.placeForTesting, "back to the overview")
        settings.close()
    }

    func testWordsReturnsToWhicheverPlaceOpenedIt() throws {
        let settings = controller()
        let speak = SettingsModel.catalog(config: Config(), machine: .init())[4]
        let words = try SettingsModel.labelAlphabet[XCTUnwrap(speak.rows.firstIndex { $0.path == "draft.words" })]
        settings.pressForTesting("4")
        settings.pressForTesting(words)
        XCTAssertEqual(settings.pageForTesting, SettingsModel.wordsPage)
        settings.pressForTesting("escape")
        XCTAssertEqual(settings.placeForTesting, 4, "Speak, not Write")
        settings.close()
    }

    func testADeleteAsksForItsLetterTwice() throws {
        let settings = controller()
        var performed: [String] = []
        settings.perform = { performed.append($0) }
        let wellbeing = SettingsModel.catalog(config: Config(), machine: .init())[8]
        let delete = try SettingsModel.labelAlphabet[XCTUnwrap(wellbeing.rows.firstIndex { $0.title == "Delete the logbook" })]
        settings.pressForTesting("8")
        settings.pressForTesting(delete)
        XCTAssertEqual(performed, [], "the first press only asks")
        settings.pressForTesting("b")
        XCTAssertEqual(performed, [], "any other key lets the ask go")
        settings.pressForTesting(delete)
        settings.pressForTesting(delete)
        XCTAssertEqual(performed, ["delete-logbook"])
        settings.close()
    }

    func testTheScopedDoorOpensThePlaceForTheSurface() {
        let settings = controller()
        settings.openForTesting(place: "Speak")
        XCTAssertEqual(settings.placeForTesting, 4)
        settings.openForTesting(place: nil)
        XCTAssertNil(settings.placeForTesting, "nothing in front, the overview")
        settings.close()
    }

    func testALandingStandsOnlyUntilTheNextKey() {
        let settings = controller()
        settings.landForTesting(place: 4, row: 1)
        XCTAssertEqual(settings.placeForTesting, 4)
        XCTAssertEqual(settings.landingForTesting, 1, "the border lands on its row")
        settings.keyForTesting("down")
        XCTAssertNil(settings.landingForTesting, "the next key moves on")
        settings.rerender()
        XCTAssertNil(settings.landingForTesting, "and a render does not bring it back")
        settings.close()
    }

    func testALandingOnAFieldStillClearsAtTheNextKey() {
        let settings = controller()
        settings.landForTesting(place: 5, row: 2)
        XCTAssertEqual(settings.landingForTesting, 2)
        settings.keyForTesting("1")
        XCTAssertNil(settings.landingForTesting)
        settings.close()
    }

    func testAnotherPlaceNeverWearsTheLanding() {
        let settings = controller()
        settings.landForTesting(place: 4, row: 1)
        settings.pressForTesting("3")
        XCTAssertEqual(settings.placeForTesting, 3)
        XCTAssertNil(settings.landingForTesting, "Keep's second row is not the row that was found")
        settings.pressForTesting("4")
        XCTAssertNil(settings.landingForTesting, "nor does the landing come back")
        settings.close()
    }
}
