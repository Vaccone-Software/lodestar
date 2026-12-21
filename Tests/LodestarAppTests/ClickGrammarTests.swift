import AppKit
@testable import lodestar
@testable import LodestarEngine
@testable import LodestarNavigator
@testable import LodestarShell
@testable import LodestarWindows
import Stoic
import StoicTesting
import XCTest

final class ClickGrammarTests: XCTestCase {
    private var stage: Stage!
    private var select: SelectController {
        stage.engine.select
    }

    private let share = CGRect(x: 100, y: 20, width: 80, height: 24)
    private let save = CGRect(x: 300, y: 20, width: 80, height: 24)

    override func setUp() {
        stage = Stage()
        stage.model.stand(WindowModel.Window(
            id: 9, element: AXUIElementCreateSystemWide(), pid: 1, appName: "Brave Browser",
            bundleID: "com.brave.Browser", title: "page",
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            isMinimized: false, isAlive: true, lastFocused: Date(),
        ))
        select.sensing = { _ in nil }
        select.harvesting = { _, _, _ in }
        select.letters = "jkl"
    }

    override func tearDown() {
        select.exit()
        stage = nil
    }

    private func target(_ frame: CGRect, text: Bool = false) -> HintTargets.Target {
        HintTargets.Target(element: AXUIElementCreateSystemWide(), frame: frame, isTextInput: text, viaAction: false)
    }

    private func line(_ text: String, _ frame: CGRect) -> SelectController.Found {
        (element: AXUIElementCreateSystemWide(), frame: frame, text: text, settable: false, bounded: false, lineTier: true)
    }

    private func settle(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                        until condition: () -> Bool)
    {
        let deadline = Date().addingTimeInterval(60)
        while !condition() {
            guard Date() < deadline else { XCTFail("never settled: \(what)", file: file, line: line); return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func advance(_ time: TestClock, _ duration: Duration) {
        let moved = expectation(description: "the clock moved")
        Task { await time.advance(by: duration); moved.fulfill() }
        wait(for: [moved], timeout: 60)
    }

    private func withLetters(_ targets: [HintTargets.Target], beside words: [SelectController.Found] = [], _ body: (TestClock) throws -> Void) rethrows {
        let time = TestClock()
        try withAmbient({ $0.clock = time.erased }) {
            XCTAssertTrue(select.enter(door: .click))
            if !words.isEmpty {
                select.adopt(words)
            }
            select.landPressables(targets)
            advance(time, SelectController.lettersLand)
            try body(time)
        }
    }

    private func searchLands(_ word: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(select.clickKey("/", shift: false, control: false), .pending)
        for letter in word {
            XCTAssertEqual(select.clickKey(String(letter), shift: false, control: false), .pending, file: file, line: line)
        }
        settle("the search is drawn", file: file, line: line) { select.shownChips.contains { $0.style == .best } }
    }

    private func clicked(_ frame: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        settle("the click", file: file, line: line) { !stage.clicks.isEmpty }
        XCTAssertEqual(stage.clicks.count, 1, file: file, line: line)
        XCTAssertEqual(stage.clicks.first, SyntheticPointer.click(at: CGPoint(x: frame.midX, y: frame.midY), right: false),
                       file: file, line: line)
    }

    func testAPlainLetterClicksAndLeaves() {
        withLetters([target(share), target(save)]) { _ in
            XCTAssertEqual(select.clickKey("k", shift: false, control: false), .fired)
            clicked(save)
        }
    }

    func testShiftClicksAndStays() {
        withLetters([target(share), target(save)]) { _ in
            XCTAssertEqual(select.clickKey("j", shift: true, control: false), .firedStaying)
            clicked(share)
        }
    }

    func testATextFieldEndsTheLensEvenWithShift() {
        withLetters([target(share, text: true)]) { _ in
            XCTAssertEqual(select.clickKey("j", shift: true, control: false), .firedFocus)
        }
    }

    func testControlRightClicks() {
        withLetters([target(share)]) { _ in
            XCTAssertEqual(select.clickKey("j", shift: false, control: true), .fired)
            settle("the click") { !stage.clicks.isEmpty }
            XCTAssertEqual(stage.clicks.first,
                           SyntheticPointer.click(at: CGPoint(x: share.midX, y: share.midY), right: true))
        }
    }

    func testTheLastLetterOfAPairSaysWhetherToStay() {
        select.letters = "jklf"
        let many = (0 ..< 5).map { target(CGRect(x: 10 + CGFloat($0) * 100, y: 20, width: 80, height: 24)) }
        withLetters(many, beside: [line("Elsewhere", CGRect(x: 10, y: 600, width: 200, height: 20))]) { _ in
            XCTAssertEqual(select.shownChips.map(\.label), ["jj", "jk", "jl", "jf", "kj"])
            XCTAssertEqual(select.clickKey("j", shift: false, control: false), .pending)
            XCTAssertEqual(select.clickKey("k", shift: true, control: false), .firedStaying)
            clicked(many[1].frame)
        }
    }

    func testALetterBeforeItsKeyCouldBeReadClicksNothing() {
        let time = TestClock()
        withAmbient({ $0.clock = time.erased }) {
            XCTAssertTrue(select.enter(door: .click))
            XCTAssertEqual(select.clickKey("j", shift: false, control: false), .pending, "nothing is drawn")
            select.landPressables([target(share)])
            XCTAssertEqual(select.clickKey("j", shift: false, control: false), .pending, "drawn this instant, read by no one")
            advance(time, SelectController.lettersLand)
            XCTAssertEqual(select.clickKey("j", shift: false, control: false), .fired)
        }
        clicked(share)
    }

    func testTheScreenIsAskedForAtTheFirstSearchAndNeverByTheLetters() {
        var asked = 0
        var notes: [String] = []
        select.mayReadScreen = { false }
        select.requestScreen = { asked += 1 }
        select.flash = { notes.append($0) }
        withLetters([target(share), target(save)]) { _ in
            XCTAssertEqual(asked, 0)
            _ = select.clickKey("/", shift: false, control: false)
            XCTAssertEqual(asked, 1)
            _ = select.clickKey("delete", shift: false, control: false)
            _ = select.clickKey("/", shift: false, control: false)
            XCTAssertEqual(asked, 1)
            XCTAssertEqual(notes, [])
            select.exit()
            XCTAssertEqual(notes.count, 1)
            select.exit()
            XCTAssertEqual(notes.count, 1)
        }
    }

    func testAMacThatMayReadTheScreenIsNeverAsked() {
        var asked = 0
        select.mayReadScreen = { true }
        select.requestScreen = { asked += 1 }
        withLetters([target(share)]) { _ in
            _ = select.clickKey("/", shift: false, control: false)
            XCTAssertEqual(asked, 0)
        }
    }

    func testAPlainLetterNeverSearches() {
        withLetters([target(share)]) { _ in
            select.adopt([line("Share Save", CGRect(x: 100, y: 20, width: 200, height: 20))])
            XCTAssertEqual(select.clickKey("s", shift: false, control: false), .pending)
            XCTAssertFalse(select.searching)
            XCTAssertNil(select.pill?.state?.offer, "the pill is the mode and the app, and no instruction")
            XCTAssertNil(select.pill?.state?.text)
        }
    }

    func testReturnClicksTheBestMatchAndItWearsReturn() {
        withLetters([target(save)]) { _ in
            select.adopt([line("save it later", CGRect(x: 10, y: 4, width: 200, height: 10)), line("Save", save)])
            searchLands("save")
            let best = select.shownChips.filter { $0.style == .best }
            XCTAssertEqual(best.map(\.frames), [[save]], "the one that presses, not the one that reads first")
            XCTAssertEqual(best.first?.legend, "⏎")
            XCTAssertEqual(select.shownChips.filter { $0.style == .match }.map(\.legend), ["⌥J"],
                           "the others say the whole of what picks them")
            XCTAssertEqual(select.clickKey("return", shift: false, control: false), .fired)
            clicked(save)
        }
    }

    func testOptionPicksAnotherMatchAndShiftOnlyTypes() throws {
        let prose = CGRect(x: 10, y: 400, width: 80, height: 20)
        try withLetters([target(save)]) { _ in
            select.adopt([line("save", prose), line("Save", save)])
            searchLands("sav")
            XCTAssertEqual(select.clickKey("e", shift: true, control: false), .pending, "a capital is a letter")
            settle("the whole word is drawn") { select.pill?.state?.text == "save" && select.shownChips.count == 2 }
            let other = try XCTUnwrap(select.shownChips.first { $0.style == .match })
            XCTAssertEqual(select.clickKey(other.label, shift: false, control: false, option: true), .fired)
            clicked(prose)
        }
    }

    func testReturnPressedBeforeTheMatchesAreDrawnClicksWhenTheyAre() {
        withLetters([target(save)]) { _ in
            var left = 0
            select.onLensDone = { left += 1 }
            select.adopt([line("Save", save)])
            _ = select.clickKey("/", shift: false, control: false)
            for key in ["s", "a", "v", "return"] {
                XCTAssertEqual(select.clickKey(key, shift: false, control: false), .pending)
            }
            clicked(save)
            XCTAssertEqual(left, 1, "and the lens ends")
        }
    }

    func testDeleteOnAnEmptySearchBringsTheLettersBack() {
        withLetters([target(share)]) { _ in
            _ = select.clickKey("/", shift: false, control: false)
            XCTAssertTrue(select.shownChips.isEmpty, "the letters step aside for the search")
            select.backspace()
            XCTAssertEqual(select.shownChips.map(\.label), ["j"])
            XCTAssertEqual(select.clickKey("j", shift: false, control: false), .fired)
        }
    }

    private func commandClicked(_ frame: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        settle("the click", file: file, line: line) { !stage.clicks.isEmpty }
        XCTAssertEqual(stage.clicks.first,
                       SyntheticPointer.click(at: CGPoint(x: frame.midX, y: frame.midY), command: true),
                       file: file, line: line)
    }

    func testCommandClicksWhatWearsTheLetter() {
        withLetters([target(share)]) { _ in
            select.keyFlags = .maskCommand
            XCTAssertEqual(select.clickKey("j", shift: false, control: false), .fired)
            commandClicked(share)
        }
    }

    func testCommandAndShiftClickAndStayForTheNextLink() {
        withLetters([target(share)]) { _ in
            select.keyFlags = [.maskCommand, .maskShift]
            XCTAssertEqual(select.clickKey("j", shift: true, control: false), .firedStaying)
            commandClicked(share)
        }
    }

    func testCommandReturnClicksTheBestMatch() {
        withLetters([target(save)]) { _ in
            select.adopt([line("Save", save)])
            searchLands("save")
            select.keyFlags = .maskCommand
            XCTAssertEqual(select.clickKey("s", shift: false, control: false), .handBack, "a shortcut is the app's")
            XCTAssertEqual(select.clickKey("return", shift: false, control: false), .fired)
            commandClicked(save)
        }
    }

    func testACommandKeyNoLetterWearsGoesToTheApp() {
        withLetters([target(share)]) { _ in
            select.keyFlags = .maskCommand
            XCTAssertEqual(select.clickKey("w", shift: false, control: false), .handBack)
            XCTAssertTrue(stage.clicks.isEmpty)
        }
    }
}
