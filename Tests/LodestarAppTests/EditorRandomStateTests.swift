@testable import lodestar
@testable import LodestarMLX
import MLX
import XCTest

final class EditorRandomStateTests: XCTestCase {
    private func inUse() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    func testSettlingTheRandomKeyFreesTheChainALoadLeaves() throws {
        try TimingLane.requireGPU()
        MLXLanguageModels.settleRandomState()
        let before = inUse()
        for _ in 0 ..< 5000 {
            _ = MLXRandom.globalState.next()
        }
        let grown = inUse() - before
        XCTAssertGreaterThan(grown, 5 * 1024 * 1024, "the chain is held while nothing evaluates it")
        MLXLanguageModels.settleRandomState()
        XCTAssertLessThan(inUse() - before, grown / 4, "settled, it is let go")
    }
}
