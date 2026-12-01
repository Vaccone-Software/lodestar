import AppKit
import XCTest
@testable import lodestar
@testable import LodestarCore

/// Where the window is and where its keys go. Every way of moving to
/// another place leaves a list's focus behind, so the next key is the new
/// place's, never a list's that is not there.
final class SettingsNavigationTests: XCTestCase {
    private let general = 0
    private let keep = SettingsModel.placeIndex("Keep")!

    private func window(_ written: @escaping (String) -> Void) -> SettingsController {
        let settings = SettingsController()
        settings.apply = { path, _ in written(path); return nil }
        settings.applyEntries = { removals, sets in
            for path in removals { written(path.joined(separator: ".")) }
            for (path, _) in sets { written(path.joined(separator: ".")) }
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

    /// A list entered, the Search keycap clicked, a hit landed on in another
    /// place: the list's focus came along, and the next key read the new
    /// place's row at the list's number unchecked (a trap where the place
    /// is shorter, a removal from another table where that row is one, and
    /// here a key swallowed).
    func testALandingFromAListLeavesTheListBehind() throws {
        var written: [String] = []
        let settings = window { written.append($0) }
        defer { settings.close() }
        settings.renderForTesting(place: keep)
        let excluded = try row(settings, keep, "clipboard.exclude")
        settings.pressForTesting(try XCTUnwrap(excluded.letter))
        XCTAssertTrue(settings.inListForTesting, "the list has the keys")
        settings.searchForTesting("sounds")
        let sounds = try XCTUnwrap(settings.sectionsForTesting[general].rows.firstIndex { $0.path == "app.sounds" })
        settings.landForTesting(place: general, row: sounds)
        XCTAssertFalse(settings.inListForTesting, "the list stayed in Keep")
        settings.keyForTesting(try XCTUnwrap(settings.sectionsForTesting[general].rows[sounds].letter))
        XCTAssertEqual(written, ["app.sounds"], "the key is General's row's")
    }

    /// A question asked of the model and left with escape before it was
    /// answered: the next search said it was still reading the question.
    func testAQuestionLeftWithEscapeIsNoLongerBeingRead() throws {
        let settings = window { _ in }
        defer { settings.close() }
        settings.ask = { _, _, _ in } // never answers
        settings.renderForTesting(place: general)
        settings.searchForTesting("")
        settings.typeSearchForTesting("where do sounds live")
        XCTAssertTrue(settings.shownTextsForTesting.contains("Reading the question"))
        settings.keyForTesting("escape")
        // Opened again by its key, as the hand does: the keycap's own
        // press would start the search afresh whatever escape left.
        settings.keyForTesting("/")
        settings.typeSearchForTesting("zqxj")
        XCTAssertFalse(settings.shownTextsForTesting.contains("Reading the question"), "nothing is being read")
        XCTAssertTrue(settings.shownTextsForTesting.contains("Nothing matches"))
    }
}
