import AVFoundation
@testable import lodestar
@testable import LodestarDraft
import XCTest

final class DeafEngineTests: XCTestCase {
    private let reading: (rate: Double, channels: UInt32) = (16000, 1)
    private let device: AudioDeviceID = 42

    private func stale(deaf: Bool = false, attempt: Int = 0,
                       builtFor: AudioDeviceID? = 42, target: AudioDeviceID? = 42,
                       now: (rate: Double, channels: UInt32)? = (16000, 1),
                       built: (rate: Double, channels: UInt32)? = (16000, 1),
                       hasEngine: Bool = true) -> Bool
    {
        AudioInput.engineIsStale(hasEngine: hasEngine, builtFor: builtFor, target: target,
                                 attempt: attempt, deaf: deaf, nowReading: now, builtReading: built)
    }

    func testADeafEngineIsStaleEvenWhenNothingElseIs() {
        XCTAssertFalse(stale(), "same device, same format, first attempt: the warm engine serves")
        XCTAssertTrue(stale(deaf: true),
                      "and the same engine, having heard nothing, does not")
    }

    func testTheWarmEngineIsKept() {
        XCTAssertFalse(stale())
    }

    func testTheReasonsItWasAlreadyReplaced() {
        XCTAssertTrue(stale(hasEngine: false), "there is none")
        XCTAssertTrue(stale(attempt: 1), "the last start failed")
        XCTAssertTrue(stale(builtFor: 42, target: 7), "a different device")
        XCTAssertTrue(stale(now: (48000, 1)), "the same device at a new sample rate")
        XCTAssertTrue(stale(now: (16000, 2)), "or a new channel count")
    }

    func testAnUnreadableFormatIsStale() {
        XCTAssertTrue(stale(now: nil))
        XCTAssertTrue(stale(built: nil))
    }

    func testTheDeafnessWindowIsSane() {
        XCTAssertGreaterThan(AudioInput.deafnessSeconds, 0.5,
                             "long enough that a slow first buffer is not called deafness")
        XCTAssertLessThan(AudioInput.deafnessSeconds, DraftController.listenWatchdogSeconds,
                          "and short enough to rebuild before the draft gives up on the session")
    }

    func testARadioIsGivenLongerBeforeItIsCalledDeaf() {
        XCTAssertEqual(AudioInput.deafnessWindow(bluetooth: false), AudioInput.deafnessSeconds)
        XCTAssertGreaterThan(AudioInput.deafnessWindow(bluetooth: true), 3,
                             "a cold hands-free link needs the room")
        XCTAssertLessThan(AudioInput.deafnessWindow(bluetooth: true), DraftController.listenWatchdogSeconds,
                          "and the draft must still outlast the watch")
    }

    func testATimedOutStartProvesNothingAboutTheDevice() {
        let window = AudioInput.deafnessSeconds
        XCTAssertFalse(AudioInput.indicts(ranFor: nil, signalled: false, window: window),
                       "the engine never ran")
        XCTAssertFalse(AudioInput.indicts(ranFor: window * 0.5, signalled: false, window: window),
                       "stopped before the window closed")
        XCTAssertTrue(AudioInput.indicts(ranFor: window, signalled: false, window: window),
                      "ran the whole window and heard nothing")
        XCTAssertFalse(AudioInput.indicts(ranFor: window * 10, signalled: true, window: window),
                       "anything heard clears the device, however long it ran")
    }

    func testANamedInputIsReadNotRedirected() {
        let headset: AudioDeviceID = 7, builtIn: AudioDeviceID = 42
        XCTAssertEqual(AudioInput.choose(wanted: headset, systemDefault: builtIn,
                                         writtenOff: [headset], builtIn: builtIn), .device(headset),
                       "written off or not, the name is the instruction")
        XCTAssertEqual(AudioInput.choose(wanted: nil, systemDefault: headset,
                                         writtenOff: [headset], builtIn: builtIn), .device(builtIn),
                       "the default, written off, is read elsewhere")
        XCTAssertEqual(AudioInput.choose(wanted: nil, systemDefault: headset,
                                         writtenOff: [], builtIn: builtIn), .device(headset),
                       "and followed while it hears")
        XCTAssertEqual(AudioInput.choose(wanted: nil, systemDefault: headset,
                                         writtenOff: [headset, builtIn], builtIn: builtIn), .device(headset),
                       "with nowhere better to go, the default is still the default")
        XCTAssertEqual(AudioInput.choose(wanted: nil, systemDefault: nil,
                                         writtenOff: [], builtIn: builtIn), .device(builtIn),
                       "no default at all: the Mac's own")
    }

    func testAClosedLidTakesTheMacsMicrophoneOutOfTheRunning() {
        let headset: AudioDeviceID = 7, builtIn: AudioDeviceID = 42
        XCTAssertEqual(AudioInput.choose(wanted: nil, systemDefault: builtIn, writtenOff: [],
                                         builtIn: builtIn, lidClosed: true, headset: headset),
                       .device(headset), "the default is the Mac's own and the lid is closed: the headset")
        XCTAssertEqual(AudioInput.choose(wanted: nil, systemDefault: builtIn, writtenOff: [],
                                         builtIn: builtIn, lidClosed: true, headset: nil),
                       .off(AudioInput.lidClosedWhy), "no headset: the reason, not a silence")
        XCTAssertEqual(AudioInput.choose(wanted: nil, systemDefault: headset, writtenOff: [headset],
                                         builtIn: builtIn, lidClosed: true, headset: nil),
                       .off(AudioInput.lidClosedWhy), "the fallback is never the microphone the lid switched off")
        XCTAssertEqual(AudioInput.choose(wanted: builtIn, systemDefault: builtIn, writtenOff: [],
                                         builtIn: builtIn, lidClosed: true, headset: headset),
                       .off(AudioInput.lidClosedWhy), "named or not, a closed lid is a fact about the hardware")
        XCTAssertEqual(AudioInput.choose(wanted: headset, systemDefault: builtIn, writtenOff: [],
                                         builtIn: builtIn, lidClosed: true, headset: headset),
                       .device(headset), "a named headset is read")
        XCTAssertEqual(AudioInput.choose(wanted: nil, systemDefault: headset, writtenOff: [],
                                         builtIn: builtIn, lidClosed: true, headset: headset),
                       .device(headset), "a headset default is followed as before")
        XCTAssertEqual(AudioInput.choose(wanted: nil, systemDefault: builtIn, writtenOff: [],
                                         builtIn: builtIn, lidClosed: false, headset: headset),
                       .device(builtIn), "lid open: the default is the default")
        XCTAssertFalse(AudioInput.lidClosedWhy.contains("—"), "the voice: no dashes")
    }

    func testTheWriteOffEndsWhenTheInputsChange() {
        XCTAssertTrue(AudioInput.writeOffHolds(roster: [1, 2], chargedUnder: [1, 2]))
        XCTAssertFalse(AudioInput.writeOffHolds(roster: [1, 2, 3], chargedUnder: [1, 2]), "a headset arrived")
        XCTAssertFalse(AudioInput.writeOffHolds(roster: [1], chargedUnder: [1, 2]), "or a dock left")
        XCTAssertEqual(AudioInput.windowsToWriteOff, 2,
                       "once is an engine that may have been born deaf; twice is the device")
    }

    func testSilenceIsExactZerosAndARoomIsNot() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let zeros = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        zeros.frameLength = 1024
        XCTAssertFalse(AudioInput.hasSignal(zeros), "a lid-closed microphone")
        let room = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        room.frameLength = 1024
        for i in 0 ..< 1024 {
            room.floatChannelData?[0][i] = (i % 2 == 0 ? 1 : -1) * 0.0001
        }
        XCTAssertTrue(AudioInput.hasSignal(room), "the quietest live room")
        let empty = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        XCTAssertFalse(AudioInput.hasSignal(empty), "no frames is no signal")
    }
}
