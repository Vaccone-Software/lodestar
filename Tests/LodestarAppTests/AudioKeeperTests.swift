import AVFoundation
import CoreAudio
@testable import lodestar
@testable import LodestarDraft
@testable import LodestarShell
import XCTest

final class AudioKeeperTests: XCTestCase {
    private static let builtIn: AudioDeviceID = 1
    private static let headset: AudioDeviceID = 2
    private static let dock: AudioDeviceID = 3
    private static let usb: AudioDeviceID = 4

    static func buffer(live: Bool) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        buffer.frameLength = 1024
        if live {
            for i in 0 ..< 1024 {
                buffer.floatChannelData![0][i] = (i % 2 == 0 ? 1 : -1) * 0.0001
            }
        }
        return buffer
    }

    private final class Ears {
        var keeper = AudioKeeper()
        let clock = VirtualClock()
        var machine = AudioKeeper.Machine(devices: [builtIn, headset, dock], systemDefault: dock,
                                          builtIn: builtIn, lidClosed: false, isBluetooth: { $0 == headset })
        private(set) var reading: AudioDeviceID?
        private(set) var rebuilt = 0
        private(set) var gaveUp = false
        private(set) var charges: [AudioKeeper.Charge] = []
        private(set) var heard: [AudioDeviceID] = []
        private var signalled = false
        private var generation = 0
        private var inFlight: AudioDeviceID??
        private var running = false

        var window: TimeInterval {
            AudioInput.deafnessWindow(bluetooth: reading.map(machine.isBluetooth) ?? false)
        }

        @discardableResult
        func start(named: AudioDeviceID? = nil) -> AudioInput.Choice {
            keeper.sessionBegan()
            return startNow(named: named)
        }

        @discardableResult
        private func startNow(named: AudioDeviceID?) -> AudioInput.Choice {
            stop()
            inFlight = .some(named)
            signalled = false
            let choice = keeper.choose(wanted: named, on: machine).choice
            guard case let .device(device) = choice else { return choice }
            reading = device
            running = true
            generation += 1
            keeper.started(running: true, at: clock.now)
            watch(generation: generation)
            return choice
        }

        private func watch(generation: Int) {
            let window = window
            clock.clock.after(window, DispatchWorkItem { [weak self] in
                guard let self else { return }
                let watching = self.generation == generation && inFlight != nil && running
                guard case let .rebuild(charge) = keeper.windowClosed(
                    watching: watching, signalled: watching && signalled, device: reading,
                    roster: { Set(self.machine.devices) },
                ) else { return }
                if let charge {
                    charges.append(charge)
                }
                rebuild()
            })
        }

        private func rebuild() {
            guard let named = inFlight else { return }
            guard keeper.mayRebuild() else { gaveUp = true; return }
            rebuilt += 1
            startNow(named: named)
        }

        func deliver(live: Bool) {
            guard running, let reading else { return }
            if !signalled, AudioInput.hasSignal(AudioKeeperTests.buffer(live: live)) {
                signalled = true
            }
            heard.append(reading)
        }

        var live: Set<AudioDeviceID> = []

        func run(_ seconds: TimeInterval) {
            let end = clock.now.addingTimeInterval(seconds)
            while clock.now < end {
                deliver(live: reading.map(live.contains) ?? false)
                clock.advance(by: min(0.064, end.timeIntervalSince(clock.now)))
            }
        }

        func wait(_ seconds: TimeInterval) {
            clock.advance(by: seconds)
        }

        func stop() {
            if let charge = keeper.stopped(at: clock.now, inFlight: inFlight != nil, hasEngine: reading != nil,
                                           signalled: { self.signalled }, window: { self.window },
                                           device: reading, roster: { Set(self.machine.devices) })
            {
                charges.append(charge)
            }
            inFlight = nil
            running = false
        }
    }

    func testZerosThroughTheWindowRebuildTheEngineMidSession() {
        let ears = Ears()
        ears.live = [Self.builtIn]
        ears.start()
        ears.run(1.4)
        XCTAssertEqual(ears.rebuilt, 0, "inside the window, silence is a pause")
        ears.run(0.2)
        XCTAssertEqual(ears.rebuilt, 1, "past it, the engine is rebuilt")
        XCTAssertEqual(Set(ears.charges.map(\.device)), [Self.dock], "the device that ran it is charged")
        XCTAssertFalse(ears.keeper.deaf, "the rebuilt engine started clean, and is believed")
        let before = ears.heard.count
        ears.run(1.0)
        XCTAssertGreaterThan(ears.heard.count, before, "the session's sink still hears")
    }

    func testOneSilentWindowIsChargedOnce() {
        let ears = Ears()
        ears.start()
        ears.run(1.6)
        XCTAssertEqual(ears.charges.map(\.windows), [1], "one window, one charge")
        XCTAssertEqual(ears.reading, Self.dock, "the rebuild gives the device another engine")
    }

    func testAnEngineThatDeliversNothingIsDeafToo() {
        let ears = Ears()
        ears.start()
        ears.wait(AudioInput.deafnessSeconds)
        XCTAssertEqual(ears.rebuilt, 1)
    }

    func testOneLiveBufferKeepsTheEngine() {
        let ears = Ears()
        ears.start()
        ears.run(0.5)
        ears.deliver(live: true)
        ears.run(3)
        ears.stop()
        XCTAssertEqual(ears.rebuilt, 0)
        XCTAssertTrue(ears.charges.isEmpty)
    }

    func testARadioIsGivenFourSecondsBeforeItIsCalledDeaf() {
        let ears = Ears()
        ears.machine.systemDefault = Self.headset
        ears.start()
        XCTAssertEqual(ears.reading, Self.headset)
        ears.run(2)
        XCTAssertEqual(ears.rebuilt, 0, "the link is still coming up")
        ears.run(2.1)
        XCTAssertEqual(ears.rebuilt, 1, "silent past four seconds is the radio")
    }

    func testAWatchForAnEngineGoneByNeverActs() {
        let ears = Ears()
        ears.start()
        ears.run(1)
        ears.stop()
        ears.wait(5)
        XCTAssertEqual(ears.rebuilt, 0)
        XCTAssertTrue(ears.charges.isEmpty, "stopped inside the window: nothing charged either")
    }

    func testTheRebuildsASessionMaySpendAreBounded() {
        let ears = Ears()
        ears.machine.devices = [Self.builtIn, Self.dock]
        ears.machine.builtIn = nil
        ears.start()
        ears.wait(20)
        XCTAssertEqual(ears.rebuilt, AudioInput.rebuildCap)
        XCTAssertTrue(ears.gaveUp, "and then it stops trying")
        ears.stop()
        ears.start()
        ears.wait(AudioInput.deafnessSeconds)
        XCTAssertEqual(ears.rebuilt, AudioInput.rebuildCap + 1, "a new session's budget is whole again")
    }

    func testASilentDefaultIsWrittenOffAndTheMacsMicrophoneHeard() {
        let ears = Ears()
        ears.live = [Self.builtIn]
        ears.start()
        ears.run(3.2)
        XCTAssertEqual(ears.charges.last?.device, Self.dock)
        XCTAssertEqual(ears.charges.last?.writtenOff, true)
        XCTAssertEqual(ears.reading, Self.builtIn, "the rebuild reads the default elsewhere")
        ears.run(1)
        ears.stop()
        XCTAssertEqual(ears.charges.map(\.device).filter { $0 == Self.builtIn }, [], "a heard device is never charged")
        XCTAssertEqual(ears.start(), .device(Self.builtIn), "and so does the next draft")
    }

    func testTwoSilentWindowsWriteTheDefaultOff() {
        let ears = Ears()
        ears.live = [Self.builtIn]
        ears.start()
        ears.run(1.6)
        XCTAssertEqual(ears.reading, Self.dock, "the first rebuild gives the device another engine")
        ears.run(1.6)
        XCTAssertEqual(ears.charges.map(\.windows), [1, 2])
    }

    func testANewSetOfInputsForgetsTheSilence() {
        let ears = Ears()
        ears.live = [Self.builtIn]
        ears.start()
        ears.run(3.2)
        ears.stop()
        XCTAssertEqual(ears.start(), .device(Self.builtIn), "written off")
        ears.stop()
        ears.machine.devices.append(Self.usb)
        let (choice, forgotten) = ears.keeper.choose(wanted: nil, on: ears.machine)
        XCTAssertEqual(choice, .device(Self.dock), "a device arrived: the default is the default again")
        XCTAssertEqual(forgotten, 1, "one device's silence forgotten, and said so")
        XCTAssertNil(ears.keeper.choose(wanted: nil, on: ears.machine).forgotten, "said once")
    }

    func testANamedInputIsReadEvenWrittenOff() {
        let ears = Ears()
        ears.start()
        ears.run(3.2)
        ears.stop()
        XCTAssertEqual(ears.start(named: Self.dock), .device(Self.dock))
    }

    func testAClosedLidNeverFallsBackToTheMacsMicrophone() {
        let ears = Ears()
        ears.machine.devices = [Self.builtIn, Self.dock]
        ears.start()
        ears.run(3.2)
        ears.stop()
        ears.machine.lidClosed = true
        XCTAssertEqual(ears.start(), .off(AudioInput.lidClosedWhy))
    }

    func testAWholeSilentSessionIndictsTheEngineAndTheDevice() throws {
        var keeper = AudioKeeper()
        let start = Date()
        keeper.started(running: true, at: start)
        let charge = try XCTUnwrap(keeper.stopped(
            at: start.addingTimeInterval(1.6), inFlight: true, hasEngine: true, signalled: { false },
            window: { AudioInput.deafnessSeconds }, device: Self.dock, roster: { [Self.dock] },
        ))
        XCTAssertEqual(charge.windows, 1)
        XCTAssertTrue(keeper.deaf)
        XCTAssertTrue(AudioInput.engineIsStale(hasEngine: true, builtFor: Self.dock, target: Self.dock,
                                               attempt: 0, deaf: keeper.deaf, nowReading: (16000, 1),
                                               builtReading: (16000, 1)),
                      "the next start builds a new engine")
        keeper.started(running: true, at: start.addingTimeInterval(2))
        XCTAssertFalse(keeper.deaf, "which, started clean, is believed")
    }

    func testAStopInsideTheWindowIndictsNothing() {
        var keeper = AudioKeeper()
        let start = Date()
        keeper.started(running: true, at: start)
        XCTAssertNil(keeper.stopped(at: start.addingTimeInterval(0.8), inFlight: true, hasEngine: true,
                                    signalled: { false }, window: { AudioInput.deafnessSeconds },
                                    device: Self.dock, roster: { [Self.dock] }))
        XCTAssertFalse(keeper.deaf)
        XCTAssertTrue(keeper.silentWindows.isEmpty)
    }

    func testAHeardOrNeverRunSessionIndictsNothing() {
        var keeper = AudioKeeper()
        let start = Date()
        keeper.started(running: true, at: start)
        XCTAssertNil(keeper.stopped(at: start.addingTimeInterval(60), inFlight: true, hasEngine: true,
                                    signalled: { true }, window: { AudioInput.deafnessSeconds },
                                    device: Self.dock, roster: { [Self.dock] }))
        keeper.started(running: false, at: start)
        XCTAssertNil(keeper.stopped(at: start.addingTimeInterval(60), inFlight: true, hasEngine: true,
                                    signalled: { false }, window: { AudioInput.deafnessSeconds },
                                    device: Self.dock, roster: { [Self.dock] }))
        XCTAssertFalse(keeper.deaf)
    }

    func testAnOrdinaryStopAsksTheMachineNothing() {
        var keeper = AudioKeeper()
        let start = Date()
        keeper.started(running: true, at: start)
        var asked = 0
        _ = keeper.stopped(at: start.addingTimeInterval(5), inFlight: true, hasEngine: true,
                           signalled: { true }, window: { asked += 1; return 1.5 }, device: Self.dock,
                           roster: { asked += 1; return [] })
        XCTAssertEqual(asked, 1, "the window, to judge the run; never the roster")
    }

    func testAPausedInputIsNeverChargedForTheSilenceOfItsPause() {
        var keeper = AudioKeeper()
        let start = Date()
        keeper.started(running: true, at: start)
        keeper.pause()
        XCTAssertNil(keeper.stopped(at: start.addingTimeInterval(60), inFlight: true, hasEngine: true,
                                    signalled: { false }, window: { AudioInput.radioDeafnessSeconds },
                                    device: Self.headset, roster: { [Self.headset] }))
        XCTAssertFalse(keeper.deaf)
        XCTAssertTrue(keeper.silentWindows.isEmpty)
    }

    func testAChangeWhilePausedWaitsForTheResume() {
        var keeper = AudioKeeper()
        keeper.started(running: true, at: Date())
        XCTAssertTrue(keeper.changed(), "running: restart at once")
        keeper.pause()
        XCTAssertFalse(keeper.changed(), "paused: the microphone stays off")
        XCTAssertTrue(keeper.resume(), "and the resume owes the restart")
        XCTAssertFalse(keeper.resume(), "once")
    }

    func testOnlyACleanStartLiftsTheDeafVerdict() {
        var keeper = AudioKeeper()
        let start = Date()
        keeper.started(running: true, at: start)
        _ = keeper.windowClosed(watching: true, signalled: false, device: Self.dock, roster: { [Self.dock] })
        XCTAssertTrue(keeper.deaf)
        keeper.ran(running: true, at: start.addingTimeInterval(2))
        XCTAssertTrue(keeper.deaf)
        XCTAssertEqual(keeper.runningSince, start.addingTimeInterval(2))
        keeper.started(running: true, at: start.addingTimeInterval(3))
        XCTAssertFalse(keeper.deaf)
    }
}
