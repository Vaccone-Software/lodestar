@testable import lodestar
@testable import LodestarEngine
@testable import LodestarNavigator
@testable import LodestarShell
import XCTest

final class ModeSheetTests: XCTestCase {
    private func keys(_ sections: [CheatSheet.Section]) -> [String] {
        sections.flatMap { $0.rows.map(\.key) }
    }

    func testScrollsSheetNamesEveryKeyTheModeOwns() {
        let stage = Stage()
        let sections = stage.engine.cheatSections(for: .scroll)
        XCTAssertEqual(sections.map(\.header), ["Scroll"])
        for key in ["J K", "H L", "D U", "G G", "0 $", "/", "esc", "?"] {
            XCTAssertTrue(keys(sections).contains(key), "\(key) is on the sheet")
        }
    }

    func testTheAimBandsSheet() {
        let stage = Stage()
        let sections = stage.engine.cheatSections(for: .scrollAim)
        XCTAssertEqual(sections.map(\.header), ["Aim"])
        for key in ["⏎", "⌫", "⌘V", "esc"] {
            XCTAssertTrue(keys(sections).contains(key))
        }
    }

    func testClickAndSelectSheets() {
        let stage = Stage()
        let click = keys(stage.engine.cheatSections(for: .hints))
        XCTAssertTrue(click.contains("A…Z") && click.contains("⇧A…Z") && click.contains("⌃A…Z") && click.contains("⌘A…Z") && click.contains("/") && click.contains("esc"))
        let select = keys(stage.engine.cheatSections(for: .select))
        XCTAssertTrue(select.contains("⌘C") && select.contains("⏎") && select.contains("⌥A…Z") && select.contains("esc"))
    }

    func testTheStripsSheet() {
        let stage = Stage()
        let sections = stage.engine.cheatSections(for: .paste(searching: false))
        XCTAssertEqual(sections.map(\.header), ["Keep"])
        for key in ["J…A", "1…4", "/", "⇥", "E", "?", "esc"] {
            XCTAssertTrue(keys(sections).contains(key), key)
        }
    }

    func testIdleGetsTheWholeSystem() {
        let stage = Stage()
        let sections = stage.engine.cheatSections(for: .idle)
        XCTAssertTrue(sections.map(\.header).contains("Star, then"))
        for key in ["␣", "⏎", ".", ";", "/", "-", "'", ",", "?", "1…9", "⇧1…9", "0", "\\", "[ ]", "← →", "⇧⇥", "⇧⌘V", "esc"] {
            XCTAssertTrue(keys(sections).contains(key), "\(key) is on the full sheet")
        }
        XCTAssertTrue(keys(sections).contains("`"), "scroll's door is on the full sheet")
    }

    func testTheFullSheetLeavesOutWhatIsOffAndQuietsWhatIsUnused() {
        let rows = HotkeyEngine.everyKey(disabled: ["scroll"], dormant: ["hints": 120], editor: false, apps: []).flatMap(\.rows)
        XCTAssertFalse(rows.contains { $0.key == "`" }, "a gesture turned off is not a key")
        XCTAssertFalse(rows.contains { $0.key == "⇥" }, "Fix is there with the editor")
        let click = rows.first { $0.key == ";" }
        XCTAssertEqual(click?.dimmed, true)
        XCTAssertEqual(click?.label.contains("not used in 120 days"), true)
    }

    func testEveryNameOnASheetStartsInOneLine() {
        let view = CheatSheet.columns(HotkeyEngine.everyKey(apps: [GuideRow(key: "m", label: "Mail"), GuideRow(key: "w", label: "Work")]))
        view.layoutSubtreeIfNeeded()
        let columns = (view as? NSStackView)?.arrangedSubviews ?? []
        XCTAssertEqual(columns.count, 3, "Without star stands under the windows")
        for column in columns {
            let rows = column.subviews.compactMap { $0 as? LegendRow }
            XCTAssertGreaterThan(rows.count, 1)
            let starts = Set(rows.compactMap { row in
                row.line.arrangedSubviews.first { $0 is KeyWords }.map { $0.convert($0.bounds, to: column).minX.rounded() }
            })
            XCTAssertEqual(starts.count, 1, "\(starts)")
        }
    }

    func testEveryLensSheetHasAWayOutAndTheSheetKey() {
        let stage = Stage()
        for state in [EngineCore.State.scroll, .scrollAim, .hints, .select] {
            let k = keys(stage.engine.cheatSections(for: state))
            XCTAssertTrue(k.contains("esc"), "\(state) says how to leave")
            XCTAssertTrue(k.contains("?"), "\(state) names the sheet's own key")
        }
    }
}
