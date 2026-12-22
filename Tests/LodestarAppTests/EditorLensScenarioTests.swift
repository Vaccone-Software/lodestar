import AppKit
@testable import lodestar
@testable import LodestarCore
@testable import LodestarEditor
@testable import LodestarLanguage
@testable import LodestarNavigator
@testable import LodestarShell
@testable import LodestarWindows
import XCTest

final class EditorLensScenarioTests: XCTestCase {
    private final class FakeLens: EditorLens {
        var enabled = true
        var lensMarks: [EditorController.Mark] = []
        var fixed: [EditorIssue] = []
        var kept: [EditorIssue] = []
        var learned: [EditorIssue] = []
        var stale = false
        func fix(_ mark: EditorController.Mark, completion: @escaping (Bool) -> Void) {
            fixed.append(mark.issue)
            if !stale {
                lensMarks.removeAll { $0 == mark }
            }
            completion(true)
        }

        func ignore(_ mark: EditorController.Mark) {
            kept.append(mark.issue)
            lensMarks.removeAll { $0 == mark }
        }

        func learn(_ mark: EditorController.Mark) {
            learned.append(mark.issue)
            lensMarks.removeAll { $0 == mark }
        }

        func fixAll(_ marks: [EditorController.Mark], completion: @escaping (Int) -> Void) {
            fixed.append(contentsOf: marks.map(\.issue))
            if !stale {
                lensMarks.removeAll { marks.contains($0) }
            }
            completion(marks.count)
        }
    }

    private func stand(_ stage: Stage) {
        stage.model.stand(WindowModel.Window(
            id: 9, element: AXUIElementCreateSystemWide(), pid: 1, appName: "Slack",
            bundleID: "com.tinyspeck.slackmacgap", title: "editor",
            frame: CGRect(x: 0, y: 0, width: 900, height: 700),
            isMinimized: false, isAlive: true, lastFocused: Date(),
        ))
    }

    private func mark(_ original: String, _ replacement: String, x: CGFloat) -> EditorController.Mark {
        EditorController.Mark(issue: EditorIssue(range: NSRange(location: Int(x), length: original.count),
                                                 original: original, replacement: replacement, kind: .grammar),
                              rect: CGRect(x: x, y: 300, width: 60, height: 18))
    }

    private func stage(with marks: [EditorController.Mark]) -> (Stage, FakeLens) {
        let stage = Stage()
        stand(stage)
        let lens = FakeLens()
        lens.lensMarks = marks
        stage.engine.appEditor = lens
        return (stage, lens)
    }

    func testEveryMarkWearsALetterAndItsFix() throws {
        let (stage, lens) = stage(with: [mark("Their", "They're", x: 10), mark("recieve", "receive", x: 120)])
        stage.lode("tab")
        XCTAssertEqual(stage.engine.select.door, .editor)
        XCTAssertTrue(stage.engine.stateDescription.contains("hints"))
        let chips = stage.engine.select.shownChips
        XCTAssertEqual(chips.count, 2)
        XCTAssertTrue(chips.contains { $0.fix == "They're" }, "the letter's tag carries the fix it applies")
        let first = try XCTUnwrap(chips.first?.label.first).description
        XCTAssertTrue(stage.press(first))
        XCTAssertEqual(lens.fixed.count, 1, "a letter fixes")
        XCTAssertTrue(stage.engine.stateDescription.contains("hints"), "a mark remains, so the lens stands")
        let second = try XCTUnwrap(stage.engine.select.shownChips.first?.label.first).description
        XCTAssertTrue(stage.press(second))
        XCTAssertEqual(lens.fixed.count, 2)
        XCTAssertFalse(stage.engine.stateDescription.contains("hints"), "the last mark closes the lens")
    }

    func testStarQuestionMarkInTheLensShowsTheEditorsKeysNotClicks() {
        let (stage, lens) = stage(with: [mark("its", "it's", x: 10), mark("your", "you're", x: 120)])
        withExtendedLifetime(lens) {
            stage.lode("tab")
            XCTAssertEqual(stage.engine.select.door, .editor)
            stage.lode("/", shift: true)
            XCTAssertEqual(stage.engine.select.pill?.keysShown, true, "the sheet opens under the editor's pill")
            let sections = stage.engine.sheetSections()
            XCTAssertEqual(sections.map(\.header), ["Editor"])
            let labels = Dictionary(uniqueKeysWithValues: sections.flatMap(\.rows).map { ($0.key, $0.label) })
            XCTAssertEqual(labels["⏎"], "Fix every mark")
            XCTAssertEqual(labels["⇧A…Z"], "Leave it as written", "in Click, shift clicks and stays")
            XCTAssertEqual(labels["⌥A…Z"], "Learn the word")
            XCTAssertEqual(labels["⌫"], "Back one letter", "taking a fix back is the app's own ⌘Z")
            XCTAssertNil(labels["⌃A…Z"], "nothing in the lens right clicks")
        }
    }

    func testStarTabAsksOnceAndKeepsTheKeyFromTheApp() {
        let stage = Stage()
        var unanswered = true
        var asked = 0
        stage.engine.editorAsks = { unanswered }
        stage.engine.onAskEditor = { asked += 1 }
        stage.hold()
        XCTAssertTrue(stage.press("tab"), "the key is taken")
        XCTAssertEqual(asked, 1)
        unanswered = false
        XCTAssertFalse(stage.press("tab"), "turned off, the key is the app’s again")
        XCTAssertEqual(asked, 1)
        stage.release()
    }

    func testReturnFixesEveryMarkTheLensShows() {
        let (stage, lens) = stage(with: [mark("its", "it's", x: 10), mark("your", "you're", x: 120),
                                         mark("recieve", "receive", x: 240)])
        stage.lode("tab")
        XCTAssertEqual(stage.engine.select.pill?.state?.offer?.words, "Fix all 3", "the pill says what ⏎ takes")
        XCTAssertTrue(stage.press("return"))
        XCTAssertEqual(Set(lens.fixed.map(\.original)), ["its", "your", "recieve"])
        XCTAssertFalse(stage.engine.stateDescription.contains("hints"), "the lens closes behind it")
        XCTAssertFalse(stage.press("delete"), "and ⌫ is the app's, not an undo")
    }

    func testAfterFixingAllTheNextKeyGoesToTheApp() {
        let (stage, lens) = stage(with: [mark("its", "it's", x: 10), mark("your", "you're", x: 120)])
        withExtendedLifetime(lens) {
            stage.lode("tab")
            stage.press("return")
            XCTAssertEqual(lens.fixed.count, 2)
            XCTAssertFalse(stage.engine.stateDescription.contains("hints"), "the lens is over")
            XCTAssertFalse(stage.press("return"), "the second ⏎ is the app's")
            XCTAssertFalse(stage.engine.stateDescription.contains("hints"))
        }
    }

    func testAfterFixingAllTheLensNeverLettersTheFixedWordsAgain() {
        let (stage, lens) = stage(with: [mark("everyting", "everything", x: 10), mark("seasn", "season", x: 120),
                                         mark("tiem", "time", x: 240)])
        lens.stale = true
        withExtendedLifetime(lens) {
            stage.lode("tab")
            stage.press("return")
            XCTAssertEqual(lens.fixed.count, 3)
            stage.pump(until: { stage.engine.select.rescansSettled }, within: 2)
            XCTAssertTrue(stage.engine.select.shownChips.isEmpty, "no chip over a word already fixed")
            XCTAssertFalse(stage.press("x"), "the next key is the app's, not swallowed")
            XCTAssertFalse(stage.engine.stateDescription.contains("hints"))
        }
    }

    func testAfterOneFixTheLensLettersOnlyWhatIsLeft() throws {
        let (stage, lens) = stage(with: [mark("its", "it's", x: 10), mark("recieve", "receive", x: 120)])
        lens.stale = true
        try withExtendedLifetime(lens) {
            stage.lode("tab")
            let first = try XCTUnwrap(stage.engine.select.shownChips.first)
            stage.press(String(first.label.first!))
            stage.pump(until: { stage.engine.select.rescansSettled }, within: 2)
            let chips = stage.engine.select.shownChips
            XCTAssertEqual(chips.count, 1)
            XCTAssertFalse(chips.contains { $0.fix == first.fix }, "the fixed word is not lettered again")
        }
    }

    func testALetterNoLabelContinuesBringsTheFullSetBack() throws {
        let count = KeyboardLayout.chipAlphabet().count + 4
        let marks = (0 ..< count).map { mark("w\($0)", "r\($0)", x: CGFloat(10 + $0 * 40)) }
        let (stage, lens) = stage(with: marks)
        try withExtendedLifetime(lens) {
            stage.lode("tab")
            let all = stage.engine.select.shownChips
            XCTAssertEqual(all.count, count)
            XCTAssertTrue(all.allSatisfy { $0.label.count == 2 }, "more marks than letters, so pairs")
            let first = try String(XCTUnwrap(all.last?.label.first))
            stage.press(first)
            let narrowed = stage.engine.select.shownChips
            XCTAssertTrue((1 ..< count).contains(narrowed.count), "a first letter narrows the glass")
            let dead = try XCTUnwrap(stage.engine.select.letters.map(String.init).first { letter in
                !all.contains { $0.label == first + letter }
            })
            XCTAssertTrue(stage.press(dead), "the lens swallows a letter that continues nothing")
            XCTAssertEqual(stage.engine.select.shownChips.map(\.label), all.map(\.label),
                           "typed is empty again, so the full set returns")
        }
    }

    func testShiftAndALetterIgnores() throws {
        let (stage, lens) = stage(with: [mark("retile", "retiling", x: 10), mark("its", "it's", x: 120)])
        stage.lode("tab")
        let label = try XCTUnwrap(stage.engine.select.shownChips.first { $0.fix == "retiling" }?.label.first)
        XCTAssertTrue(stage.press(label.description, shift: true))
        XCTAssertEqual(lens.kept.map(\.original), ["retile"], "⇧ leaves the words, and fixes nothing")
        XCTAssertTrue(lens.fixed.isEmpty)
        XCTAssertTrue(lens.learned.isEmpty, "⇧ teaches nothing")
    }

    func testOptionAndALetterLearns() throws {
        let (stage, lens) = stage(with: [mark("Kubelet", "Kubelik", x: 10), mark("its", "it's", x: 120)])
        stage.lode("tab")
        let label = try XCTUnwrap(stage.engine.select.shownChips.first { $0.fix == "Kubelik" }?.label.first)
        XCTAssertTrue(stage.press(label.description, option: true))
        XCTAssertEqual(lens.learned.map(\.original), ["Kubelet"], "⌥ learns the word")
        XCTAssertTrue(lens.fixed.isEmpty)
        XCTAssertTrue(lens.kept.isEmpty)
    }

    func testDeleteWithNothingTypedTakesNothingBack() throws {
        let (stage, lens) = stage(with: [mark("its", "it's", x: 10), mark("your", "you're", x: 120)])
        try withExtendedLifetime(lens) {
            stage.lode("tab")
            let first = try XCTUnwrap(stage.engine.select.shownChips.first?.label.first).description
            stage.press(first)
            XCTAssertTrue(stage.press("delete"), "the lens's own key")
            XCTAssertEqual(lens.fixed.count, 1, "the fix stands")
            XCTAssertTrue(stage.engine.stateDescription.contains("hints"))
            XCTAssertEqual(stage.engine.select.shownChips.count, 1)
        }
    }

    func testNoMarksSaysSoAndStandsDown() {
        let (stage, lens) = stage(with: [])
        withExtendedLifetime(lens) {
            stage.lode("tab")
            XCTAssertFalse(stage.engine.stateDescription.contains("hints"))
            XCTAssertEqual(stage.hud.owner, .flash)
        }
    }

    func testWithTheEditorOffTheKeyOpensNothing() {
        let (stage, lens) = stage(with: [mark("its", "it's", x: 10)])
        lens.enabled = false
        stage.lode("tab")
        XCTAssertNotEqual(stage.engine.select.door, .editor)
        XCTAssertTrue(stage.engine.select.shownChips.isEmpty, "no door opened")
    }
}
