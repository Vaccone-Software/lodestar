@testable import lodestar
@testable import LodestarDraft
@testable import LodestarLanguage
@testable import LodestarText
import XCTest

final class DraftRunScenarioTests: XCTestCase {
    private func timed(_ text: String, _ start: Double, _ end: Double) -> Heard {
        Heard(text, words: [Heard.Word(text, start: start, end: end)])
    }

    private func speaking(_ ear: FakeEar) -> Stage {
        let stage = Stage()
        stage.draft.ear = ear
        stage.speech.held.append([Float](repeating: 0.01, count: 16000 * 8), rate: 16000)
        stage.draft.editingStyle = .standard
        stage.lode(".")
        return stage
    }

    private func settle(_ stage: Stage, _ ear: FakeEar, _ text: String, _ start: Double, _ end: Double) {
        let before = ear.answered
        stage.speech.settle(timed(text, start, end))
        stage.pump(until: { ear.answered > before })
        stage.settle(turns: 20)
    }

    func testWordsPastedBetweenTwoPhrasesStand() {
        let ear = FakeEar(answers: ["See the ticket", "See the ticket and tell Sam.", "And tell Sam."])
        let stage = speaking(ear)
        settle(stage, ear, "See the ticket", 0, 2)
        stage.pasteboard = ["ABC-123"]
        XCTAssertTrue(stage.commandPress("v"))
        settle(stage, ear, "and tell Sam.", 2.2, 4)
        XCTAssertTrue(stage.draft.buffer.text.contains("ABC-123"), stage.draft.buffer.text)
    }

    func testWordsCutBetweenTwoPhrasesStayCut() {
        let ear = FakeEar(answers: ["Keep this secret", "And go on."])
        let stage = speaking(ear)
        settle(stage, ear, "Keep this secret", 0, 2)
        stage.chord("left", [.maskShift, .maskAlternate])
        XCTAssertTrue(stage.commandPress("x"))
        XCTAssertFalse(stage.draft.buffer.text.contains("secret"))
        settle(stage, ear, "and go on.", 2.2, 4)
        XCTAssertFalse(stage.draft.buffer.text.contains("secret"), stage.draft.buffer.text)
        XCTAssertTrue(stage.draft.buffer.text.contains("Keep this"), stage.draft.buffer.text)
    }

    func testAnUndoneBetweenTwoPhrasesStaysUndone() {
        let ear = FakeEar(answers: ["The first part.", "The first part. The second part.", "The third part."])
        let stage = speaking(ear)
        settle(stage, ear, "The first part.", 0, 1.5)
        settle(stage, ear, "The second part.", 1.7, 3)
        XCTAssertTrue(stage.commandPress("z"))
        let undone = stage.draft.buffer.text
        XCTAssertFalse(undone.contains("second"), undone)
        settle(stage, ear, "The third part.", 3.2, 5)
        XCTAssertFalse(stage.draft.buffer.text.contains("second"), stage.draft.buffer.text)
        XCTAssertTrue(stage.draft.buffer.text.contains("first"), stage.draft.buffer.text)
    }

    func testWordsSpokenOverStayReplacedWhenTheNextPhraseArrives() {
        let ear = FakeEar(answers: ["Call Robert", "About the trip."])
        let stage = speaking(ear)
        settle(stage, ear, "Call Robert", 0, 2)
        stage.chord("left", [.maskShift, .maskAlternate])
        stage.speech.settle(timed("Alice", 2.2, 3))
        stage.settle(turns: 20)
        XCTAssertFalse(stage.draft.buffer.text.contains("Robert"))
        settle(stage, ear, "about the trip.", 3.2, 5)
        XCTAssertFalse(stage.draft.buffer.text.contains("Robert"), stage.draft.buffer.text)
        XCTAssertTrue(stage.draft.buffer.text.contains("Alice"), stage.draft.buffer.text)
    }

    func testAnAcceptedProofreadingFixStandsWhenTheNextPhraseArrives() {
        let ear = FakeEar(answers: ["Send the reprot", "And tell Sam."])
        let stage = speaking(ear)
        settle(stage, ear, "Send the reprot", 0, 2)
        XCTAssertTrue(stage.draft.editorReplace(NSRange(location: 9, length: 6), expected: "reprot", with: "report"))
        settle(stage, ear, "and tell Sam.", 2.2, 4)
        XCTAssertTrue(stage.draft.buffer.text.contains("the report"), stage.draft.buffer.text)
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

    func testCommandCAndCommandXOnAnEmptyDraftLeaveTheClipboardAlone() {
        let stage = Stage()
        stage.lode(".", shift: true)
        stage.pasteboard = ["kept"]
        for key in ["escape", "v"] {
            stage.press(key)
        }
        XCTAssertTrue(stage.commandPress("c"))
        XCTAssertTrue(stage.commandPress("x"))
        XCTAssertEqual(stage.pasteboard, ["kept"])
    }

    func testTheRecognizerIsDrainedBeforeALandingStopsWaitingForIt() {
        XCTAssertLessThan(AnalyzerSpeechSession.liveDrain, .seconds(Draft.Lifecycle.stopSeconds))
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

    func testALateFinalThatHeardTheLandedWordsDifferentlyReplacesThem() {
        for (ghost, final, wanted) in [
            ("and send it to", "And send it today to Sam.", "send it today to Sam."),
            ("ship on the twenty", "Ship on the 20th of March.", "the 20th of March."),
            ("call Ana tomorrow", "Call Anna tomorrow and ask about the lease.", "Anna tomorrow and ask about the lease."),
            ("the answer is yes", "The answer is no.", "answer is no."),
        ] {
            let text = landedEarly(ghost: ghost, then: [final])
            XCTAssertTrue(text.contains(wanted), text)
            XCTAssertFalse(text.contains("Ana ") || text.contains("yes"), text)
            XCTAssertEqual(text.lowercased().components(separatedBy: final.lowercased().prefix(8)).count, 2, text)
        }
    }

    private func landedEarlyBeforeTyping(ghost: String, then finals: [String]) -> String {
        let intent = GatedIntent(answers: [])
        let stage = Stage()
        stage.draft.intend = { await intent.rewrite($0) }
        stage.speech.settlesOnStop = false
        stage.lode(".")
        stage.speech.settle("Use the red one, actually no, the blue one.")
        stage.pump(until: { intent.asked.count == 1 })
        stage.speech.level(0.6)
        stage.press("o")
        stage.press("k")
        stage.speech.hear(ghost)
        stage.clock.advance(by: Draft.Reservation.anchorSeconds - 0.3)
        stage.press("return")
        XCTAssertTrue(stage.draft.isOpen, "still reading the first phrase")
        let seen = stage.draft.buffer.text
        XCTAssertTrue(seen.contains(ghost.suffix(7)) && seen.hasSuffix("ok"), seen)
        stage.clock.advance(by: 0.5)
        for final in finals {
            stage.speech.settle(final)
        }
        let text = stage.draft.buffer.text
        intent.release(0)
        intent.release(1)
        return text
    }

    func testALateFinalLandsBeforeWhatWasTypedWhileItWasSaid() {
        for finals in [["And send it today."], ["And send", "it today."], ["", "And send it today."], [""]] {
            let text = landedEarlyBeforeTyping(ghost: "and send it today", then: finals)
            XCTAssertEqual(text.lowercased().components(separatedBy: "send it today").count, 2, "\(finals): \(text)")
            XCTAssertTrue(text.hasSuffix("ok"), "typed after the words were said, so it stays after them, \(finals): \(text)")
            XCTAssertEqual(text.components(separatedBy: "ok").count, 2, "\(finals): \(text)")
        }
    }

    func testALateFinalThatWritesTheLandedWordsAsOneLandsOnce() {
        let text = landedEarly(ghost: "it went up ten percent", then: ["It went up 10%."])
        XCTAssertTrue(text.contains("up 10%"), text)
        XCTAssertFalse(text.contains("percent"), text)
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
        XCTAssertFalse(stage.pressKeycode(71), "Clear types nothing, so it is the app's")
        let before = stage.draft.buffer.text
        for code: CGKeyCode in [84, 65, 85] {
            XCTAssertTrue(stage.pressKeycode(code))
        }
        XCTAssertEqual(stage.draft.buffer.text, before + "2.3", "the keypad types")
        XCTAssertTrue(stage.pressKeycode(76, shift: true), "the keypad's Enter is Return")
        XCTAssertTrue(stage.draft.buffer.text.hasSuffix("\n"))
    }

    func testAKeyWithNoAnsiNameIsKeptFromTheAppInsideAChainAndPassedOtherwise() {
        let stage = Stage()
        XCTAssertFalse(stage.pressKeycode(10), "nothing is open: it is the app's")
        stage.lode("b")
        XCTAssertTrue(stage.pressKeycode(10), "a chain is open")
    }
}
