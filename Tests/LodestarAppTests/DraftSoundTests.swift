import XCTest
@testable import lodestar
@testable import LodestarCore

/// The draft's two notes: one when the microphone is live, one when the
/// words land, and neither when nothing happened.
final class DraftSoundTests: XCTestCase {
    private var heard: [Sounds.Cue] = []

    override func setUp() {
        heard = []
        setOverride(\Sounds.Type.play, to: { [unowned self] cue in self.heard.append(cue) })
    }

    func testAliveMicrophonePlaysOnceAndTheLandingAnswersIt() {
        let stage = Stage()
        stage.lode(".")
        XCTAssertEqual(heard, [], "the engine reporting ready is not the microphone being live")
        stage.speech.alive()
        XCTAssertEqual(heard, [.listening])
        stage.speech.alive()
        XCTAssertEqual(heard, [.listening], "once a session")
        stage.speech.settle("Hello")
        stage.press("return")
        XCTAssertEqual(heard, [.listening, .landed])
        XCTAssertFalse(stage.draft.isOpen)
    }

    /// ⏎ freezes the mic as it stood: a first signal that only arrives
    /// while the last words drain plays no listening note over the landing,
    /// and the landing note answers only a microphone heard before ⏎.
    func testAFirstSignalDuringTheDrainPlaysNothing() {
        let stage = Stage()
        stage.speech.slowToStop = true
        stage.lode(".")
        stage.speech.settle("Hello")
        stage.press("return")
        XCTAssertTrue(stage.draft.isOpen, "draining")
        stage.speech.alive()
        XCTAssertEqual(heard, [], "no listening note over the landing")
        stage.speech.finish()
        XCTAssertFalse(stage.draft.isOpen)
        XCTAssertEqual(stage.pasteboard, ["Hello."])
        XCTAssertEqual(heard, [])
    }

    func testADeafMicrophonePlaysNothing() {
        let stage = Stage()
        stage.lode(".")
        stage.press("escape")
        XCTAssertEqual(heard, [], "silence is the message")
    }

    func testCancelAfterAliveIsSilent() {
        let stage = Stage()
        stage.lode(".")
        stage.speech.alive()
        stage.press("escape")
        XCTAssertEqual(heard, [.listening], "no landing note for words that did not land")
    }

    func testTheSwitchSilencesThePairOnly() {
        let stage = Stage()
        stage.draft.sounds = false
        stage.lode(".")
        stage.speech.alive()
        stage.speech.settle("Hello")
        stage.press("return")
        XCTAssertEqual(heard, [])
        XCTAssertEqual(stage.pasteboard, ["Hello."], "the words still land")
    }

    func testTheNotesShipWithTheApp() {
        XCTAssertNotNil(Sounds.url(for: .listening))
        XCTAssertNotNil(Sounds.url(for: .landed))
    }

    func testTheAlertTravelsWithTheAppSoSoundSettingsCanFindIt() {
        XCTAssertNotNil(AlertSound.bundled, "the strike ships, whether or not anything plays it")
    }
}
