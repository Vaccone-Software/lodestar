import Metal
import XCTest

enum TimingLane {
    static func require() throws {
        try XCTSkipIf(onCI, "a real-time property: it runs at the desk, where the time is the test's own")
    }

    static func requireGPU() throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil || onCI,
                      "needs a GPU, which a hosted runner does not have")
    }

    private static var onCI: Bool {
        ProcessInfo.processInfo.environment["CI"] != nil
    }
}
