import XCTest
@testable import lodestar
@testable import LodestarCore

/// The draft, driven through the tap the way a hand drives it: `lode .`
/// opens it listening, keys land in it while the app underneath keeps
/// its cursor, `⏎` puts the text on the pasteboard and pastes it into
/// whatever is frontmost, and `esc esc` keeps it on the pasteboard.
final class DraftScenarioTests: XCTestCase {
    private func cmd(_ stage: Stage, _ key: String, shift: Bool = false) {
        _ = stage.press(key, shift: shift)
    }

    // MARK: - Learning from the hand

    /// A misheard name respelled by the hand is learned when the draft
    /// lands: the same sound, spelled right.
    func testARespelledNameIsLearned() {
        let stage = Stage()
        var learned: [String] = []
        stage.draft.learnWord = { learned.append($0) }
        stage.lode(".")
        stage.speech.settle("Ask about can Dora.")
        cmd(stage, "escape")
        cmd(stage, "b"); cmd(stage, "b")
        cmd(stage, "c"); cmd(stage, "2"); cmd(stage, "w")
        cmd(stage, "k", shift: true)
        for key in ["i", "n", "d", "o", "r", "a"] { cmd(stage, key) }
        XCTAssertEqual(stage.draft.buffer.text, "Ask about Kindora.")
        cmd(stage, "return")
        // Learned off the main thread, then written on it.
        stage.pump(until: { !learned.isEmpty }, turns: 400)
        XCTAssertEqual(learned, ["Kindora"])
    }

    /// A different word is a change of mind, and nothing is learned.
    func testAChangeOfMindIsNotLearned() {
        let stage = Stage()
        var learned: [String] = []
        stage.draft.learnWord = { learned.append($0) }
        stage.lode(".")
        stage.speech.settle("Meet on Monday.")
        cmd(stage, "escape")
        cmd(stage, "b")
        cmd(stage, "c"); cmd(stage, "w")
        cmd(stage, "t", shift: true)
        for key in ["u", "e", "s", "d", "a", "y"] { cmd(stage, key) }
        cmd(stage, "return")
        stage.settle(turns: 100)
        XCTAssertEqual(learned, [])
    }

    // MARK: - The fold

    /// Four lines from every door; `zo` opens the whole text and `zc`
    /// folds it, vim's own fold keys, as setters. Escape is a mode and
    /// nothing else, and the voice folds it again.
    func testZoOpensTheWholeTextAndZcFoldsIt() {
        let stage = Stage()
        stage.lode(".", shift: true)
        XCTAssertEqual(stage.draft.state["expanded"] as? Bool, false, "typing with the mic off: three lines")
        cmd(stage, "h"); cmd(stage, "i")
        cmd(stage, "escape")
        XCTAssertEqual(stage.draft.state["expanded"] as? Bool, false, "escape changes the mode, not the size")
        cmd(stage, "z"); cmd(stage, "o")
        XCTAssertEqual(stage.draft.state["expanded"] as? Bool, true)
        cmd(stage, "z"); cmd(stage, "o")
        XCTAssertEqual(stage.draft.state["expanded"] as? Bool, true, "a setter: pressed twice, still open")
        cmd(stage, "a")
        cmd(stage, "space"); cmd(stage, "x")
        XCTAssertEqual(stage.draft.state["expanded"] as? Bool, true, "typing keeps it open")
        cmd(stage, "escape")
        cmd(stage, "z"); cmd(stage, "c")
        XCTAssertEqual(stage.draft.state["expanded"] as? Bool, false)
        XCTAssertEqual(stage.draft.buffer.text, "hi x", "z o and z c are keys, never text")
    }

    func testTheVoiceFoldsAnOpenedDraft() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("first words")
        cmd(stage, "escape")
        cmd(stage, "z"); cmd(stage, "o")
        XCTAssertEqual(stage.draft.state["expanded"] as? Bool, true)
        cmd(stage, "i")
        stage.speech.hear("and more")
        XCTAssertEqual(stage.draft.state["expanded"] as? Bool, false, "words arriving: the eye is elsewhere")
    }

    func testSpeakDoorOpensListeningAndReturnPastesIntoTheFocusedApp() {
        let stage = Stage()
        stage.lode(".")
        XCTAssertTrue(stage.draft.isOpen)
        XCTAssertEqual(stage.draft.mode, .insert)
        XCTAssertEqual(stage.speech.listens, 1)

        stage.speech.hear("hello")
        XCTAssertEqual(stage.draft.buffer.ghost, "hello", "volatile words are the ghost")
        stage.speech.settle("Hello there,")
        XCTAssertEqual(stage.draft.buffer.text, "Hello there,")

        cmd(stage, "space"); cmd(stage, "b"); cmd(stage, "o"); cmd(stage, "b")
        XCTAssertEqual(stage.draft.buffer.text, "Hello there, bob", "typed characters land at the cursor")

        cmd(stage, "return")
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.pasteboard, ["Hello there, bob"])
        XCTAssertEqual(stage.posted.map(\.key), ["v"], "⌘V into the app that kept its cursor")
        XCTAssertEqual(stage.speech.stops, 1)
    }

    func testAStandingGhostSettlesAtReturn() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("First")
        stage.speech.hear("second")
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["First second."], "the last words are not lost to the paste")
    }

    func testCommandDeleteTakesTheWordsStillBeingHeardWithTheLine() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("Keep this.")
        stage.press("return", shift: true)
        stage.speech.settle("Drop this")
        stage.speech.hear("and these words")
        XCTAssertTrue(stage.commandPress("delete"))
        XCTAssertEqual(stage.draft.buffer.text, "Keep this.\n", "the line goes, the words in flight with it")
        XCTAssertEqual(stage.draft.buffer.ghost, "")
        stage.speech.settle("and these words")
        XCTAssertEqual(stage.draft.buffer.text, "Keep this.\n", "their final finds them edited and is dropped")
    }

    func testReturnNeverSendsAndShiftReturnIsANewline() {
        let stage = Stage()
        stage.lode(".")
        cmd(stage, "a")
        cmd(stage, "return", shift: true)
        cmd(stage, "b")
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["a\nb"])
        XCTAssertEqual(stage.posted.map(\.key), ["v"], "no enter is ever pressed in the app")
    }

    /// Paragraphs survive the whole round trip. The join rule that makes
    /// speech read as prose puts a space between a word and the next
    /// result — and it must put nothing at all after a break, or every
    /// paragraph would start indented by one space and every blank line
    /// would quietly fill in.
    func testABlankLineBetweenDictatedParagraphsSurvivesThePaste() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("First paragraph.")
        cmd(stage, "return", shift: true)
        cmd(stage, "return", shift: true)
        stage.speech.settle("Second paragraph.")
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["First paragraph.\n\nSecond paragraph."],
                       "the blank line is kept and no space is added on either side of it")
        XCTAssertEqual(stage.posted.map(\.key), ["v"])
    }

    /// And the second paragraph keeps its capital. The recognizer
    /// capitalizes the first word of every result as if it began a
    /// sentence; mid-sentence that is lowered, but after a break it is
    /// exactly right and must be left alone.
    func testSpeechAfterABreakKeepsItsCapital() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("Title")
        cmd(stage, "return", shift: true)
        stage.speech.settle("Body text here.")
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["Title\nBody text here."])
    }

    /// Without a break the same two results are one paragraph, joined by
    /// the single space the rule exists for.
    func testTwoResultsWithoutABreakAreOneParagraph() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("First paragraph.")
        stage.speech.settle("Second paragraph.")
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["First paragraph. Second paragraph."])
    }

    /// A field pulled in whole keeps the paragraphs it already had, so a
    /// draft opened on prose does not flatten it just by being opened.
    func testAPulledFieldKeepsItsParagraphs() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "One.\n\nTwo.",
                                            cursor: 10, token: "t")
        stage.lode(".", shift: true)
        XCTAssertEqual(stage.draft.buffer.text, "One.\n\nTwo.")
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["One.\n\nTwo."])
    }

    func testBackspaceTakesTheGrainOfTheLastInput() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("one two three")
        cmd(stage, "delete")
        XCTAssertEqual(stage.draft.buffer.text, "one two", "a word after speech")
        cmd(stage, "x")
        XCTAssertEqual(stage.draft.buffer.text, "one two x",
                       "a hand typing after speech means the next word, so the space is put in")
        cmd(stage, "delete")
        XCTAssertEqual(stage.draft.buffer.text, "one two ",
                       "a character after typing — the space it joined by stays, as a typed one would")
    }

    func testEscapeGoesToNormalModeAndSilencesTheMicThenEscapeKeepsTheDraft() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("keep this")
        cmd(stage, "escape")
        XCTAssertTrue(stage.draft.isOpen)
        XCTAssertEqual(stage.draft.mode, .normal)
        XCTAssertEqual(stage.speech.pauses, 1, "the mic writes only in insert mode")
        cmd(stage, "escape")
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.pasteboard, ["keep this"], "cancelled text survives on the pasteboard")
        XCTAssertTrue(stage.posted.isEmpty, "and nothing was pasted")
        XCTAssertEqual(stage.hud.owner, .flash)
    }

    func testAnEmptyDraftRecordsHowLoudTheMicrophoneWas() {
        // The two empties the record could not tell apart: a deaf device
        // delivering zeros, and a live one in a room nobody spoke into.
        let stage = Stage()
        stage.lode(".")
        stage.speech.level(0, db: -140)
        cmd(stage, "escape"); cmd(stage, "escape")
        XCTAssertEqual(stage.lastDraft?.action, "empty")
        XCTAssertEqual(stage.lastDraft?.peakDb, -140, "a deaf device, said as one")

        stage.lode(".")
        stage.speech.level(0, db: -61.4)
        stage.speech.level(0.2, db: -46.2)
        stage.speech.level(0, db: -58)
        cmd(stage, "escape"); cmd(stage, "escape")
        XCTAssertEqual(stage.lastDraft?.peakDb, -46, "the loudest moment of this draft, not the last")
    }

    // MARK: - The end line says which empty it was

    /// The `draft end=` line a draft writes as it closes, whole.
    private func endLine(_ stage: Stage, _ body: () -> Void) -> String {
        var lines: [String] = []
        let lock = NSLock()
        Log.listener = { line in
            guard line.contains(" draft end=") else { return }
            lock.lock(); lines.append(line); lock.unlock()
        }
        defer { Log.listener = nil }
        body()
        lock.lock(); defer { lock.unlock() }
        XCTAssertEqual(lines.count, 1, "one end line per draft: \(lines)")
        return lines.first ?? ""
    }

    private func field(_ name: String, in line: String) -> String? {
        // logfmt: name=value, the value quoted when it has a space.
        guard let range = line.range(of: " \(name)=") else { return nil }
        let rest = line[range.upperBound...]
        if rest.hasPrefix("\"") {
            return rest.dropFirst().prefix { $0 != "\"" }.description
        }
        return rest.prefix { !$0.isWhitespace }.description
    }

    /// An empty draft that heard sound and no words, on a Bluetooth
    /// headset: the line says how much sound, that no word came, that the
    /// mic was never paused, that nothing failed, and the kind of input.
    func testTheEndLineSaysHowMuchSoundAndNoWords() {
        let stage = Stage()
        stage.draft.classifyInput = { _ in "bluetooth" }
        let line = endLine(stage) {
            stage.lode(".")
            Stage.pump()
            stage.pump(until: { stage.draft.inputClassName != nil }, turns: 400)
            stage.speech.level(0.2, db: -46.2)
            for _ in 0..<4 {
                stage.clock.advance(by: 0.1)
                stage.speech.level(0.2, db: -46.2)
            }
            stage.clock.advance(by: 0.1)
            stage.speech.level(0, db: -60)
            // A long silence in the readings is a paused mic, not sound.
            stage.clock.advance(by: 5)
            stage.speech.level(0.2, db: -46.2)
            cmd(stage, "escape"); cmd(stage, "escape")
        }
        XCTAssertEqual(stage.lastDraft?.action, "empty")
        // The old fields, in their old order, first.
        XCTAssertTrue(line.contains(" draft end=empty words=0 typed=0 seconds="), line)
        let order = ["end", "words", "typed", "seconds", "peakDb", "voiceSeconds", "firstWord", "paused", "startFailure", "input"]
        let positions = order.compactMap { line.range(of: " \($0)=")?.lowerBound }
        XCTAssertEqual(positions.count, order.count, line)
        XCTAssertEqual(positions, positions.sorted(), "existing fields keep their places: \(line)")
        XCTAssertEqual(field("peakDb", in: line), "-46")
        // Four 0.1 s steps, then the 5 s gap counted as one level step.
        XCTAssertEqual(Double(field("voiceSeconds", in: line) ?? "") ?? -1, 0.4 + DraftController.levelStep, accuracy: 0.051,
                       "four 0.1 s steps and a gap that counts as one level step, to a tenth: \(line)")
        XCTAssertEqual(field("firstWord", in: line), "none")
        XCTAssertEqual(field("paused", in: line), "false")
        XCTAssertEqual(field("startFailure", in: line), "none")
        XCTAssertEqual(field("input", in: line), "bluetooth")
    }

    /// A mic that would not start, never heard anything, and was muted:
    /// each is said, and the last failure is the one the session said.
    func testTheEndLineSaysAMicThatNeverStartedAndWasMuted() {
        let stage = Stage()
        let line = endLine(stage) {
            stage.speech.slowToListen = true
            stage.lode(".")
            stage.speech.fail("the microphone could not start")
            stage.speech.fail("the microphone stopped")
            stage.lode(".", shift: true)
            cmd(stage, "escape"); cmd(stage, "escape")
        }
        XCTAssertEqual(field("startFailure", in: line), "the microphone stopped", line)
        XCTAssertEqual(field("voiceSeconds", in: line), "0.0")
        XCTAssertEqual(field("input", in: line), "none", "no input ever listened")
        XCTAssertEqual(field("firstWord", in: line), "none")
    }

    /// Seconds to the first word, and a muted mic, and never the words.
    func testTheEndLineSaysTheFirstWordAndAMutedMicButNotTheWords() {
        let stage = Stage()
        let line = endLine(stage) {
            stage.lode(".")
            stage.clock.advance(by: 1.5)
            stage.speech.hear("the launch code is hunter two")
            stage.speech.settle("The launch code is hunter two.")
            stage.lode(".", shift: true)
            stage.clock.advance(by: DraftController.pauseNote + 0.5)
            cmd(stage, "escape"); cmd(stage, "escape")
        }
        XCTAssertEqual(field("firstWord", in: line), "1.5", line)
        XCTAssertEqual(field("paused", in: line), "true", line)
        XCTAssertFalse(line.contains("hunter"), "what was said is never in the line: \(line)")
        XCTAssertFalse(line.contains("launch"), line)
    }

    /// A wedge is the failure the line names.
    func testTheEndLineSaysAWedge() {
        let stage = Stage()
        let line = endLine(stage) {
            stage.speech.slowToListen = true
            stage.lode(".")
            stage.speech.wedge()
            cmd(stage, "escape"); cmd(stage, "escape")
        }
        XCTAssertEqual(field("startFailure", in: line), "the audio system is not answering", line)
    }

    func testADraftWithNoAudioRecordsNoLevel() {
        // Nothing flowed: a different fact from a deaf device, and the
        // previous draft's level must not leak into this one.
        let stage = Stage()
        stage.lode(".")
        stage.speech.level(0.5, db: -32)
        cmd(stage, "escape"); cmd(stage, "escape")
        stage.lode(".")
        cmd(stage, "escape"); cmd(stage, "escape")
        XCTAssertEqual(stage.lastDraft?.action, "empty")
        XCTAssertNil(stage.lastDraft?.peakDb)
    }

    func testEditDoorOpensInsertAndSilentWithTheFieldPulledIn() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "fix me")
        stage.lode(".", shift: true)
        XCTAssertEqual(stage.draft.mode, .insert, "both doors open typing; vim is one esc away")
        XCTAssertEqual(stage.speech.listens, 0, "and the edit door never asks for the mic")
        XCTAssertEqual(stage.draft.buffer.text, "fix me")
        XCTAssertEqual(stage.draft.buffer.cursor, 6, "at the end, ready to continue")
        cmd(stage, "space"); cmd(stage, "n"); cmd(stage, "o"); cmd(stage, "w")
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["fix me now"])
        XCTAssertEqual(stage.posted.map(\.key), ["v"], "the whole field was selected over AX, then replaced")
    }

    func testASelectionIsReplacedOnlyWhileTheOriginIsStillFrontmost() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: "old", value: nil)
        stage.lode(".")
        XCTAssertEqual(stage.draft.buffer.text, "old")
        stage.speech.settle("new")
        // The user switched apps before ⏎: a paste there, not a replacement.
        stage.actions.focused = (pid: 2, name: "Slack")
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["old new."])
        XCTAssertEqual(stage.posted.map(\.key), ["v"])
        XCTAssertEqual(stage.lastDraft?.app, "slack")
        XCTAssertEqual(stage.lastDraft?.row, "paste")
    }

    func testTheDestinationIsLiveAndNoFocusMeansTheClipboard() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("anywhere")
        stage.actions.focused = nil
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["anywhere."])
        XCTAssertTrue(stage.posted.isEmpty, "nothing to paste into")
        XCTAssertEqual(stage.hud.owner, .flash)
        XCTAssertEqual(stage.lastDraft?.action, "copied")
    }

    func testDoorKeysInsideSetPostureRatherThanReopening() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("said")
        stage.lode(".", shift: true)
        XCTAssertTrue(stage.draft.isOpen)
        XCTAssertEqual(stage.draft.mode, .insert, "the silent posture keeps the mode")
        XCTAssertEqual(stage.draft.buffer.text, "said", "the text survives a posture change")
        XCTAssertEqual(stage.speech.pauses, 1)
        stage.lode(".")
        XCTAssertEqual(stage.speech.resumes, 1)
        XCTAssertEqual(stage.speech.listens, 1, "one session, not a new one per posture")
    }

    func testASummonMidDraftKeepsItUpAndMovesTheDestination() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("for slack")
        stage.lode("s")
        XCTAssertEqual(stage.actions.summoned.map(\.target), [.app("Slack")])
        XCTAssertTrue(stage.draft.isOpen, "a summon is not a bar; the draft rides along")
        stage.actions.focused = (pid: 2, name: "Slack")
        cmd(stage, "return")
        XCTAssertEqual(stage.lastDraft?.app, "slack")
        XCTAssertEqual(stage.pasteboard, ["for slack."])
    }

    func testAnotherBarBorrowsTheKeysAndTheDraftWaits() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("interrupted")
        stage.lode("space")
        XCTAssertTrue(stage.searcher.isVisible)
        XCTAssertTrue(stage.draft.isOpen, "exactly two exits; a bar is not one of them")
        XCTAssertFalse(stage.press("s"), "the letter is the launcher's while it stands")
        stage.searcher.hide()
        cmd(stage, "x")
        XCTAssertEqual(stage.draft.buffer.text, "interrupted x", "keys come back to the draft")
        XCTAssertTrue(stage.pasteboard.isEmpty, "nothing was written by a bar opening")
    }

    func testAChainReleasedOverTheDraftEndsAndTheDraftTakesTheKey() {
        let stage = Stage()
        stage.lode(".")
        stage.lode("b") // a branch: x and g under it
        XCTAssertFalse(stage.engine.isQuiet)
        cmd(stage, "h"); cmd(stage, "i")
        XCTAssertEqual(stage.draft.buffer.text, "hi", "unheld letters over a draft are text, not chain letters")
        XCTAssertTrue(stage.actions.summoned.isEmpty)
    }

    func testAMutedMicsLateFinalLeavesTheCursorWhereTheHandIs() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.hear("hello world")
        stage.lode(".", shift: true)
        cmd(stage, "space"); cmd(stage, "m"); cmd(stage, "o"); cmd(stage, "r"); cmd(stage, "e")
        XCTAssertEqual(stage.draft.buffer.text, "hello world more")
        stage.speech.settle("Hello world!")
        XCTAssertEqual(stage.draft.buffer.text, "Hello world! more")
        cmd(stage, ".")
        XCTAssertEqual(stage.draft.buffer.text, "Hello world! more.", "typing continues at the end, not inside the spoken words")
    }

    func testCommandChordsPassThroughExceptTheOnesThatEdit() {
        let stage = Stage()
        stage.lode(".")
        cmd(stage, "a"); cmd(stage, "b")
        XCTAssertFalse(stage.commandPress("tab"), "⌘⇥ reaches the system: it is how the destination changes")
        XCTAssertTrue(stage.commandPress("delete"), "⌘⌫ edits the draft, not the app underneath")
        XCTAssertEqual(stage.draft.buffer.text, "")
        XCTAssertTrue(stage.draft.isOpen)
    }

    func testAnEmptyDraftLeavesNoTrace() {
        let stage = Stage()
        stage.lode(".")
        cmd(stage, "return")
        XCTAssertTrue(stage.pasteboard.isEmpty)
        XCTAssertTrue(stage.posted.isEmpty)
        XCTAssertEqual(stage.lastDraft?.action, "empty")
    }

    func testYourWordsComeBackBySound() {
        let stage = Stage()
        stage.draft.words = ["Ghostty", "Lodestar", "Supabase"]
        stage.lode(".")
        stage.speech.settle("open ghostie and load star, then the super base migration")
        XCTAssertEqual(stage.draft.buffer.text, "open Ghostty and Lodestar, then the Supabase migration")
    }

    /// The words the matcher put back are reported as they were said, so
    /// the app can tell the models those first.
    func testTheWordsPutBackAreReported() {
        let stage = Stage()
        stage.draft.words = ["Ghostty", "Lodestar", "Supabase"]
        var used: [[String]] = []
        stage.draft.onNamesUsed = { used.append($0) }
        stage.lode(".")
        stage.speech.settle("open ghostie and load star, then the super base migration")
        XCTAssertEqual(used, [["Ghostty", "Lodestar", "Supabase"]])
        stage.speech.settle("nothing to put back here.")
        XCTAssertEqual(used.count, 1, "a result with none of them reports nothing")
    }

    func testAPauseNeverWritesAnEllipsisOrBreaksASentence() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle(Heard("Look at the function and the...",
                                  words: [Heard.Word("Look at the function and the...", start: 0, end: 2)]))
        stage.speech.settle(Heard("Test that covers it.", words: [Heard.Word("Test that covers it.", start: 4, end: 5)]))
        XCTAssertEqual(stage.draft.buffer.text, "Look at the function and the test that covers it.")
        stage.speech.settle(Heard("I was going to say...", words: [Heard.Word("I was going to say...", start: 6, end: 7)]))
        stage.speech.settle(Heard("Ship it.", words: [Heard.Word("Ship it.", start: 9, end: 10)]))
        XCTAssertEqual(stage.draft.buffer.text,
                       "Look at the function and the test that covers it. I was going to say. Ship it.")
    }

    func testTypingMidSentenceLeavesNoEllipsis() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.hear("Rename the")
        stage.press("escape")       // the hand takes over: the ghost is text now
        stage.press("a")
        for key in ["space", "x"] { stage.press(key) }
        stage.speech.settle(Heard("Rename the...", words: [Heard.Word("Rename the...", start: 0, end: 1)]))
        XCTAssertFalse(stage.draft.buffer.text.contains("…"))
        XCTAssertFalse(stage.draft.buffer.text.contains("..."), stage.draft.buffer.text)
    }

    func testACorrectionTakesBackTheWordsItCorrects() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle(Heard("Schedule the review for Monday.", words: [Heard.Word("Schedule the review for Monday.", start: 0, end: 2)]))
        stage.speech.settle(Heard("No wait, I mean Tuesday.", words: [Heard.Word("No wait, I mean Tuesday.", start: 3, end: 4)]))
        XCTAssertEqual(stage.draft.buffer.text, "Schedule the review for Tuesday.")
    }

    func testTheRecordCountsAndNeverTheText() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.hear("h")
        stage.speech.settle("hello world")
        cmd(stage, "x")
        cmd(stage, "delete")
        cmd(stage, "escape")
        cmd(stage, "i")
        stage.clock.advance(by: 3)
        cmd(stage, "return")
        let event = stage.lastDraft
        XCTAssertEqual(event?.kind, .draft)
        XCTAssertEqual(event?.source, "speak")
        XCTAssertEqual(event?.action, "pasted")
        XCTAssertEqual(event?.words, 2)
        XCTAssertEqual(event?.typed, 1)
        XCTAssertEqual(event?.backspaces, 1)
        XCTAssertEqual(event?.switches, 2)
        XCTAssertEqual(event?.seconds ?? 0, 3, accuracy: 0.01)
        XCTAssertNotNil(event?.firstWord)
        XCTAssertNotNil(event?.openToFirstKey)
        let line = SealedFixture.text(of: stage.eventsFile)
        XCTAssertFalse(line.contains("hello"), "the text is never written down")
    }

    // MARK: - The editor, through the tap

    func testEditDoorVimDeleteWordAndPutBack() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "one two three")
        stage.lode(".", shift: true)
        cmd(stage, "escape")
        XCTAssertEqual(stage.draft.vim.mode, .normal)
        cmd(stage, "g"); cmd(stage, "g")
        cmd(stage, "d"); cmd(stage, "w")
        XCTAssertEqual(stage.draft.buffer.text, "two three")
        cmd(stage, ".")
        XCTAssertEqual(stage.draft.buffer.text, "three")
        cmd(stage, "u")
        XCTAssertEqual(stage.draft.buffer.text, "two three")
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["two three"])
        XCTAssertEqual(stage.posted.map(\.key), ["v"])
    }

    func testYankWritesThePasteboardAndDeleteDoesNot() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "alpha beta")
        stage.lode(".", shift: true)
        cmd(stage, "escape"); cmd(stage, "g"); cmd(stage, "g")
        cmd(stage, "d"); cmd(stage, "w")
        XCTAssertTrue(stage.pasteboard.isEmpty, "a delete stays inside the editor")
        cmd(stage, "y"); cmd(stage, "i"); cmd(stage, "w")
        XCTAssertEqual(stage.pasteboard, ["beta"])
        XCTAssertEqual(stage.hud.owner, .flash)
    }

    func testVisualSelectionShowsAndChangeEntersInsertWithTheMicWanted() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("fix the middle word here")
        cmd(stage, "escape")
        XCTAssertEqual(stage.speech.pauses, 1)
        cmd(stage, "0"); cmd(stage, "w"); cmd(stage, "w")
        cmd(stage, "v"); cmd(stage, "e")
        XCTAssertEqual(stage.draft.vim.mode, .visual(line: false))
        XCTAssertEqual(stage.draft.vim.selection(in: stage.draft.buffer), 8..<14)
        XCTAssertEqual(stage.speech.resumes, 1,
                       "a selection wakes the microphone: speaking over one replaces it")
        cmd(stage, "c")
        XCTAssertEqual(stage.draft.mode, .insert)
        XCTAssertEqual(stage.speech.resumes, 2, "and insert mode keeps it awake")
        cmd(stage, "n"); cmd(stage, "e"); cmd(stage, "w")
        cmd(stage, "escape")
        XCTAssertEqual(stage.draft.buffer.text, "fix the new word here")
        XCTAssertEqual(stage.speech.pauses, 2)
    }

    func testEscapeClearsAPendingOperatorBeforeItCloses() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "text")
        stage.lode(".", shift: true)
        cmd(stage, "escape")
        cmd(stage, "d")
        cmd(stage, "escape")
        XCTAssertTrue(stage.draft.isOpen, "the first escape only dropped the operator")
        cmd(stage, "escape")
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.pasteboard, ["text"])
    }

    func testPutInNormalModeReadsThePasteboard() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "ab")
        stage.pasteboard = ["Z"]
        stage.lode(".", shift: true)
        cmd(stage, "escape"); cmd(stage, "0")
        cmd(stage, "p")
        XCTAssertEqual(stage.draft.buffer.text, "aZb")
    }

    // MARK: - The review's findings, pinned

    func testClosingWhileTheRecognizerIsStillPreparingStopsTheSession() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        XCTAssertEqual(stage.speech.listens, 1)
        cmd(stage, "escape"); cmd(stage, "escape")
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.speech.stops, 1, "a session asked for is a session stopped, whatever it reached")
        stage.speech.ready()
        XCTAssertFalse(stage.draft.isOpen, "a late listening state changes nothing")
    }

    func testKeysAreSwallowedWhileTheLastWordsSettle() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("send this")
        cmd(stage, "return")
        XCTAssertTrue(stage.draft.isOpen, "closing, not closed")
        XCTAssertTrue(stage.pressRepeat("return"), "a held ⏎ never reaches the app ahead of the paste")
        XCTAssertTrue(stage.posted.isEmpty, "and its repeats are not a second ⏎")
        XCTAssertTrue(stage.press("a"), "any other key is swallowed too")
        XCTAssertTrue(stage.posted.isEmpty)
        XCTAssertEqual(stage.draft.buffer.text, "send this")
        stage.speech.finish()
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.posted.map(\.key), ["v"])
    }

    func testAPreviousSessionsWordsNeverLandInANewDraft() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("first draft")
        cmd(stage, "escape"); cmd(stage, "escape")
        XCTAssertFalse(stage.draft.isOpen)
        stage.lode(".")
        XCTAssertTrue(stage.draft.isOpen)
        stage.speech.settleFromPreviousSession("late words from before")
        XCTAssertEqual(stage.draft.buffer.text, "", "the old session's final carries an old number")
        stage.speech.finish()
    }

    func testEscapeSettlesTheGhostAsSeenAndTheFinalReplacesItInPlace() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("keep")
        stage.speech.hear("these words")
        cmd(stage, "escape")
        XCTAssertEqual(stage.draft.mode, .normal)
        XCTAssertEqual(stage.draft.buffer.ghost, "", "no ghost survives into normal mode")
        XCTAssertEqual(stage.draft.buffer.text, "keep these words", "what was seen is text now")
        stage.speech.settle("these words.")
        XCTAssertEqual(stage.draft.buffer.text, "keep these words.", "the final replaced the provisional text in place")
    }

    func testDeletingTheLineUnderAProvisionalGhostDropsTheLateFinal() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("first line")
        cmd(stage, "return", shift: true)
        stage.speech.hear("second line")
        cmd(stage, "escape")
        XCTAssertEqual(stage.draft.buffer.text, "first line\nsecond line")
        cmd(stage, "d"); cmd(stage, "d")
        XCTAssertEqual(stage.draft.buffer.text, "first line", "dd took the line the ghost had become")
        stage.speech.settle("second line")
        XCTAssertEqual(stage.draft.buffer.text, "first line", "a final for text that is gone writes nothing")
        XCTAssertEqual(stage.draft.buffer.ghost, "")
    }

    func testTheDoorsMuteAndUnmuteTheMic() {
        let stage = Stage()
        stage.lode(".")
        stage.lode(".", shift: true)
        XCTAssertEqual(stage.speech.pauses, 1)
        stage.speech.hear("ignored")
        XCTAssertEqual(stage.draft.buffer.ghost, "", "a muted mic writes nothing")
        stage.lode(".")
        XCTAssertEqual(stage.speech.resumes, 1)
        XCTAssertEqual(stage.draft.mode, .insert)
        stage.speech.settle("heard")
        XCTAssertEqual(stage.draft.buffer.text, "heard")
    }

    func testChoosingAnInputWritesTheConfigAndRestartsTheSession() {
        let stage = Stage()
        stage.lode(".")
        XCTAssertEqual(stage.speech.lastInput, nil, "system default until chosen")
        stage.draft.selectInput("Other Microphone")
        XCTAssertEqual(stage.chosenInputs, ["Other Microphone"])
        XCTAssertEqual(stage.speech.stops, 1)
        XCTAssertEqual(stage.speech.listens, 2)
        XCTAssertEqual(stage.speech.lastInput, "Other Microphone")
        stage.draft.selectInput(nil)
        XCTAssertEqual(stage.chosenInputs, ["Other Microphone", nil])
        XCTAssertEqual(stage.speech.lastInput, nil)
    }

    /// The old session's last words are still settling when an input is
    /// chosen: the new session starts only once the stop has delivered
    /// them, so they land in this draft rather than being dropped as a
    /// previous session's.
    func testChoosingAnInputKeepsTheWordsTheOldSessionStillOwed() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("first part")
        stage.speech.finalsOnStop = [Heard("and the rest")]
        stage.draft.selectInput("Other Microphone")
        XCTAssertEqual(stage.speech.listens, 1, "the new session waits for the old one's stop")
        stage.speech.finish()
        XCTAssertTrue(stage.draft.buffer.text.contains("the rest"),
                      "the words the old session owed land: \(stage.draft.buffer.text)")
        XCTAssertEqual(stage.speech.listens, 2)
        XCTAssertEqual(stage.speech.lastInput, "Other Microphone")
    }

    func testDotRepeatHearsEveryCharacterAWordDeleteRemoved() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "foo bar baz")
        stage.lode(".", shift: true)
        cmd(stage, "escape"); cmd(stage, "g"); cmd(stage, "g")
        cmd(stage, "c"); cmd(stage, "w")
        cmd(stage, "h"); cmd(stage, "e"); cmd(stage, "l"); cmd(stage, "l"); cmd(stage, "o")
        _ = stage.optionPress("delete")
        XCTAssertEqual(stage.draft.buffer.text, " bar baz")
        cmd(stage, "escape")
        cmd(stage, "w"); cmd(stage, ".")
        XCTAssertEqual(stage.draft.buffer.text, "  baz", "the repeat deletes a word and types nothing, as the hand did")
    }

    func testTheRegisterLineKnowsTheInput() {
        let stage = Stage()
        stage.lode(".")
        XCTAssertEqual(stage.draft.inputName, "Stage Microphone")
        stage.speech.level(0.8)
        XCTAssertTrue(stage.draft.isOpen)
    }

    // MARK: - The second review's findings, pinned

    func testTheWindowChooserOverTheDraftOwnsTheKeys() {
        let stage = Stage()
        stage.lode(".")
        // ⇧⇥ since the tabs door took the plain key.
        stage.lode("tab", shift: true)
        XCTAssertTrue(stage.searcher.isVisible, "the chooser opened")
        XCTAssertTrue(stage.draft.isOpen, "the draft waits underneath")
        XCTAssertFalse(stage.press("s"), "the letter goes to the chooser, not the draft")
        XCTAssertEqual(stage.draft.buffer.text, "")
    }

    func testASecondSpeakDoorDuringPrepareStartsNoSecondSession() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        stage.lode(".")
        XCTAssertEqual(stage.speech.listens, 1)
        stage.speech.ready()
        cmd(stage, "escape"); cmd(stage, "escape")
        XCTAssertEqual(stage.speech.openSessions, 0)
    }

    func testWholeFieldReplaceOnlyLandsInTheFieldItCameFrom() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "composer text", cursor: 0, token: "composer")
        stage.lode(".", shift: true)
        cmd(stage, "escape")
        // The user clicked into another field of the same app before ⏎.
        stage.field = DraftController.Field(selection: nil, value: "search", cursor: 0, token: "search")
        cmd(stage, "return")
        XCTAssertEqual(stage.posted.map(\.key), ["v"], "a paste there, no select-all")
        XCTAssertEqual(stage.lastDraft?.row, "paste")
    }

    func testTheDoorKeysAutorepeatIsNotTyping() {
        let stage = Stage()
        stage.lode(".")
        XCTAssertTrue(stage.pressRepeat("."), "swallowed, not passed to the app")
        XCTAssertEqual(stage.draft.buffer.text, "", "no periods typed by a finger that lifted late")
        stage.clock.advance(by: 1)
        stage.pressRepeat("x")
        XCTAssertEqual(stage.draft.buffer.text, "x", "a held key later on is typing")
    }

    func testTheClipboardStripOverTheDraftFeedsIt() {
        let stage = Stage()
        stage.lode(".")
        cmd(stage, "a")
        _ = stage.press("v") // no strip: nothing copied yet on the stage, so the toggle flashes
        XCTAssertTrue(stage.draft.isOpen, "the strip's door never closes the draft")
    }

    func testALateFinalAfterEscapeAndInsertReplacesTheProvisionalTextOnce() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.hear("hello world")
        cmd(stage, "escape")
        XCTAssertEqual(stage.draft.buffer.text, "hello world")
        cmd(stage, "a", shift: true)
        XCTAssertEqual(stage.draft.mode, .insert)
        stage.speech.settle("hello world")
        XCTAssertEqual(stage.draft.buffer.text, "hello world", "replaced in place, never appended twice")
    }

    func testCommandVInNormalModeGoesThroughTheEditor() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "ab", cursor: 0)
        stage.pasteboard = ["Z"]
        stage.lode(".", shift: true)
        cmd(stage, "escape")
        XCTAssertTrue(stage.commandPress("v"))
        XCTAssertEqual(stage.draft.buffer.text, "aZb")
        cmd(stage, "u")
        XCTAssertEqual(stage.draft.buffer.text, "ab", "one undo step")
    }

    // MARK: - The overnight pass

    func testMutingTheMicKeepsTheWordsItShowed() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("keep")
        stage.speech.hear("these too")
        stage.lode(".", shift: true)
        XCTAssertEqual(stage.draft.buffer.text, "keep these too", "what was shown is text, not lost")
        XCTAssertEqual(stage.draft.buffer.ghost, "")
        XCTAssertEqual(stage.draft.mode, .insert, "muting does not change the mode")
    }

    func testCommitWaitsForAStillVolatileLastSegment() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("first sentence.")
        stage.speech.hear("second one")
        cmd(stage, "return")
        XCTAssertTrue(stage.draft.isOpen, "closing, waiting for the ghost to settle")
        XCTAssertTrue(stage.posted.isEmpty)
        stage.speech.finish()
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.pasteboard.last, "first sentence. second one.")
        XCTAssertEqual(stage.posted.map(\.key), ["v"])
    }

    func testCommandZUndoesInNormalMode() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "one two", cursor: 0)
        stage.lode(".", shift: true)
        cmd(stage, "escape")
        cmd(stage, "d"); cmd(stage, "w")
        XCTAssertEqual(stage.draft.buffer.text, "two")
        XCTAssertTrue(stage.commandPress("z"))
        XCTAssertEqual(stage.draft.buffer.text, "one two")
    }

    func testCommandASelectsEverythingInNormalMode() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "a\nb\nc", cursor: 0)
        stage.lode(".", shift: true)
        cmd(stage, "escape")
        XCTAssertTrue(stage.commandPress("a"))
        XCTAssertEqual(stage.draft.vim.mode, .visual(line: true))
        XCTAssertEqual(stage.draft.vim.selection(in: stage.draft.buffer), 0..<5)
        cmd(stage, "d")
        XCTAssertEqual(stage.draft.buffer.text, "")
    }

    func testControlChordsInInsertMode() {
        let stage = Stage()
        stage.lode(".")
        cmd(stage, "a"); cmd(stage, "b"); cmd(stage, "space"); cmd(stage, "c"); cmd(stage, "d")
        XCTAssertTrue(stage.controlPress("w"))
        XCTAssertEqual(stage.draft.buffer.text, "ab ")
        XCTAssertTrue(stage.controlPress("a"))
        XCTAssertEqual(stage.draft.buffer.cursor, 0)
        XCTAssertTrue(stage.controlPress("k"))
        XCTAssertEqual(stage.draft.buffer.text, "")
    }

    func testSpokenCapitalIsLoweredAfterTypedText() {
        let stage = Stage()
        stage.lode(".")
        cmd(stage, "h"); cmd(stage, "i"); cmd(stage, "space")
        stage.speech.settle("There you are.")
        XCTAssertEqual(stage.draft.buffer.text, "hi there you are.")
        stage.speech.settle("Good.")
        XCTAssertEqual(stage.draft.buffer.text, "hi there you are. Good.")
    }

    func testTheDraftVerbsDriveTheSamePaths() {
        let stage = Stage()
        stage.draft.open(door: .speak)
        XCTAssertTrue(stage.draft.isOpen)
        XCTAssertEqual(stage.draft.state["mode"] as? String, "insert")
        _ = stage.draft.handleKey("h", shift: false, command: false, option: false, control: false)
        XCTAssertEqual(stage.draft.state["text"] as? String, "h")
        XCTAssertFalse(stage.draft.feedAudio(path: "/nowhere.aiff"), "the stage's recognizer takes no files")
        stage.draft.cancel(reason: "control")
        XCTAssertEqual(stage.draft.state["open"] as? Bool, false)
        XCTAssertEqual(stage.pasteboard, ["h"])
    }
    /// Dictate, type, dictate: words still a ghost when the hand starts
    /// typing are reserved where they stand, the typed characters land
    /// after them, and the final that arrives later revises the reserved
    /// words in place — the order is the order it happened.
    func testTypingWhileWordsAreStillGhostKeepsTheOrder() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.hear("ship as")
        XCTAssertEqual(stage.draft.buffer.ghost, "ship as")
        cmd(stage, "space"); cmd(stage, "n"); cmd(stage, "o"); cmd(stage, "w")
        XCTAssertEqual(stage.draft.buffer.text, "ship as now",
                       "the ghost became reserved text and the typing landed after it")
        stage.speech.hear("ship it as")
        XCTAssertEqual(stage.draft.buffer.ghost, "",
                       "a cumulative volatile never doubles the reserved words")
        stage.speech.settle("Ship it as")
        XCTAssertEqual(stage.draft.buffer.text, "Ship it as now",
                       "the final revised the reserved words in place, not at the cursor")
        stage.speech.hear("please")
        stage.speech.settle("please")
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["Ship it as now please."],
                       "a second utterance lands after the typing, in spoken order")
    }
    /// v0.26.7 crashed on every `j`: the layout seam read the
    /// controller's buffer while the editor held it inout, and Swift's
    /// exclusivity check aborted the process. This walks the real path —
    /// controller, editor, panel layout — so that class of crash kills
    /// the test run instead of the app.
    func testVisualJAndKThroughTheRealPanel() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("one two three")
        cmd(stage, "return", shift: true)
        stage.speech.settle("four five")
        cmd(stage, "escape")
        _ = stage.press("k")
        XCTAssertLessThan(stage.draft.buffer.cursor, 14, "k walks up to the first rendered line")
        _ = stage.press("j")
        XCTAssertGreaterThan(stage.draft.buffer.cursor, 13, "j walks back down")
        XCTAssertTrue(stage.draft.isOpen)
    }
    /// The stash trails the draft by half a second and a clean close
    /// clears it, so anything found at boot is a crash's leavings.
    func testTheStashFollowsTheDraftAndClearsAtClose() {
        let stage = Stage()
        var stashed: [String?] = []
        stage.draft.stash = { stashed.append($0) }
        stage.lode(".")
        stage.speech.settle("keep me safe")
        stage.clock.advance(by: 0.6)
        XCTAssertEqual(stashed.last ?? nil, "keep me safe")
        stage.speech.hear("and the ghost")
        stage.clock.advance(by: 0.6)
        XCTAssertEqual(stashed.last ?? nil, "keep me safe and the ghost",
                       "words still volatile are worth recovering too")
        cmd(stage, "return")
        XCTAssertEqual(stashed.last ?? nil, nil, "a clean close leaves nothing to recover")
    }

    /// Continuous words never paused long enough for the old debounce, so a
    /// draft that died mid-sentence had stashed nothing. The stash now runs
    /// at most half a second behind, however long the words keep coming.
    func testTheStashKeepsUpWithWordsThatNeverPause() {
        let stage = Stage()
        var stashed: [String?] = []
        stage.draft.stash = { stashed.append($0) }
        stage.lode(".")
        for word in ["one", "two", "three", "four", "five", "six"] {
            stage.speech.settle(word)
            stage.clock.advance(by: 0.3)
        }
        // 1.8 s of words 0.3 s apart: a debounce wrote nothing until now.
        XCTAssertGreaterThanOrEqual(stashed.compactMap { $0 }.count, 3,
                                    "written while the words were still coming")
        stage.clock.advance(by: 0.6)
        XCTAssertEqual(stashed.last ?? nil, "one two three four five six",
                       "the write reads the draft as it is when it runs")
    }

    /// A stop the recognizer never completes used to leave the draft
    /// closing forever, swallowing every key on the machine. The backstop
    /// lands what the draft has, ghost included, and the late completion
    /// lands nothing twice.
    func testCommitLandsByBackstopWhenTheRecognizerNeverStops() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("send this")
        stage.speech.hear("and this")
        cmd(stage, "return")
        XCTAssertTrue(stage.draft.isOpen, "closing, waiting on a stop that never completes")
        XCTAssertTrue(stage.press("return"), "swallowed meanwhile")
        stage.clock.advance(by: DraftController.landBackstopSeconds)
        XCTAssertFalse(stage.draft.isOpen, "the backstop lands what it has")
        XCTAssertEqual(stage.pasteboard.last, "send this and this.", "the ghost landed as seen")
        XCTAssertEqual(stage.posted.map(\.key), ["v"])
        XCTAssertFalse(stage.press("x"), "keys reach the app again")
        stage.speech.finish()
        XCTAssertEqual(stage.posted.map(\.key), ["v"], "the late completion lands nothing twice")
        XCTAssertEqual(stage.speech.openSessions, 0)
    }

    /// A pasteboard past the pull cap is refused at both doors into the
    /// buffer: the panel lays the whole text out on every key, and a
    /// document's worth would stall each one.
    func testAPasteboardPastTheCapIsRefused() {
        let stage = Stage()
        stage.pasteboard = [String(repeating: "x", count: DraftController.pullCap + 1)]
        stage.lode(".", shift: true)
        XCTAssertTrue(stage.commandPress("v"), "swallowed, not passed to the app")
        XCTAssertEqual(stage.draft.buffer.text, "", "insert-mode ⌘V refuses a document")
        cmd(stage, "escape")
        cmd(stage, "p")
        XCTAssertEqual(stage.draft.buffer.text, "", "so does the editor's p")
        stage.pasteboard = ["fits"]
        cmd(stage, "p")
        XCTAssertEqual(stage.draft.buffer.text, "fits", "and a clip that fits still lands")
        XCTAssertTrue(stage.draft.isOpen)
    }

    /// Insert mode speaks the macOS dialect, and every field answers ⌘Z:
    /// the insert run so far comes back, in insert mode, mic untouched.
    func testCommandZInInsertModeUndoesTheInsertRun() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "one", cursor: 3)
        stage.lode(".", shift: true)
        cmd(stage, "space"); cmd(stage, "t"); cmd(stage, "w"); cmd(stage, "o")
        XCTAssertEqual(stage.draft.buffer.text, "one two")
        XCTAssertTrue(stage.commandPress("z"), "swallowed, not passed to the app")
        XCTAssertEqual(stage.draft.buffer.text, "one", "the insert run is undone")
        XCTAssertEqual(stage.draft.mode, .insert, "and the mode stays")
        cmd(stage, "x")
        XCTAssertEqual(stage.draft.buffer.text.hasSuffix("x"), true, "typing continues in insert mode")
    }

    func testCommandAInInsertModeSelectsTheWholeBuffer() {
        let stage = Stage()
        stage.field = DraftController.Field(selection: nil, value: "one two", cursor: 3)
        stage.lode(".", shift: true)
        XCTAssertTrue(stage.commandPress("a"))
        XCTAssertEqual(stage.draft.mode, .normal, "the selection lives in the editor")
        XCTAssertEqual(stage.draft.vim.selection(in: stage.draft.buffer), 0..<7)
        cmd(stage, "d")
        XCTAssertEqual(stage.draft.buffer.text, "", "and the editor's verbs act on it")
    }

    /// A session that never reports listening is stopped and named, so
    /// the register line cannot say "opening the microphone" forever, and
    /// the draft starts a fresh session on its own.
    func testASilentSessionIsNamedAndTheDraftRetries() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        XCTAssertEqual(stage.speech.listens, 1)
        stage.clock.advance(by: DraftController.landBackstopSeconds)
        XCTAssertEqual(stage.speech.stops, 0, "the watchdog's leash is longer than the landing's")
        stage.clock.advance(by: DraftController.listenWatchdogSeconds - DraftController.landBackstopSeconds)
        XCTAssertEqual(stage.speech.stops, 1, "the silent session is stopped")
        XCTAssertTrue(stage.draft.isOpen, "the draft stays, typing still works")
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, false)
        XCTAssertEqual(stage.draft.state["retrying"] as? Bool, true)
        stage.clock.advance(by: DraftController.retrySeconds[0])
        XCTAssertEqual(stage.speech.listens, 2, "a fresh session, with no hand")
        stage.speech.ready()
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, true)
        XCTAssertEqual(stage.speech.openSessions, 1)
    }
}

/// A microphone the system names can deliver nothing but zeros, and it
/// reports listening as happily as a live one. The meter not moving is
/// what a quiet room looks like too, so the register line has to say it.
final class DraftHearsNothingScenarioTests: XCTestCase {
    func testSilenceIsSaidOnTheRegisterLineAndSignalTakesItBack() {
        let stage = Stage()
        stage.lode(".")
        XCTAssertEqual(stage.draft.state["listening"] as? Bool, true)
        XCTAssertEqual(stage.draft.state["silent"] as? Bool, false, "not yet: the link may be coming up")
        stage.clock.advance(by: DraftController.silenceNoteSeconds)
        XCTAssertEqual(stage.draft.state["silent"] as? Bool, true, "this long with zeros is said")
        stage.speech.alive()
        XCTAssertEqual(stage.draft.state["silent"] as? Bool, false, "the first buffer with signal takes it back")
        stage.clock.advance(by: DraftController.silenceNoteSeconds)
        XCTAssertEqual(stage.draft.state["silent"] as? Bool, false, "and it stays taken back")
    }

    /// A bridge handing over to the headset says listening again: the
    /// headset is given the whole wait for its signal.
    func testANewInputIsGivenTheWholeWait() {
        let stage = Stage()
        stage.lode(".")
        stage.clock.advance(by: DraftController.silenceNoteSeconds - 1)
        stage.speech.ready()
        stage.clock.advance(by: DraftController.silenceNoteSeconds - 0.5)
        XCTAssertEqual(stage.draft.state["silent"] as? Bool, false, "the headset's wait began when it said so")
        stage.clock.advance(by: 0.5)
        XCTAssertEqual(stage.draft.state["silent"] as? Bool, true)
    }

    /// A session already said silent stays said when it fails and listens
    /// again: nothing has been heard since.
    func testSilenceIsKeptThroughAFailureTheSessionRecoversFrom() {
        let stage = Stage()
        stage.lode(".")
        stage.clock.advance(by: DraftController.silenceNoteSeconds)
        stage.speech.fail("the microphone stopped")
        stage.speech.ready()
        XCTAssertEqual(stage.draft.state["silent"] as? Bool, true)
    }

    func testAMicrophoneThatSpokeInTimeIsNeverCalledSilent() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.alive()
        stage.clock.advance(by: DraftController.silenceNoteSeconds)
        XCTAssertEqual(stage.draft.state["silent"] as? Bool, false)
    }

    func testTheLineNamesTheInput() {
        let buffer = Draft.Buffer()
        func view(silent: Bool, mode: Draft.Mode = .insert, input: String? = "Cypress") -> DraftView {
            DraftView(buffer: buffer, mode: mode, editor: mode == .insert ? .insert : .normal,
                      speech: .listening(input: input), input: input,
                      micOn: true, silent: silent, destination: nil, replacing: false)
        }
        XCTAssertEqual(DraftPanel.note(for: view(silent: false)), "")
        XCTAssertEqual(DraftPanel.note(for: view(silent: true)), "hearing nothing on Cypress")
        XCTAssertEqual(DraftPanel.note(for: view(silent: true, input: nil)), "hearing nothing on the microphone")
        XCTAssertEqual(DraftPanel.note(for: view(silent: true, mode: .normal)), "",
                       "outside insert the microphone is not expected to hear, and the light being out says so")
    }

    /// The note has to come after the engine's own watch on a wired
    /// input, so the engine gets its rebuild first, and before the hand
    /// gives up, which the record puts at five seconds.
    func testTheNoteWaitsOutTheEngineAndNotTheHand() {
        XCTAssertGreaterThan(DraftController.silenceNoteSeconds, AudioInput.deafnessSeconds)
        XCTAssertLessThan(DraftController.silenceNoteSeconds, 5)
    }
}

/// The draft carries no legend. Every key it owns lives behind `lode ?`,
/// the one door, and the glass grows to hold them the way a bar's does.
final class DraftKeysScenarioTests: XCTestCase {
    func testTheDraftOpensWithNoLegend() {
        let stage = Stage()
        stage.lode(".")
        XCTAssertTrue(stage.draft.isOpen)
        XCTAssertFalse(stage.draft.keysShown, "nothing is shown until it is asked for")
    }

    func testLodeQuestionShowsTheDraftsOwnKeysAndTogglesThemAway() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("some words")
        stage.lode("/", shift: true)
        XCTAssertTrue(stage.draft.keysShown, "lode ? is answered by the draft, not by the sheet")
        XCTAssertTrue(stage.draft.isOpen, "and the draft is still standing under them")
        stage.lode("/", shift: true)
        XCTAssertFalse(stage.draft.keysShown)
        XCTAssertTrue(stage.draft.isOpen)
    }

    /// The keys answer for the mode the hand is actually in.
    func testTheKeysFollowTheEditorsMode() {
        func labels(_ editor: Vim.Mode) -> [String] {
            HotkeyEngine.draftSections(style: .vim, editor: editor, card: false).flatMap { $0.rows }.map(\.label)
        }
        XCTAssertTrue(labels(.insert).contains("Start a new line"))
        XCTAssertTrue(labels(.normal).contains("Left, down, up, right"))
        XCTAssertTrue(labels(.visual(line: false)).contains("Delete, change, copy it"))
    }

    /// `lode ?` is a question asked of a surface, and the answer must not
    /// outlive the asking. A draft closed with its keys up used to come
    /// back with them up.
    func testKeysDoNotSurviveTheDraftClosing() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("some words")
        stage.lode("/", shift: true)
        XCTAssertTrue(stage.draft.keysShown)
        _ = stage.press("return")
        XCTAssertFalse(stage.draft.isOpen)

        stage.lode(".")
        XCTAssertTrue(stage.draft.isOpen)
        XCTAssertFalse(stage.draft.keysShown, "a reopened draft starts with nothing shown")
    }

    /// The same by the other ending, which is the one a hand reaches for.
    func testKeysDoNotSurviveAnEscape() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("kept in the clipboard")
        stage.lode("/", shift: true)
        XCTAssertTrue(stage.draft.keysShown)
        _ = stage.press("escape")
        _ = stage.press("escape")
        XCTAssertFalse(stage.draft.isOpen)

        stage.lode(".")
        XCTAssertFalse(stage.draft.keysShown)
    }

    /// The draft still ends on ⏎ with its keys up: a sheet is a thing to
    /// read, never a mode to get out of first.
    func testReturnStillPastesWithTheKeysUp() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("with the keys up")
        stage.lode("/", shift: true)
        XCTAssertTrue(stage.draft.keysShown)
        _ = stage.press("return")
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.pasteboard, ["with the keys up."])
    }
}

/// What ⌘Z takes back, and what speaking over a selection does.
///
/// Vim's `u` undoes a whole insert run, which is right when a run is a
/// few seconds of typing. A dictation never leaves insert, so the run
/// was the entire session and one ⌘Z took back every word of it — an
/// 87-word median, gone on one keystroke.
final class DraftSpeechUndoTests: XCTestCase {
    private func cmd(_ stage: Stage, _ key: String, shift: Bool = false) {
        _ = stage.press(key, shift: shift)
    }

    func testEachSettledResultIsItsOwnStepBack() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("First sentence here.")
        stage.speech.settle("Second sentence here.")
        stage.speech.settle("Third sentence here.")
        XCTAssertEqual(stage.draft.buffer.text,
                       "First sentence here. Second sentence here. Third sentence here.")
        _ = stage.commandPress("z")
        XCTAssertEqual(stage.draft.buffer.text, "First sentence here. Second sentence here.",
                       "one undo takes back the last thing it heard, not the session")
        _ = stage.commandPress("z")
        XCTAssertEqual(stage.draft.buffer.text, "First sentence here.")
        _ = stage.commandPress("z")
        XCTAssertEqual(stage.draft.buffer.text, "")
    }

    func testRedoPutsTheWordsBack() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("Words that were said.")
        stage.speech.settle("And more of them.")
        _ = stage.commandPress("z")
        XCTAssertEqual(stage.draft.buffer.text, "Words that were said.")
        _ = stage.chord("z", [.maskCommand, .maskShift])
        XCTAssertEqual(stage.draft.buffer.text, "Words that were said. And more of them.")
    }

    /// Typed characters keep vim's own grammar: a run of typing is one
    /// step, because that is what a hand expects from a field.
    func testTypingIsStillOneRun() {
        let stage = Stage()
        stage.lode(".")
        for key in ["a", "b", "c"] { cmd(stage, key) }
        XCTAssertEqual(stage.draft.buffer.text, "abc")
        _ = stage.commandPress("z")
        XCTAssertEqual(stage.draft.buffer.text, "", "a typed run is one step, as vim's is")
    }

    /// The first hand edit after a settled result is a new step: the
    /// typed run after a sentence does not join the sentence's step.
    func testBackspacesAfterAResultAreTheirOwnStep() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("Thanks for the note.")
        cmd(stage, "delete"); cmd(stage, "delete")
        XCTAssertNotEqual(stage.draft.buffer.text, "Thanks for the note.")
        _ = stage.commandPress("z")
        XCTAssertEqual(stage.draft.buffer.text, "Thanks for the note.", "speak, backspace twice, undo: the sentence is back")
        _ = stage.commandPress("z")
        XCTAssertEqual(stage.draft.buffer.text, "", "and the sentence is its own step after that")
    }

    func testTypingAfterAResultLeavesTheResultOnUndo() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("Thanks for the note.")
        for key in [",", "space", "t", "h", "x"] { cmd(stage, key) }
        XCTAssertEqual(stage.draft.buffer.text, "Thanks for the note., thx")
        _ = stage.commandPress("z")
        XCTAssertEqual(stage.draft.buffer.text, "Thanks for the note.", "the typed run goes, the sentence stays")
    }

    /// The step a hand edit opens is not a second snapshot of the same
    /// text: in normal mode `u` undoes the edit and not nothing.
    func testNormalModeUndoAfterAnEditAfterSpeechTakesTheEdit() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("One two.")
        cmd(stage, "escape")
        cmd(stage, "x")
        cmd(stage, "i")
        cmd(stage, "z")
        cmd(stage, "escape")
        let typed = stage.draft.buffer.text
        cmd(stage, "u")
        XCTAssertNotEqual(stage.draft.buffer.text, typed, "one u takes back the typed z")
        cmd(stage, "u")
        XCTAssertEqual(stage.draft.buffer.text, "One two.", "the next takes back x, not nothing")
    }

    // MARK: - Speaking over a selection

    func testSpeakingOverASelectionReplacesIt() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("fix the middle word here")
        cmd(stage, "escape")
        cmd(stage, "0"); cmd(stage, "w"); cmd(stage, "w")
        cmd(stage, "v"); cmd(stage, "e")
        XCTAssertEqual(stage.draft.vim.selection(in: stage.draft.buffer), 8..<14)
        stage.speech.settle("second")
        XCTAssertEqual(stage.draft.buffer.text, "fix the second word here",
                       "the words take the selection's place")
        XCTAssertEqual(stage.draft.mode, .insert, "and the draft is left where the change ended")
    }

    /// The half that makes it safe to try: one undo brings the selection
    /// back exactly as it stood.
    func testUndoAfterSpeakingOverASelectionRestoresIt() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("fix the middle word here")
        cmd(stage, "escape")
        cmd(stage, "0"); cmd(stage, "w"); cmd(stage, "w")
        cmd(stage, "v"); cmd(stage, "e")
        stage.speech.settle("second")
        XCTAssertEqual(stage.draft.buffer.text, "fix the second word here")
        _ = stage.commandPress("z")
        XCTAssertEqual(stage.draft.buffer.text, "fix the middle word here",
                       "the spoken words go and the selection comes back, in one step")
    }

    /// Normal mode without a selection is still silent: the microphone
    /// waits there, as it always has.
    func testSpeechInNormalModeWithNoSelectionStillDoesNotWrite() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("the text as it stands")
        cmd(stage, "escape")
        stage.speech.settle("this should not land")
        XCTAssertEqual(stage.draft.buffer.text, "the text as it stands")
    }

    func testTheSelectionSurvivesTheWholeRoundTripToThePasteboard() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("one two three")
        cmd(stage, "escape")
        cmd(stage, "0"); cmd(stage, "w")
        cmd(stage, "v"); cmd(stage, "e")
        stage.speech.settle("TWO")
        cmd(stage, "return")
        XCTAssertEqual(stage.pasteboard, ["one TWO three"])
    }
}

/// The mic that never opens.
///
/// The field log carries 353 speech sessions; 26 of them never reported
/// any state at all, clustered in the minute after a restart, and the
/// register line said "opening the microphone" until the draft was
/// closed and opened again. The watchdog that was meant to catch this
/// waited eight seconds and fired for none of them — the retries in the
/// log come 1.4 to 12 seconds apart, so the hand always gave up first.
final class DraftSilentMicTests: XCTestCase {
    func testASilentRecognizerIsNamedRatherThanWaitedOnForever() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        XCTAssertTrue(stage.draft.isOpen)
        XCTAssertNil(stage.draft.speechState, "nothing said yet, so the line reads as opening")

        // Just short of the watchdog, it is still waiting: a Bluetooth
        // radio changing profile is allowed its second.
        stage.clock.advance(by: DraftController.listenWatchdogSeconds - 0.5)
        XCTAssertNil(stage.draft.speechState)

        stage.clock.advance(by: 1)
        guard case .failed = stage.draft.speechState else {
            return XCTFail("a mic that never opened must say so: \(String(describing: stage.draft.speechState))")
        }
        XCTAssertTrue(stage.draft.isOpen, "the draft stays up — the words typed into it are not lost")
    }

    /// And the next door opens a fresh session rather than inheriting the
    /// wedged one.
    func testTheNextDoorStartsOver() {
        let stage = Stage()
        stage.speech.slowToListen = true
        stage.lode(".")
        stage.clock.advance(by: DraftController.listenWatchdogSeconds + 0.5)
        XCTAssertEqual(stage.speech.openSessions, 0, "the silent session was stopped, not left running")
        _ = stage.press("escape")
        _ = stage.press("escape")
        stage.speech.slowToListen = false
        stage.lode(".")
        guard case .listening = stage.draft.speechState else {
            return XCTFail("a fresh door gets a fresh session")
        }
    }

    /// Every step of the start has a deadline, and the watchdog has to
    /// outlast all of them together or it kills a start that was going to
    /// land. The recognizer's preparation and its own start are bounded
    /// once each; the microphone is bounded per attempt.
    func testTheWholeStartPathFitsInsideTheWatchdog() {
        let attempts = Double(SpeechStart.attempts)
        let microphone = attempts * SpeechStart.deadline + (attempts - 1) * SpeechStart.settleSeconds
        let recognizer = 2 * SpeechStart.prepareDeadline
        XCTAssertLessThan(microphone + recognizer, DraftController.listenWatchdogSeconds,
                          "the watchdog must outlast every deadline under it")
    }

    /// And each of those deadlines has to be short enough that the step
    /// that wedged names itself long before the backstop does.
    func testEachStepNamesItselfFirst() {
        XCTAssertLessThan(SpeechStart.prepareDeadline, DraftController.listenWatchdogSeconds / 2)
        XCTAssertLessThan(SpeechStart.deadline, SpeechStart.prepareDeadline)
    }
}

/// Dictation and the hand, interleaved.
///
/// The recognizer runs seconds behind the voice, so a hand that types
/// while words are still in flight is the ordinary case and not the
/// edge one. What it must never do is reorder what was said, paste an
/// utterance back over an edit, or run a typed word into a spoken one.
final class DraftInterleaveTests: XCTestCase {
    private func cmd(_ stage: Stage, _ key: String, shift: Bool = false) {
        _ = stage.press(key, shift: shift)
    }

    /// The one that pasted the session back. Words are still a ghost, the
    /// hand takes one back, and the recognizer's final — which is for the
    /// whole utterance, including the word just deleted — must not land.
    func testEditingWordsStillInFlightDoesNotPasteThemBackWhenTheyLand() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.hear("run the migration and tail the log")
        XCTAssertEqual(stage.draft.buffer.ghost, "run the migration and tail the log")
        cmd(stage, "delete")
        let afterEdit = stage.draft.buffer.text
        XCTAssertFalse(afterEdit.contains("log"), "the last word went: \(afterEdit)")

        stage.speech.settle("run the migration and tail the log")
        XCTAssertEqual(stage.draft.buffer.text, afterEdit,
                       "the final is for words the hand has edited, so it is dropped, not pasted")
    }

    /// Speak, then type before the recognizer has said anything. The words
    /// were said first and must land first.
    func testWordsSpokenBeforeTheHandLandBeforeWhatItTyped() {
        let stage = Stage()
        stage.lode(".")
        // The microphone is hearing a voice, but nothing has been
        // recognized yet — the seconds the recognizer runs behind.
        stage.speech.level(0.6)
        cmd(stage, "o"); cmd(stage, "k")
        XCTAssertEqual(stage.draft.buffer.text, "ok")

        stage.speech.settle("Hello there")
        XCTAssertEqual(stage.draft.buffer.text, "Hello there ok",
                       "the spoken words go in where the hand cut in, ahead of what it typed")
    }

    /// And the reverse: type into a quiet room, then speak. Nothing was in
    /// flight, so the words belong after.
    func testWordsSpokenAfterTheHandLandAfterIt() {
        let stage = Stage()
        stage.lode(".")
        cmd(stage, "o"); cmd(stage, "k")
        stage.speech.level(0.6)
        stage.speech.settle("hello there")
        XCTAssertEqual(stage.draft.buffer.text, "ok hello there",
                       "a quiet microphone when the key came down means nothing was in flight")
    }

    /// An anchor is a reservation for words that are coming. Words that
    /// never come must not hold the place open forever.
    func testAStaleAnchorIsForgotten() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.level(0.6)
        cmd(stage, "o"); cmd(stage, "k")
        stage.clock.advance(by: DraftController.speechAnchorSeconds + 1)
        stage.speech.settle("hello there")
        XCTAssertEqual(stage.draft.buffer.text, "ok hello there",
                       "a reservation older than the words it waits for is not honoured")
    }

    // MARK: - The space between a spoken word and a typed one

    func testTypingAfterSpeechStartsANewWord() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("move it to the done column")
        for key in ["a", "n", "d"] { cmd(stage, key) }
        XCTAssertEqual(stage.draft.buffer.text, "move it to the done column and")
    }

    /// Punctuation attaches, by the same rule that joins speech to speech.
    func testTypedPunctuationStillAttaches() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("that is all")
        cmd(stage, ".")
        XCTAssertEqual(stage.draft.buffer.text, "that is all.")
    }

    /// A space the hand types is the hand's own; it does not get another.
    func testATypedSpaceIsNotDoubled() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("one two")
        cmd(stage, "space"); cmd(stage, "x")
        XCTAssertEqual(stage.draft.buffer.text, "one two x")
    }

    /// The whole shape the hand asked for: speak, type while it catches
    /// up, speak again. Everything in the order it happened.
    func testSpeakTypeSpeakLandsInOrder() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.settle("First thing.")
        stage.speech.level(0.6)
        for key in ["t", "h", "e", "n"] { cmd(stage, key) }
        stage.speech.settle("Second thing.")
        XCTAssertEqual(stage.draft.buffer.text, "First thing. Second thing. then",
                       "said, typed, said — in the order it happened")
    }
}

/// A field that blocks synthetic input (Secure Keyboard Entry) gets no
/// keystroke: the draft leaves its text on the pasteboard and says so.
final class DraftSecureInputTests: XCTestCase {
    func testASecureFieldGetsTheClipboardAndNoKeystroke() {
        let stage = Stage()
        stage.draft.secureInput = { true }
        stage.lode(".")
        stage.speech.settle("Hello there.")
        stage.press("return")
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.pasteboard, ["Hello there."], "the text is on the pasteboard")
        XCTAssertTrue(stage.posted.isEmpty, "no ⌘V into a field that blocks it")
        XCTAssertEqual(stage.lastDraft?.row, "secure")
    }
}
