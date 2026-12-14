import Foundation
import LodestarText

public extension Draft {
    enum Target: Hashable, Sendable {
        case noFocus
        case focus(role: String, text: Bool)
        case unknown
    }

    internal static let roleWithoutText: Set<String> = ["AXList", "AXOutline", "AXTable", "AXBrowser", "AXImage"]

    static func pastes(into target: Target) -> Bool {
        switch target {
        case .noFocus: false
        case .unknown: true
        case let .focus(role, text): text || !roleWithoutText.contains(role)
        }
    }
}
