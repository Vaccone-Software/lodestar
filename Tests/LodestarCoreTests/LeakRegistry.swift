import XCTest
@testable import LodestarCore

enum LeakRegistry {
    static let watched: [Watched] = LeakGuard.core

    static func pinEnvironment() {}

    static func installFixtures() {
        CommonWords.frequentListURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("packaging/common-words.txt")
    }
}
