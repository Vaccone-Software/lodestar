@testable import lodestar
@testable import LodestarDraft
@testable import LodestarLanguage
@testable import LodestarText
import XCTest

final class DraftRunScenarioTests: XCTestCase {
    private func speaking() -> Stage {
        let stage = Stage()
        stage.draft.editingStyle = .standard
        stage.lode(".")
        return stage
    }

    func testWordsPastedBetweenTwoPhrasesStand() {
        let stage = speaking()
        stage.speech.settle("See the ticket")
        stage.pasteboard = ["ABC-123"]
        XCTAssertTrue(stage.commandPress("v"))
        XCTAssertTrue(stage.draft.buffer.text.contains("ABC-123"))
        stage.speech.settle("and tell Sam.")
        XCTAssertTrue(stage.draft.buffer.text.contains("ABC-123"), stage.draft.buffer.text)
        XCTAssertTrue(stage.draft.buffer.text.hasSuffix("tell Sam."), stage.draft.buffer.text)
    }

    func testWordsCutBetweenTwoPhrasesStayCut() {
        let stage = speaking()
        stage.speech.settle("Keep this secret")
        stage.chord("left", [.maskShift, .maskAlternate])
        XCTAssertTrue(stage.commandPress("x"))
        XCTAssertFalse(stage.draft.buffer.text.contains("secret"))
        stage.speech.settle("and go on.")
        XCTAssertFalse(stage.draft.buffer.text.contains("secret"), stage.draft.buffer.text)
    }

    func testAnUndoneBetweenTwoPhrasesStaysUndone() {
        let stage = speaking()
        stage.speech.settle("The first part.")
        stage.speech.settle("The second part.")
        XCTAssertTrue(stage.commandPress("z"))
        let undone = stage.draft.buffer.text
        XCTAssertFalse(undone.contains("second"), undone)
        stage.speech.settle("The third part.")
        XCTAssertFalse(stage.draft.buffer.text.contains("second"), stage.draft.buffer.text)
    }

    func testWordsSpokenOverStayReplacedWhenTheNextPhraseArrives() {
        let stage = speaking()
        stage.speech.settle("Call Robert")
        stage.chord("left", [.maskShift, .maskAlternate])
        stage.speech.settle("Alice")
        XCTAssertFalse(stage.draft.buffer.text.contains("Robert"))
        stage.speech.settle("about the trip.")
        XCTAssertFalse(stage.draft.buffer.text.contains("Robert"), stage.draft.buffer.text)
        XCTAssertTrue(stage.draft.buffer.text.contains("Alice"), stage.draft.buffer.text)
    }

    func testVimsSelectionIsWhatCommandCAndCommandXTake() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "one two", cursor: 0)
        stage.lode(".", shift: true)
        for key in ["escape", "v", "e"] {
            stage.press(key)
        }
        XCTAssertTrue(stage.commandPress("c"))
        XCTAssertEqual(stage.pasteboard.last, "one")
        for key in ["escape", "0", "v", "e"] {
            stage.press(key)
        }
        XCTAssertTrue(stage.commandPress("x"))
        XCTAssertEqual(stage.pasteboard.last, "one")
        XCTAssertEqual(stage.draft.buffer.text, " two")
        XCTAssertEqual(stage.draft.vim.mode, .normal)
    }

    private func landedEarly(ghost: String, then finals: [String]) -> String {
        let intent = GatedIntent(answers: [])
        let stage = Stage()
        stage.draft.intend = { await intent.rewrite($0) }
        stage.speech.settlesOnStop = false
        stage.lode(".")
        stage.speech.settle("Use the red one, actually no, the blue one.")
        stage.pump(until: { intent.asked.count == 1 })
        stage.speech.hear(ghost)
        stage.press("return")
        XCTAssertTrue(stage.draft.isOpen, "still reading the first phrase")
        for final in finals {
            stage.speech.settle(final)
        }
        let text = stage.draft.buffer.text
        intent.release(0)
        intent.release(1)
        return text
    }

    func testAFinalForWordsThatAlreadyLandedAsSeenIsNotAddedAgain() {
        let text = landedEarly(ghost: "and send it today", then: ["And send it today."])
        XCTAssertEqual(text.lowercased().components(separatedBy: "send it today").count, 2, text)
    }

    func testOnlyWhatALateFinalAddsLands() {
        let text = landedEarly(ghost: "and send it", then: ["And send it today."])
        XCTAssertEqual(text.lowercased().components(separatedBy: "send it").count, 2, text)
        XCTAssertTrue(text.contains("today"), text)
    }

    func testAPhraseAfterTheLandedWordsAreAccountedForLandsWhole() {
        let text = landedEarly(ghost: "and send it today", then: ["And send", "it today.", "Then rest."])
        XCTAssertEqual(text.lowercased().components(separatedBy: "it today").count, 2, text)
        XCTAssertTrue(text.contains("Then rest"), text)
    }

    func testAPasteFromWindowsKeepsOneLineBreakPerLine() {
        let stage = Stage()
        stage.draft.editingStyle = .standard
        stage.lode(".", shift: true)
        stage.pasteboard = ["one\r\ntwo\rthree"]
        XCTAssertTrue(stage.commandPress("v"))
        XCTAssertEqual(stage.draft.buffer.text, "one\ntwo\nthree")
    }

    func testAKeyWithNoAnsiNameTypesInTheDraftAndNeverReachesTheApp() {
        let stage = Stage()
        stage.draft.editingStyle = .standard
        stage.lode(".", shift: true)
        XCTAssertTrue(stage.pressKeycode(10), "the key beside 1 on an ISO keyboard")
        XCTAssertTrue(stage.pressKeycode(10, shift: true))
        XCTAssertEqual(stage.draft.buffer.text.count, 2, stage.draft.buffer.text)
        XCTAssertFalse(stage.pressKeycode(102), "a key that changes the language is the system's")
    }

    func testAKeyWithNoAnsiNameIsKeptFromTheAppInsideAChainAndPassedOtherwise() {
        let stage = Stage()
        XCTAssertFalse(stage.pressKeycode(10), "nothing is open: it is the app's")
        stage.lode("b")
        XCTAssertTrue(stage.pressKeycode(10), "a chain is open")
    }
}
