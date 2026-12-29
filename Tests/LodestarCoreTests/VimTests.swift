@testable import LodestarText
import XCTest

final class VimTests: XCTestCase {
    private var vim = Vim()
    private var buffer = Draft.Buffer()
    private var board: String?
    private var yanks: [String] = []

    override func setUp() {
        vim = Vim()
        buffer = Draft.Buffer()
        board = nil
        yanks = []
    }

    private func load(_ text: String, cursor: Int = 0) {
        buffer = Draft.Buffer(text: text, cursor: cursor)
    }

    @discardableResult
    private func type(_ keys: String) -> [Vim.Effect] {
        var effects: [Vim.Effect] = []
        for c in keys {
            let key: Vim.Key = c == "\u{1B}" ? .escape : .char(c)
            effects = vim.key(key, buffer: &buffer, pasteboard: { self.board })
            for effect in effects {
                if case let .yank(text) = effect {
                    yanks.append(text); board = text
                }
            }
        }
        return effects
    }

    private func insert(_ text: String) {
        XCTAssertEqual(vim.mode, .insert)
        buffer.type(text)
        vim.typed(text)
        vim.leaveInsert(&buffer)
    }

    func testWordMotionsAndLineEnds() {
        load("one two three\nfour five")
        type("w"); XCTAssertEqual(buffer.cursor, 4)
        type("w"); XCTAssertEqual(buffer.cursor, 8)
        type("e"); XCTAssertEqual(buffer.cursor, 12)
        type("b"); XCTAssertEqual(buffer.cursor, 8)
        type("$"); XCTAssertEqual(buffer.cursor, 12, "normal mode rests on the last character")
        type("0"); XCTAssertEqual(buffer.cursor, 0)
        type("j"); XCTAssertEqual(buffer.cursor, 14)
        type("G"); XCTAssertEqual(buffer.cursor, 14)
        type("gg"); XCTAssertEqual(buffer.cursor, 0)
        type("3l"); XCTAssertEqual(buffer.cursor, 3)
        type("W"); XCTAssertEqual(buffer.cursor, 4)
    }

    func testFindsCrossLines() {
        load("a.\nb.\nc.")
        type("f.")
        XCTAssertEqual(buffer.cursor, 1)
        type(";")
        XCTAssertEqual(buffer.cursor, 4, "repeat keeps scanning through line breaks")
        type(";")
        XCTAssertEqual(buffer.cursor, 7)
        type("F.")
        XCTAssertEqual(buffer.cursor, 4, "backward find crosses a line break")
        type(",")
        XCTAssertEqual(buffer.cursor, 7, "reverse repeat also crosses a line break")
        type("T.")
        XCTAssertEqual(buffer.cursor, 6, "backward till crosses a line break")
        type("F.")
        type("h")
        XCTAssertEqual(buffer.cursor, 3)
        type("t.")
        XCTAssertEqual(buffer.cursor, 6, "forward till crosses a line break")
        type("f.")
        XCTAssertEqual(buffer.cursor, 7)
        type("f.")
        XCTAssertEqual(buffer.cursor, 7, "find stops at the end of the draft instead of wrapping")
    }

    func testFindMotionsComposeAcrossLinesWithOperators() {
        load("one X\ntwo\nthree", cursor: 10)
        type("dFX")
        XCTAssertEqual(buffer.text, "one three", "F is a document-wide backward operator motion")
        load("one\ntwo X\nthree", cursor: 0)
        type("dtX")
        XCTAssertEqual(buffer.text, "X\nthree", "t is a document-wide forward operator motion")
    }

    func testPercentMatchesBrackets() {
        load("call(a, (b), c) end")
        type("%"); XCTAssertEqual(buffer.cursor, 14)
        type("%"); XCTAssertEqual(buffer.cursor, 4)
    }

    func testDeleteWordAndDot() {
        load("one two three four")
        type("dw"); XCTAssertEqual(buffer.text, "two three four")
        type("."); XCTAssertEqual(buffer.text, "three four")
        type("2dw"); XCTAssertEqual(buffer.text, "")
    }

    func testDeleteLineAndPasteFromTheBoard() {
        load("first\nsecond\nthird", cursor: 7)
        type("dd")
        XCTAssertEqual(buffer.text, "first\nthird")
        XCTAssertEqual(buffer.cursor, 6)
        XCTAssertNil(board, "a delete never touches the pasteboard")
        type("yy")
        XCTAssertEqual(yanks, ["third\n"])
        type("P")
        XCTAssertEqual(buffer.text, "first\nthird\nthird")
    }

    func testAVisualTildeKeepsLettersThatGrow() {
        load("straße ﬁn")
        type("v$~")
        XCTAssertEqual(buffer.text, "STRASSE FIN")
    }

    func testPastingLinesOverLinesAddsNoBlankLine() {
        load("one\ntwo\nthree")
        type("yyjVp")
        XCTAssertEqual(buffer.text, "one\none\nthree")
    }

    func testPastingOnAnEmptyLineStaysOnIt() {
        load("a\n\nb", cursor: 2)
        board = "X"
        type("p")
        XCTAssertEqual(buffer.text, "a\nX\nb")
    }

    func testChangingAParagraphKeepsTheBlankLineAfterIt() {
        load("a\n\nb\n\nc", cursor: 3)
        type("cip")
        insert("X")
        XCTAssertEqual(buffer.text, "a\n\nX\n\nc")
    }

    func testDeletingAParagraphOnABlankLineTakesOnlyTheBlankLines() {
        load("para one\n\n\npara two", cursor: 9)
        type("dip")
        XCTAssertEqual(buffer.text, "para one\npara two")
        load("para one\n\npara two\n\nend", cursor: 9)
        type("dap")
        XCTAssertEqual(buffer.text, "para one\n\nend", "around a blank line is the blank line and the paragraph after it")
    }

    func testYankingALinesLastWordIsNotALine() {
        load("a foo\nbar", cursor: 2)
        type("yw")
        XCTAssertEqual(yanks, ["foo"])
        load("a\n\nb", cursor: 2)
        type("yw")
        XCTAssertEqual(yanks, ["foo"], "an empty line leaves the clipboard alone")
    }

    func testTillTheNextCharacterStopsThere() {
        load("f(a) g(b)", cursor: 2)
        type("dt)")
        XCTAssertEqual(buffer.text, "f() g(b)")
        load("f(a) g(b)", cursor: 2)
        type("d2t)")
        XCTAssertEqual(buffer.text, "f()", "a count goes on to the next one")
        load("say \"x\" and \"y\"", cursor: 5)
        type("ct\"")
        insert("z")
        XCTAssertEqual(buffer.text, "say \"z\" and \"y\"")
        load("(a) b", cursor: 1)
        type("dT(")
        XCTAssertEqual(buffer.text, "(a) b")
    }

    func testDeletingWordsAcrossALineEndGoesOnToTheNextLine() {
        load("a b\nc d", cursor: 2)
        type("d2w")
        XCTAssertEqual(buffer.text, "a d")
        load("a b\nc d", cursor: 0)
        type("d2w")
        XCTAssertEqual(buffer.text, "\nc d", "the last word of a line leaves the line's end")
    }

    func testACountBeforeGGIsALine() {
        load("a\nb\nc")
        type("2gg")
        XCTAssertEqual(buffer.cursor, 2)
        type("gg")
        XCTAssertEqual(buffer.cursor, 0)
    }

    func testASpellingMotionAfterAnOperatorLeavesNothingArmed() {
        load("one two three")
        vim.spellMarks = [4 ..< 7]
        type("d]s")
        XCTAssertFalse(vim.isPending)
        type("w")
        XCTAssertEqual(buffer.text, "one two three")
    }

    func testASentenceStaysInsideItsParagraph() {
        load("first line\n\nsecond line\n\nthird", cursor: 14)
        type("dis")
        XCTAssertEqual(buffer.text, "first line\n\n\n\nthird")
    }

    func testWindowsLineEndingsAreLines() {
        load("one\r\ntwo\r\nthree")
        type("dd")
        XCTAssertEqual(buffer.text, "two\nthree")
        board = "a\r\nb"
        type("P")
        XCTAssertEqual(buffer.text, "a\nbtwo\nthree")
    }

    func testARewriteKeepsTheCaretOnItsWord() {
        load("Ask clone code to fix this", cursor: 14)
        vim.replaceKeepingCursor(0 ..< 26, with: "Ask Claude Code to fix this", buffer: &buffer)
        XCTAssertEqual(buffer.cursor, 15, "still at the end of code")
        load("Ship the bill now", cursor: 9)
        vim.replaceKeepingCursor(0 ..< 17, with: "Ship the build now", buffer: &buffer)
        XCTAssertEqual(buffer.cursor, 9)
        load("one two", cursor: 7)
        vim.replaceKeepingCursor(0 ..< 7, with: "one two.", buffer: &buffer)
        XCTAssertEqual(buffer.cursor, 8, "at the end stays at the end")
    }

    func testARewriteKeepsTheSelection() {
        load("Fix the bill and go", cursor: 13)
        buffer.select(anchor: 8, cursor: 12)
        vim.startInsert()
        vim.replaceKeepingCursor(0 ..< 19, with: "Fix the build and go", buffer: &buffer)
        XCTAssertEqual(buffer.selection.map(buffer.slice), "build")
        load("Fix the bill and go", cursor: 8)
        vim = Vim()
        type("\u{1B}ve")
        vim.replaceKeepingCursor(0 ..< 19, with: "Fix the build and go", buffer: &buffer)
        XCTAssertEqual(vim.selection(in: buffer).map(buffer.slice), "build")
    }

    func testAnEmptyLineIsAWordToDeleteAndABlankParagraphKeepsItsNeighbours() {
        for (text, cursor, keys, result) in [
            ("a\n\nb", 2, "dw", "a\nb"), ("a\n\nb", 0, "d2w", "b"), ("a\n\n", 2, "dw", "a\n"), ("a\n\nb", 2, "cwx", "a\nx\nb"),
            ("a\n\nb", 2, "cisx", "a\nx\nb"), ("a\n\nb", 2, "casx", "a\nx"),
            ("a\n\nb", 0, "capx", "x\nb"), ("a\n\n", 0, "capx", "x"), ("a\n", 0, "cipx", "x\n"), ("\na\n", 0, "capx", "x\n"),
        ] {
            load(text, cursor: cursor)
            vim = Vim()
            type("\u{1B}")
            buffer.setCursor(cursor)
            type(keys.hasSuffix("x") ? String(keys.dropLast()) : keys)
            if keys.hasSuffix("x") {
                insert("x")
            }
            XCTAssertEqual(buffer.text, result, "\(keys) on \(text.debugDescription)")
        }
    }

    func testACountedFindThatRunsOutDoesNothing() {
        load("(x))", cursor: 2)
        type("d2t)")
        XCTAssertEqual(buffer.text, "(x))")
        load("a.b.c", cursor: 0)
        type("d3f.")
        XCTAssertEqual(buffer.text, "a.b.c")
        type("2f.")
        XCTAssertEqual(buffer.cursor, 3)
    }

    func testCutTakesTheSelectionEvenWithAKeyPending() {
        load("one two", cursor: 0)
        type("vef")
        vim.cutSelection(&buffer)
        XCTAssertEqual(buffer.text, " two")
        XCTAssertEqual(vim.mode, .normal)
    }

    func testChangeWordActsLikeChangeToEnd() {
        load("hello world")
        type("cw")
        XCTAssertEqual(buffer.text, " world")
        XCTAssertEqual(vim.mode, .insert)
        insert("bye")
        XCTAssertEqual(buffer.text, "bye world")
        XCTAssertEqual(vim.mode, .normal)
        XCTAssertEqual(buffer.cursor, 2, "escape steps back onto the last typed character")
    }

    func testDollarOperatorsAndCounts() {
        load("keep this part\nnext")
        type("wD")
        XCTAssertEqual(buffer.text, "keep \nnext")
        type("0C")
        insert("only")
        XCTAssertEqual(buffer.text, "only\nnext")
        type("x")
        XCTAssertEqual(buffer.text, "onl\nnext")
        type("2X")
        XCTAssertEqual(buffer.text, "l\nnext", "two characters before the cursor, which rests on the l")
    }

    func testTextObjects() {
        load("say \"hello there\" to (the) world")
        type("fh")
        type("ci\"")
        insert("bye")
        XCTAssertEqual(buffer.text, "say \"bye\" to (the) world")
        type("f(")
        type("da(")
        XCTAssertEqual(buffer.text, "say \"bye\" to  world")
        type("0daw")
        XCTAssertEqual(buffer.text, "\"bye\" to  world")
        type("wciw")
        insert("X")
        XCTAssertEqual(buffer.text, "\"X\" to  world")
    }

    func testYankPutCharwise() {
        load("abc def")
        type("yiw")
        XCTAssertEqual(board, "abc")
        type("$p")
        XCTAssertEqual(buffer.text, "abc defabc")
        type("0P")
        XCTAssertEqual(buffer.text, "abcabc defabc")
    }

    func testReplaceToggleAndJoin() {
        load("abc\n  def")
        type("rz")
        XCTAssertEqual(buffer.text, "zbc\n  def")
        type("~")
        XCTAssertEqual(buffer.text, "Zbc\n  def")
        type("J")
        XCTAssertEqual(buffer.text, "Zbc def")
    }

    func testOpenLinesAndDot() {
        load("one\ntwo")
        type("o")
        insert("new")
        XCTAssertEqual(buffer.text, "one\nnew\ntwo")
        type("O")
        insert("above")
        XCTAssertEqual(buffer.text, "one\nabove\nnew\ntwo")
        type(".")
        XCTAssertEqual(buffer.text, "one\nabove\nabove\nnew\ntwo", "dot repeats the open and the typing")
    }

    func testUndoRedo() {
        load("hello")
        type("x")
        XCTAssertEqual(buffer.text, "ello")
        type("dw")
        XCTAssertEqual(buffer.text, "")
        type("u")
        XCTAssertEqual(buffer.text, "ello")
        type("u")
        XCTAssertEqual(buffer.text, "hello")
        _ = vim.key(.control("r"), buffer: &buffer, pasteboard: { nil })
        XCTAssertEqual(buffer.text, "ello")
        type("u")
        XCTAssertEqual(buffer.text, "hello")
        XCTAssertEqual(type("u"), [.flash("⌂ nothing to undo")])
    }

    func testTheEditorsBatchIsOneUndoStep() {
        load("its u teh end", cursor: 12)
        vim.replaceKeepingCursor([(range: 6 ..< 9, text: "the"), (range: 4 ..< 5, text: "you"), (range: 0 ..< 3, text: "it's")],
                                 buffer: &buffer)
        XCTAssertEqual(buffer.text, "it's you the end")
        XCTAssertEqual(buffer.cursor, 15, "after every fix, so moved by all three")
        type("u")
        XCTAssertEqual(buffer.text, "its u teh end", "one undo takes the whole batch")
        XCTAssertEqual(type("u"), [.flash("⌂ nothing to undo")])
    }

    func testTheEditorsBatchIsOneCommandZ() {
        load("its u teh", cursor: 9)
        type("A")
        vim.replaceKeepingCursor([(range: 6 ..< 9, text: "the"), (range: 0 ..< 3, text: "it's")], buffer: &buffer)
        XCTAssertEqual(buffer.text, "it's u the")
        _ = vim.undoInsertRun(&buffer)
        XCTAssertEqual(buffer.text, "its u teh", "one ⌘Z takes the whole batch")
    }

    func testInsertIsOneUndoStep() {
        load("ab")
        type("A")
        insert("cd")
        XCTAssertEqual(buffer.text, "abcd")
        type("u")
        XCTAssertEqual(buffer.text, "ab")
    }

    func testVisualSelectDeleteAndYank() {
        load("one two three")
        type("wve")
        XCTAssertEqual(vim.selection(in: buffer), 4 ..< 7)
        type("d")
        XCTAssertEqual(buffer.text, "one  three")
        XCTAssertEqual(vim.mode, .normal)
        type("Vy")
        XCTAssertEqual(board, "one  three\n")
        type("viwc")
        insert("uno")
        XCTAssertEqual(buffer.text, "uno  three")
    }

    func testVisualLineDeleteTakesWholeLines() {
        load("a\nb\nc", cursor: 2)
        type("Vjd")
        XCTAssertEqual(buffer.text, "a")
    }

    func testVisualPasteReplacesTheSelection() {
        load("old text")
        board = "new"
        type("viwp")
        XCTAssertEqual(buffer.text, "new text")
    }

    func testEscapeClearsAPendingCommandBeforeItMeansAnythingElse() {
        load("abc")
        type("d")
        XCTAssertTrue(vim.isPending)
        let effects = type("\u{1B}")
        XCTAssertEqual(effects, [])
        XCTAssertFalse(vim.isPending)
        XCTAssertEqual(type("\u{1B}"), [.unhandled], "a bare escape is the shell's")
        XCTAssertEqual(buffer.text, "abc")
    }

    func testInsertFromADoorDropsAHalfTypedCommand() {
        load("one two three")
        type("d")
        vim.startInsert(buffer)
        XCTAssertFalse(vim.isPending)
        vim.leaveInsert(&buffer)
        type("w")
        XCTAssertEqual(buffer.text, "one two three")
        XCTAssertEqual(buffer.cursor, 4)
    }

    func testPasteWithEmptyBoardFlashes() {
        load("x")
        XCTAssertEqual(type("p"), [.flash("⌂ nothing to paste")])
    }

    func testDotRepeatsAChangeWithTyping() {
        load("aaa bbb ccc")
        type("ciw")
        insert("z")
        XCTAssertEqual(buffer.text, "z bbb ccc")
        type("w.")
        XCTAssertEqual(buffer.text, "z z ccc")
        type("w.")
        XCTAssertEqual(buffer.text, "z z z")
    }

    func testCountsAreCappedAndNeverTrap() {
        load("abc")
        type("99999999999999999999")
        type("l")
        XCTAssertEqual(buffer.cursor, 2, "a huge count moves as far as the line allows")
        type("9999999999~")
        XCTAssertEqual(buffer.text, "abC", "the toggle stops at the line, whatever the count")
    }

    func testDollarUnderAnOperatorKeepsTheNewline() {
        load("abc\ndef")
        type("d$")
        XCTAssertEqual(buffer.text, "\ndef")
        load("abc\ndef")
        type("y$")
        XCTAssertEqual(board, "abc")
        load("abc\ndef", cursor: 1)
        type("c$")
        insert("X")
        XCTAssertEqual(buffer.text, "aX\ndef")
    }

    func testChangeWordOnAWordsLastCharacter() {
        load("foo bar")
        type("e")
        XCTAssertEqual(buffer.cursor, 2)
        type("cw")
        insert("d")
        XCTAssertEqual(buffer.text, "fod bar")
    }

    func testDotRepeatsAVisualChangeOnTheSameShape() {
        load("aaaa bbbb cccc")
        type("vlld")
        XCTAssertEqual(buffer.text, "a bbbb cccc")
        type("w.")
        XCTAssertEqual(buffer.text, "a b cccc", "three characters from the cursor again")
        XCTAssertFalse(vim.isPending)
        load("one two three")
        type("viwc")
        insert("1")
        type("w.")
        XCTAssertEqual(buffer.text, "1 1 three", "a visual change with typing repeats the typing too")
    }

    func testAppendOnAnEmptyLineAndToggleStopsAtTheLine() {
        load("\nnext")
        type("a")
        insert("x")
        XCTAssertEqual(buffer.text, "x\nnext")
        load("ab\ncd")
        type("l5~")
        XCTAssertEqual(buffer.text, "aB\ncd")
    }

    func testDotRepeatsOnlyTheLastChange() {
        load("hello")
        type("xx.")
        XCTAssertEqual(buffer.text, "lo", "one x again, not two")
        load("abc")
        type("x")
        type("i")
        insert("Z")
        type("l.")
        XCTAssertEqual(buffer.text, "ZZbc", "the insert again before b, without the x before it")
    }

    func testCountProductsAreCappedAndMotionsStopWhenTheyStopMoving() {
        load("a\nb\nc")
        type("9999d9999j")
        XCTAssertEqual(buffer.text, "", "every line, once, and no hang")
        load("ab")
        type("9999l")
        XCTAssertEqual(buffer.cursor, 1)
    }

    func testReplaceRefusesToCrossTheLine() {
        load("ab\ncd")
        type("3rx")
        XCTAssertEqual(buffer.text, "ab\ncd")
        type("2rx")
        XCTAssertEqual(buffer.text, "xx\ncd")
    }

    func testChangeBigWordTakesPunctuationToo() {
        load("foo-bar baz")
        type("cW")
        insert("q")
        XCTAssertEqual(buffer.text, "q baz")
    }

    func testFindTargetsLightTheFirstInstanceOfEachCharacterAcrossLines() {
        var buffer = Draft.Buffer(text: "ab a\nba c")
        buffer.setCursor(0)
        XCTAssertEqual(Vim.findTargets(kind: "f", in: buffer), [1, 3, 8],
                       "b at 1, the second a at 3, c at 8; whitespace and repeats unlit")
    }

    func testFindTargetsForTStartOneFurtherLikeTheMotion() {
        var buffer = Draft.Buffer(text: "abc")
        buffer.setCursor(0)
        XCTAssertEqual(Vim.findTargets(kind: "t", in: buffer), [2],
                       "tb cannot move, so b at 1 is not a target; c at 2 is")
    }

    func testFindTargetsScanBackwardForCapitals() {
        var buffer = Draft.Buffer(text: "ab a\nba c")
        buffer.setCursor(8)
        XCTAssertEqual(Vim.findTargets(kind: "F", in: buffer), [6, 5],
                       "the nearest instance of each character behind the cursor; repeats unlit")
        XCTAssertEqual(Vim.findTargets(kind: "T", in: buffer), [6, 5],
                       "Ta lands beside the a at 6, so it is lit; only a match against the cursor is out of reach")
    }

    func testPendingFindAppearsWithTheKeyAndClearsWithTheTarget() {
        var vim = Vim()
        var buffer = Draft.Buffer(text: "alpha")
        buffer.setCursor(0)
        vim.enterNormal(&buffer)
        XCTAssertNil(vim.pendingFind)
        _ = vim.key(.char("f"), buffer: &buffer, pasteboard: { nil })
        XCTAssertEqual(vim.pendingFind, "f")
        _ = vim.key(.char("h"), buffer: &buffer, pasteboard: { nil })
        XCTAssertNil(vim.pendingFind)
        XCTAssertEqual(buffer.cursor, 3)
    }

    func testJAndKWalkTheEyesLinesWhenTheShellProvidesThem() {
        load("abcdef")
        vim.visualLine = { _, index, down in
            let landed = down ? index + 3 : index - 3
            return (0 ..< 6).contains(landed) ? landed : nil
        }
        type("j"); XCTAssertEqual(buffer.cursor, 3, "down walks the eye's line, not the file's")
        type("k"); XCTAssertEqual(buffer.cursor, 0)
        type("k"); XCTAssertEqual(buffer.cursor, 0, "past the layout's edge, the logical guard holds")
        type("dj")
        XCTAssertEqual(buffer.text, "abcdef", "an operator's j stays logical: one line has no line below")
    }

    func testAnyQuoteFindsTheCoveringPairAcrossKinds() {
        load("say \"the 'inner' word\" end", cursor: 12)
        type("diq")
        XCTAssertEqual(buffer.text, "say \"the '' word\" end", "the innermost covering kind wins")
        load("say \"the word\" end", cursor: 7)
        type("daq")
        XCTAssertEqual(buffer.text, "say  end")
    }

    func testAnyQuoteReachesAheadWhenNothingCovers() {
        load("plain then `quoted` here", cursor: 0)
        type("diq")
        XCTAssertEqual(buffer.text, "plain then `` here")
    }

    func testAnyBracketPicksTheInnermostCoveringKind() {
        load("a (b [c] d) e", cursor: 6)
        type("dib")
        XCTAssertEqual(buffer.text, "a (b [] d) e")
        type("dib")
        XCTAssertEqual(buffer.text, "a () e", "the next covering kind out")
    }

    func testAnyBracketReachesAheadWhenNotEnclosed() {
        load("before {curly} after", cursor: 0)
        type("dab")
        XCTAssertEqual(buffer.text, "before  after")
    }

    func testStockPairsStillAnswerByTheirOwnCharacters() {
        load("f(x[y]{z})", cursor: 4)
        type("di[")
        XCTAssertEqual(buffer.text, "f(x[]{z})")
        type("di(")
        XCTAssertEqual(buffer.text, "f()")
        load("a {b} c", cursor: 3)
        type("diB")
        XCTAssertEqual(buffer.text, "a {} c", "B keeps vim's braces")
    }

    func testSurroundAddWrapsAnObject() {
        load("say hello there", cursor: 6)
        type("saiwq")
        XCTAssertEqual(buffer.text, "say \"hello\" there")
        XCTAssertEqual(buffer.cursor, 4, "the cursor rests on the opening delimiter")
    }

    func testSurroundAddSpacedOpenAndPlainClose() {
        load("word", cursor: 0)
        type("saiw(")
        XCTAssertEqual(buffer.text, "( word )", "an opening character pads")
        load("word", cursor: 0)
        type("saiw)")
        XCTAssertEqual(buffer.text, "(word)", "a closing character does not")
    }

    func testSurroundAddTakesAMotionAndALine() {
        load("one two", cursor: 0)
        type("saw`")
        XCTAssertEqual(buffer.text, "`one `two", "a motion span, exactly what w covers")
        load("first\nsecond", cursor: 2)
        type("sas]")
        XCTAssertEqual(buffer.text, "[first]\nsecond", "the doubled key wraps the line")
    }

    func testSurroundAddWrapsTheVisualSelection() {
        load("pick these words", cursor: 5)
        type("vesab")
        XCTAssertEqual(buffer.text, "pick (these) words")
    }

    func testSurroundDeleteUnwrapsByFinderOrKind() {
        load("say \"quoted\" here", cursor: 6)
        type("sdq")
        XCTAssertEqual(buffer.text, "say quoted here", "q finds whichever quote kind covers")
        load("say [deep] here", cursor: 6)
        type("sdb")
        XCTAssertEqual(buffer.text, "say deep here", "b finds whichever bracket kind covers")
        load("f(x)", cursor: 2)
        type("sd)")
        XCTAssertEqual(buffer.text, "fx")
    }

    func testSurroundReplaceSwapsDelimiters() {
        load("say 'word' here", cursor: 6)
        type("srq")
        XCTAssertEqual(buffer.text, "say 'word' here", "half a replace changes nothing yet")
        type("]")
        XCTAssertEqual(buffer.text, "say [word] here", "any quote in, brackets out")
        type("sr]\"")
        XCTAssertEqual(buffer.text, "say \"word\" here")
    }

    func testSurroundIsPendingAndEscapeAbandonsIt() {
        load("word", cursor: 0)
        type("s")
        XCTAssertTrue(vim.isPending)
        type("\u{1B}")
        XCTAssertFalse(vim.isPending)
        XCTAssertEqual(buffer.text, "word", "an abandoned surround changes nothing")
        type("sr'")
        type("\u{1B}")
        type("saiw")
        type("\u{1B}")
        XCTAssertEqual(buffer.text, "word")
    }

    func testSurroundIsOneUndoStep() {
        load("plain", cursor: 0)
        type("saiw\"")
        XCTAssertEqual(buffer.text, "\"plain\"")
        type("u")
        XCTAssertEqual(buffer.text, "plain")
    }

    func testVisualCommandsOnAnEmptyBufferCollapseToNormal() {
        load("")
        type("vy")
        XCTAssertEqual(vim.mode, .normal)
        load("")
        type("vd")
        XCTAssertEqual(buffer.text, "")
        load("")
        type("Vsaq")
        XCTAssertEqual(buffer.text, "", "even a surround finds nothing to wrap")
    }
}

final class VimSpellingTests: XCTestCase {
    private var vim = Vim()
    private var buffer = Draft.Buffer()

    private func type(_ keys: String) -> [Vim.Effect] {
        var effects: [Vim.Effect] = []
        for c in keys {
            effects = vim.key(.char(c), buffer: &buffer, pasteboard: { nil })
        }
        return effects
    }

    override func setUp() {
        buffer = Draft.Buffer(text: "We recieve it. Then we sheduled it.", cursor: 0)
        vim = Vim()
        vim.spellMarks = [3 ..< 10, 23 ..< 31]
    }

    func testBracketSMovesToTheNextMarkAndWraps() {
        XCTAssertEqual(type("]s"), [])
        XCTAssertEqual(buffer.cursor, 3)
        _ = type("]s")
        XCTAssertEqual(buffer.cursor, 23)
        _ = type("]s")
        XCTAssertEqual(buffer.cursor, 3, "past the last, around to the first, as vim's search wraps")
    }

    func testOpenBracketSMovesToThePreviousMark() {
        buffer.setCursor(30)
        _ = type("[s")
        XCTAssertEqual(buffer.cursor, 23)
        _ = type("[s")
        XCTAssertEqual(buffer.cursor, 3)
        _ = type("[s")
        XCTAssertEqual(buffer.cursor, 23, "before the first, around to the last")
    }

    func testZEqualsFixesAndZGKeepsTheMarkUnderTheCursor() {
        buffer.setCursor(25)
        XCTAssertEqual(type("z="), [.spellFix(1)])
        XCTAssertEqual(type("zg"), [.spellKeep(1)])
        buffer.setCursor(12)
        XCTAssertEqual(type("z="), [.flash("⌂ no mark under the cursor")])
    }

    func testZoAndZcSetTheView() {
        buffer.setCursor(12)
        let before = buffer.text
        XCTAssertEqual(type("zo"), [.view(whole: true)])
        XCTAssertEqual(type("zc"), [.view(whole: false)])
        XCTAssertEqual(buffer.text, before)
        XCTAssertEqual(buffer.cursor, 12)
        XCTAssertFalse(vim.isPending)
    }

    func testNothingMarkedSaysSo() {
        vim.spellMarks = []
        XCTAssertEqual(type("]s"), [.flash("⌂ nothing marked")])
    }

    func testAnUnknownSecondKeyDoesNothingAndLeavesNothingPending() {
        XCTAssertEqual(type("]x"), [])
        XCTAssertFalse(vim.isPending)
        XCTAssertEqual(buffer.cursor, 0)
    }
}
