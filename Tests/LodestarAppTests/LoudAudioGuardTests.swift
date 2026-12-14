import AppKit
@testable import lodestar
@testable import LodestarConfig
import Synchronization
import XCTest

final class LoudAudioGuardTests: XCTestCase {
    private let ceiling: Float = 13.0 / 40

    private func key(_ code: Int, down: Bool = true, fine: Bool = false) throws -> CGEvent {
        let state = down ? 0xA : 0xB
        var flags = NSEvent.ModifierFlags(rawValue: UInt(state << 8))
        if fine {
            flags.formUnion([.option, .shift])
        }
        return try XCTUnwrap(NSEvent.otherEvent(
            with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, subtype: 8, data1: (code << 16) | (state << 8), data2: -1,
        )?.cgEvent)
    }

    private func swallowed(_ guardian: LoudAudioGuard, _ event: CGEvent) -> Bool {
        guardian.handle(CGEventType(rawValue: 14)!, event) == nil
    }

    func testATestRunNeverHoldsTheVolume() {
        let guardian = LoudAudioGuard()
        guardian.configure(level: .standard)
        XCTAssertFalse(guardian.isTapping)
    }

    func testVolumeUpIsSwallowedWhenItsStepWouldCrossTheCeiling() throws {
        let guardian = LoudAudioGuard(live: false)
        guardian.pretendHeld(ceiling: ceiling, volume: 0.3125)
        XCTAssertTrue(try swallowed(guardian, key(LoudAudio.soundUpKey)), "pressed")
        XCTAssertTrue(try swallowed(guardian, key(LoudAudio.soundUpKey, down: false)), "and let go")
    }

    func testVolumeUpUnderTheCeilingPasses() throws {
        let guardian = LoudAudioGuard(live: false)
        guardian.pretendHeld(ceiling: ceiling, volume: 0.25)
        XCTAssertFalse(try swallowed(guardian, key(LoudAudio.soundUpKey)))
    }

    func testAFineStepGetsCloserBeforeItStops() throws {
        let guardian = LoudAudioGuard(live: false)
        guardian.pretendHeld(ceiling: ceiling, volume: 0.296875)
        XCTAssertTrue(try swallowed(guardian, key(LoudAudio.soundUpKey)), "a whole step would cross")
        XCTAssertFalse(try swallowed(guardian, key(LoudAudio.soundUpKey, fine: true)), "a quarter step does not")
    }

    func testVolumeDownAndMuteAlwaysPass() throws {
        let guardian = LoudAudioGuard(live: false)
        guardian.pretendHeld(ceiling: ceiling, volume: 0.9)
        XCTAssertFalse(try swallowed(guardian, key(1)), "volume down")
        XCTAssertFalse(try swallowed(guardian, key(7)), "mute")
    }

    func testTheFirstStoppedPressSaysSoAndTheRestDoNot() throws {
        let guardian = LoudAudioGuard(live: false)
        let heard = Mutex<[LoudAudio.Level]>([])
        guardian.onHeld { level in heard.withLock { $0.append(level) } }
        guardian.pretendHeld(ceiling: ceiling, volume: 0.25, level: .strong)
        XCTAssertFalse(try swallowed(guardian, key(LoudAudio.soundUpKey)))
        XCTAssertEqual(heard.withLock { $0 }, [], "a press that passes says nothing")
        guardian.pretendHeld(ceiling: ceiling, volume: 0.3125, level: .strong)
        for _ in 0 ..< 5 {
            XCTAssertTrue(try swallowed(guardian, key(LoudAudio.soundUpKey)))
        }
        XCTAssertEqual(heard.withLock { $0 }, [.strong], "once")
    }

    func testAReloadOfTheSameLevelDoesNotSayItAgain() throws {
        let guardian = LoudAudioGuard(live: false)
        let heard = Mutex<[LoudAudio.Level]>([])
        guardian.onHeld { level in heard.withLock { $0.append(level) } }
        guardian.pretendHeld(ceiling: ceiling, volume: 0.3125, level: .strong)
        XCTAssertTrue(try swallowed(guardian, key(LoudAudio.soundUpKey)))
        guardian.apply(.strong)
        XCTAssertTrue(try swallowed(guardian, key(LoudAudio.soundUpKey)))
        XCTAssertEqual(heard.withLock { $0 }, [.strong], "once")
    }

    func testAPressShortOfACeilingUnderOneStepIsStillStopped() throws {
        let guardian = LoudAudioGuard(live: false)
        guardian.pretendHeld(ceiling: 0.04, volume: 0)
        XCTAssertTrue(try swallowed(guardian, key(LoudAudio.soundUpKey)), "pressed")
        XCTAssertTrue(try swallowed(guardian, key(LoudAudio.soundUpKey, down: false)), "and let go")
        XCTAssertFalse(guardian.isTapping)
    }

    func testNothingHeldSwallowsNothing() throws {
        let guardian = LoudAudioGuard(live: false)
        guardian.pretendHeld(ceiling: nil, volume: 1)
        XCTAssertFalse(try swallowed(guardian, key(LoudAudio.soundUpKey)), "speakers, or off")
    }
}
