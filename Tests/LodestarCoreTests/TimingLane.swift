import XCTest

enum TimingLane {
    static func require() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["CI"] != nil,
                      "a real-time property: it runs at the desk, where the time is the test's own")
    }
}
