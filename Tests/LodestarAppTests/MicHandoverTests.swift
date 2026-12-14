import AVFoundation
@testable import lodestar
@testable import LodestarDraft
import XCTest

final class MicHandoverTests: XCTestCase {
    private func buffer(_ tag: Float, voiced: Bool) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160)!
        buffer.frameLength = 160
        for i in 0 ..< 160 {
            buffer.floatChannelData![0][i] = voiced ? (i == 0 ? tag : 0.05) : 0
        }
        return buffer
    }

    private func tag(_ buffer: AVAudioPCMBuffer) -> Float {
        buffer.floatChannelData![0][0]
    }

    func testWithoutABridgeTheHeadsetIsHeardSilenceAndAll() {
        var heard: [Float] = []
        let gate = Handover { heard.append(self.tag($0)) }
        gate.fromHeadset(buffer(0, voiced: false))
        gate.fromHeadset(buffer(2, voiced: true))
        XCTAssertEqual(heard, [0, 2], "as it always was")
    }

    func testTheBridgeIsHeardUntilTheHeadsetHasAVoice() {
        var heard: [Float] = []
        var handovers = 0
        let gate = Handover { heard.append(self.tag($0)) }
        gate.onHandover = { _ in handovers += 1 }
        gate.openBridge()
        gate.fromBridge(buffer(1, voiced: true))
        gate.fromHeadset(buffer(0, voiced: false))
        gate.fromBridge(buffer(3, voiced: true))
        gate.fromHeadset(buffer(5, voiced: true))
        gate.fromBridge(buffer(7, voiced: true))
        gate.fromHeadset(buffer(0, voiced: false))
        XCTAssertEqual(heard, [1, 3, 5, 0])
        XCTAssertEqual(handovers, 1)
    }

    func testABridgeOpenedLateStandsInForNothing() {
        var heard: [Float] = []
        let gate = Handover { heard.append(self.tag($0)) }
        gate.fromHeadset(buffer(2, voiced: true))
        gate.openBridge()
        gate.fromBridge(buffer(9, voiced: true))
        XCTAssertEqual(heard, [2])
    }

    func testARetriedHeadsetFallsBackToTheBridgeUntilItHasAVoiceAgain() {
        var heard: [Float] = []
        let gate = Handover { heard.append(self.tag($0)) }
        gate.openBridge()
        gate.fromHeadset(buffer(2, voiced: true))
        gate.fromBridge(buffer(9, voiced: true))
        gate.bridgeAgain()
        gate.fromBridge(buffer(4, voiced: true))
        gate.fromHeadset(buffer(0, voiced: false))
        gate.fromHeadset(buffer(6, voiced: true))
        gate.fromBridge(buffer(9, voiced: true))
        gate.fromHeadset(buffer(0, voiced: false))
        XCTAssertEqual(heard, [2, 4, 6, 0])
    }

    func testAHeadsetThatStaysSilentNeverCutsTheBridge() {
        var heard: [Float] = []
        var handovers = 0
        let gate = Handover { heard.append(self.tag($0)) }
        gate.onHandover = { _ in handovers += 1 }
        gate.openBridge()
        for i in 1 ... 5 {
            gate.fromHeadset(buffer(0, voiced: false))
            gate.fromBridge(buffer(Float(i), voiced: true))
        }
        XCTAssertEqual(heard, [1, 2, 3, 4, 5])
        XCTAssertEqual(handovers, 0)
    }

    func testWhatStandsWhenTheHeadsetGivesUp() {
        let none = Handover { _ in }
        XCTAssertEqual(none.standing, .nothing, "no bridge, no buffer")

        let bridged = Handover { _ in }
        bridged.openBridge()
        bridged.fromHeadset(buffer(0, voiced: false))
        XCTAssertEqual(bridged.standing, .bridge, "a silent link is not a takeover")

        let handed = Handover { _ in }
        handed.openBridge()
        handed.fromHeadset(buffer(2, voiced: true))
        XCTAssertEqual(handed.standing, .headset)
        handed.bridgeAgain()
        XCTAssertEqual(handed.standing, .nothing, "the bridge was let go at the handover and is gone")

        let headsetOnly = Handover { _ in }
        headsetOnly.fromHeadset(buffer(0, voiced: false))
        XCTAssertEqual(headsetOnly.standing, .headset, "without a bridge any buffer is the headset heard")
    }
}
