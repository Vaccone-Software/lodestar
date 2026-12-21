@testable import LodestarEditor
import XCTest

final class EditorConsentTimingTests: XCTestCase {
    private func mayAsk(answerable: Bool = true, openingUp: Bool = false, lessonUp: Bool = false,
                        screenClear: Bool = true, justTurnedOn: Bool = false) -> Bool
    {
        EditorConsent.mayAsk(answerable: answerable, openingUp: openingUp, lessonUp: lessonUp,
                             screenClear: screenClear, justTurnedOn: justTurnedOn)
    }

    func testItAsksOnceNothingElseIsUp() {
        XCTAssertTrue(mayAsk())
    }

    func testItWaitsUntilTheKeysCanAnswerIt() {
        XCTAssertFalse(mayAsk(answerable: false))
        XCTAssertFalse(mayAsk(answerable: false, justTurnedOn: true))
    }

    func testItNeverCoversAnOpeningOrALesson() {
        XCTAssertFalse(mayAsk(openingUp: true, justTurnedOn: true))
        XCTAssertFalse(mayAsk(lessonUp: true, justTurnedOn: true))
    }

    func testOnlyTurningTheEditorOnByHandTalksOverANote() {
        XCTAssertFalse(mayAsk(screenClear: false))
        XCTAssertTrue(mayAsk(screenClear: false, justTurnedOn: true))
    }
}
