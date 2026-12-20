@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarSettings
@testable import LodestarShell
import XCTest

final class NamesTests: XCTestCase {
    func testTheMapAndSettingsCallEachFeatureTheSameThing() {
        let map = StarMap.names(disabled: [], editor: true)
        for (gesture, key) in [("launcher", "space"), ("web-bar", "return"), ("commands", "-"), ("draft", "."), ("scroll", "`"),
                               ("hints", ";"), ("select", "/"), ("breaths", "'"), ("graph", "="), ("settings", ",")]
        {
            XCTAssertEqual(map[key], SettingsModel.gestureNames[gesture]?.name, gesture)
        }
        XCTAssertEqual(map["tab"], "Editor")
    }

    func testALessonIsNamedAsTheMapNamesItsKey() {
        let map = StarMap.names(disabled: [], editor: true)
        for (lesson, key) in [(Curriculum.Lesson.launcher, "space"), (.web, "return"), (.commands, "-"), (.draft, "."),
                              (.scroll, "`"), (.inside, ";"), (.select, "/"), (.letters, "="), (.layouts, "'")]
        {
            XCTAssertEqual(WalkController.lessonCard(lesson).rows.first?.label, map[key], "\(lesson)")
        }
    }

    func testNobodyIsToldAboutLode() {
        for (gesture, words) in SettingsModel.gestureNames {
            XCTAssertFalse((words.name + (words.detail ?? "")).lowercased().contains("lode "), gesture)
        }
    }
}
