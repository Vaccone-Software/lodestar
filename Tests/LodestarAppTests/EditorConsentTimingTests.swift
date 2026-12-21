@testable import LodestarEditor
import XCTest

final class EditorConsentTimingTests: XCTestCase {
    private func mayAsk(answerable: Bool = true, openingUp: Bool = false, lessonUp: Bool = false,
                        screenClear: Bool = true, wanted: Bool = false) -> Bool
    {
        EditorConsent.mayAsk(answerable: answerable, openingUp: openingUp, lessonUp: lessonUp,
                             screenClear: screenClear, wanted: wanted)
    }

    func testItAsksOnceNothingElseIsUp() {
        XCTAssertTrue(mayAsk())
    }

    func testItWaitsUntilTheKeysCanAnswerIt() {
        XCTAssertFalse(mayAsk(answerable: false))
        XCTAssertFalse(mayAsk(answerable: false, wanted: true))
    }

    func testItNeverCoversAnOpeningOrALesson() {
        XCTAssertFalse(mayAsk(openingUp: true, wanted: true))
        XCTAssertFalse(mayAsk(lessonUp: true, wanted: true))
    }

    func testOnlySomeoneWhoWantsTheEditorIsAskedOverANote() {
        XCTAssertFalse(mayAsk(screenClear: false))
        XCTAssertTrue(mayAsk(screenClear: false, wanted: true))
    }
}
