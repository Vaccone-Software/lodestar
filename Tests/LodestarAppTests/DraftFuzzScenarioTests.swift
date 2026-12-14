@testable import lodestar
@testable import LodestarDraft
@testable import LodestarText
import XCTest

final class DraftFuzzScenarioTests: XCTestCase {
    func testSeededStormThroughTheRealDraft() {
        let stage = Stage()
        var state: UInt64 = 0xC0FFEE
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % bound
        }
        let keys = Array("abcdefghijklmnopqrstuvwxyz0123456789;,./'-=[]\\`").map(String.init)
            + ["space", "escape", "delete", "left", "right", "up", "down", "return"]
        stage.lode(".")
        stage.speech.settle("the quick brown fox jumps over the lazy dog and keeps going until the panel wraps this line at least once")
        for turn in 0 ..< 400 {
            if !stage.draft.isOpen {
                stage.lode(".")
                stage.speech.settle("fresh words after a close on turn \(turn)")
            }
            let key = keys[next(keys.count)]
            _ = stage.press(key, shift: next(4) == 0)
            let buffer = stage.draft.buffer
            XCTAssertTrue((0 ... buffer.count).contains(buffer.cursor),
                          "cursor \(buffer.cursor) outside bounds on turn \(turn) after \(key)")
        }
    }
}
