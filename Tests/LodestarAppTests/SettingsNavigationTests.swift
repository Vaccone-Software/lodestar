import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarSettings
import XCTest

final class SettingsNavigationTests: XCTestCase {
    private let general = 0
    private let keep = SettingsModel.placeIndex("Keep")!

    private func window(_ written: @escaping (String) -> Void) -> SettingsController {
        let settings = SettingsController()
        settings.apply = { path, _ in written(path); return nil }
        settings.applyEntries = { removals, sets in
            for path in removals {
                written(path.joined(separator: "."))
            }
            for (path, _) in sets {
                written(path.joined(separator: "."))
            }
            return nil
        }
        var config = Config()
        config.clipboardExcludePatterns = ["secret"]
        settings.config = config
        return settings
    }

    private func row(_ settings: SettingsController, _ place: Int, _ path: String) throws -> SettingsModel.Row {
        try XCTUnwrap(settings.sectionsForTesting[place].rows.first { $0.path == path }, path)
    }

    func testALandingFromAListLeavesTheListBehind() throws {
        var written: [String] = []
        let settings = window { written.append($0) }
        defer { settings.close() }
        settings.renderForTesting(place: keep)
        let excluded = try row(settings, keep, "clipboard.exclude")
        try settings.pressForTesting(XCTUnwrap(excluded.letter))
        XCTAssertTrue(settings.inListForTesting, "the list has the keys")
        settings.searchForTesting("sounds")
        let sounds = try XCTUnwrap(settings.sectionsForTesting[general].rows.firstIndex { $0.path == "app.sounds" })
        settings.landForTesting(place: general, row: sounds)
        XCTAssertFalse(settings.inListForTesting, "the list stayed in Keep")
        try settings.keyForTesting(XCTUnwrap(settings.sectionsForTesting[general].rows[sounds].letter))
        XCTAssertEqual(written, ["app.sounds"], "the key is General's row's")
    }

    func testAQuestionLeftWithEscapeIsNoLongerBeingRead() {
        let settings = window { _ in }
        defer { settings.close() }
        settings.ask = { _, _, _ in }
        settings.renderForTesting(place: general)
        settings.searchForTesting("")
        settings.typeSearchForTesting("where do sounds live")
        XCTAssertTrue(settings.shownTextsForTesting.contains("Reading the question"))
        settings.keyForTesting("escape")
        settings.keyForTesting("/")
        settings.typeSearchForTesting("zqxj")
        XCTAssertFalse(settings.shownTextsForTesting.contains("Reading the question"), "nothing is being read")
        XCTAssertTrue(settings.shownTextsForTesting.contains("Nothing matches"))
    }

    func testAQuestionCutBelowThreeWordsIsNoLongerBeingRead() {
        let settings = window { _ in }
        defer { settings.close() }
        var answers: [(String?) -> Void] = []
        settings.ask = { _, _, answer in answers.append(answer) }
        settings.renderForTesting(place: general)
        settings.searchForTesting("")
        settings.typeSearchForTesting("zqxj vbnm wxyz")
        XCTAssertTrue(settings.shownTextsForTesting.contains("Reading the question"))
        settings.typeSearchForTesting("zqxj vbnm")
        XCTAssertFalse(settings.shownTextsForTesting.contains("Reading the question"), "two words are not a question")
        XCTAssertTrue(settings.shownTextsForTesting.contains("Nothing matches"))
        answers.forEach { $0(nil) }
        XCTAssertFalse(settings.shownTextsForTesting.contains("Reading the question"), "the late answer changes nothing")
        XCTAssertTrue(settings.shownTextsForTesting.contains("Nothing matches"))
    }
}
