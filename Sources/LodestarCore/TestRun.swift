import Foundation

public enum TestRun {
    /// xcrun xctest sets no environment flag, so the XCTest class is checked too.
    public static let active: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil || env["SWIFT_TESTING_ENABLED"] != nil
            || NSClassFromString("XCTestCase") != nil
    }()

    public static let home: URL = {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-test-home-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        // stoic:allow(discarded-try): this initializer runs inside Paths' own (Paths.home reads it) and the log is built from Paths.data, so a log line from here would wait on the initializer it is inside; a home that could not be made makes Paths.prepare's createDirectory fail as well, and that one logs.
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
}
