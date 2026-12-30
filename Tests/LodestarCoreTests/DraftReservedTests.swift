@testable import LodestarLanguage
@testable import LodestarText
import XCTest

final class DraftReservedTests: XCTestCase {
    func testTheWordsPastTheReservedOnesAreTheRemainder() throws {
        let rest = try XCTUnwrap(Draft.Reserved.remainder(of: Heard("Send the report today and call Sam."),
                                                          after: "send the report"))
        XCTAssertEqual(rest.text, "today and call Sam.")
    }

    func testCaseAndPunctuationAreIgnoredInTheMatch() throws {
        let rest = try XCTUnwrap(Draft.Reserved.remainder(of: Heard("Hello, world. And then some."),
                                                          after: "hello world"))
        XCTAssertEqual(rest.text, "And then some.")
    }

    func testAFinalThatDoesNotBeginWithTheReservedWordsPlacesNothing() {
        XCTAssertNil(Draft.Reserved.remainder(of: Heard("Something else entirely."), after: "send the report"))
        XCTAssertNil(Draft.Reserved.remainder(of: Heard("Send a report today"), after: "send the report"))
        XCTAssertNil(Draft.Reserved.remainder(of: Heard("Send the"), after: "send the report"),
                     "shorter than the reservation")
    }

    func testNothingBeyondTheReservedWordsIsNothing() {
        XCTAssertNil(Draft.Reserved.remainder(of: Heard("Send the report."), after: "send the report"))
        XCTAssertNil(Draft.Reserved.remainder(of: Heard("Send the report"), after: "   "),
                     "an empty reservation places nothing")
    }

    func testTheRemainderKeepsTheTimesOfItsWords() throws {
        let heard = Heard("Send the report today", words: [
            Heard.Word("Send", start: 0, end: 0.3), Heard.Word(" the", start: 0.3, end: 0.5),
            Heard.Word(" report", start: 0.5, end: 1.0), Heard.Word(" today", start: 1.2, end: 1.6),
        ])
        let rest = try XCTUnwrap(Draft.Reserved.remainder(of: heard, after: "send the report"))
        XCTAssertEqual(rest.text, "today")
        XCTAssertEqual(rest.words.map(\.text), [" today"])
        XCTAssertEqual(rest.start, 1.2)
    }

    private func chars(_ text: String) -> [Character] {
        Array(text)
    }

    func testAnEditAfterTheReservationLeavesItsEndWhereItWas() {
        let end = Draft.Reserved.end(of: 0 ..< 11, was: chars("hello world"), now: chars("hello world, ok"))
        XCTAssertEqual(end, 11)
    }

    func testAnEditBeforeItMovesTheEnd() {
        let end = Draft.Reserved.end(of: 4 ..< 15, was: chars("ok: hello world"), now: chars("hello world"))
        XCTAssertEqual(end, 11)
    }

    func testDeletingTheLastWordsPutsTheEndWhereTheyWere() {
        let end = Draft.Reserved.end(of: 0 ..< 11, was: chars("hello world"), now: chars("hello "))
        XCTAssertEqual(end, 6)
    }

    func testAnEditInsideTheReservationMovesItsEndByTheChange() {
        let end = Draft.Reserved.end(of: 0 ..< 11, was: chars("hello world"), now: chars("hello there world"))
        XCTAssertEqual(end, 17)
    }

    func testAnEditThatSpansTheEndEndsWhereTheEditEnds() {
        let end = Draft.Reserved.end(of: 0 ..< 11, was: chars("hello world abc"), now: chars("hello wor, xyz abc"))
        XCTAssertEqual(end, 14)
    }

    func testWhatIsStillOwedOfLandedWordsShrinksAsTheirFinalsArrive() {
        XCTAssertEqual(Draft.Reserved.stillOwed(of: "and these last words", after: Heard("And these,")), "last words")
        XCTAssertEqual(Draft.Reserved.stillOwed(of: "and these", after: Heard("And these.")), "", "all of them are accounted for")
        XCTAssertEqual(Draft.Reserved.stillOwed(of: "and these", after: Heard("And these too")), "", "it says more than landed")
        XCTAssertEqual(Draft.Reserved.stillOwed(of: "load star opens it", after: Heard("Lodestar")), "opens it",
                       "two words heard as one")
        XCTAssertEqual(Draft.Reserved.stillOwed(of: "ship on the twenty", after: Heard("Ship on the 20th of March.")), "")
        XCTAssertEqual(Draft.Reserved.stillOwed(of: "twenty five people came", after: Heard("25")), "people came")
        for (landed, heard) in [("the answer is yes", "The answer is no."), ("send it to Bob", "Send it to Al."),
                                ("nine", "5"), ("that is correct", "That is wrong.")]
        {
            XCTAssertEqual(Draft.Reserved.stillOwed(of: landed, after: Heard(heard)), "", landed)
        }
        XCTAssertEqual(Draft.Reserved.stillOwed(of: "call Ana tomorrow at noon", after: Heard("Call Anna")), "tomorrow at noon")
    }

    func testWordsAFinalWritesAsOneAreNotOwedAgain() {
        for (landed, heard) in [
            ("it went up ten percent", "It went up 10%."), ("it costs five dollars and fifty cents", "It costs $5.50."),
            ("it costs fifty cents", "It costs $0.50."), ("that is five million dollars", "That is $5 million."),
            ("email john at example dot com", "Email john@example.com."),
            ("see you march third twenty twenty six", "See you March 3, 2026."),
            ("call five five five one two one two", "Call 555-1212."), ("meet at five thirty pm", "Meet at 5:30pm."),
            ("open read me dot md", "Open readme.md."),
        ] {
            XCTAssertEqual(Draft.Reserved.stillOwed(of: landed, after: Heard(heard)), "", landed)
        }
    }

    func testWordsAfterOnesWrittenAsOneAreStillOwed() {
        for (landed, heard, owed) in [
            ("it went up ten percent at noon", "It went up 10%", "at noon"),
            ("it costs five dollars and we go", "It costs $5.", "and we go"),
            ("it went up ten percent", "It went up 10", "percent"),
            ("meet at noon", "Meet", "at noon"), ("write john at example dot com today", "Write john@example.com", "today"),
        ] {
            XCTAssertEqual(Draft.Reserved.stillOwed(of: landed, after: Heard(heard)), owed, landed)
        }
    }

    func testWhatAFinalAddsIsFoundPastWordsWrittenAsOne() {
        XCTAssertEqual(Draft.Reserved.added(by: Heard("It went up 10% today."), to: "it went up ten percent")?.text, "today.")
        XCTAssertNil(Draft.Reserved.added(by: Heard("It went up 10%."), to: "it went up ten percent"))
    }

    func testWhatAFinalAddsToLandedWordsIsFoundThoughSomeWereHeardDifferently() {
        XCTAssertEqual(Draft.Reserved.added(by: Heard("Call Anna tomorrow and ask."), to: "call Ana tomorrow")?.text, "and ask.")
        XCTAssertNil(Draft.Reserved.added(by: Heard("Call Anna"), to: "call Ana tomorrow"))
        XCTAssertNil(Draft.Reserved.added(by: Heard("Call Anna tomorrow."), to: "call Ana tomorrow"))
    }
}
