import Foundation

extension Draft {
    public enum Target: Hashable, Sendable {
        case noFocus
        case focus(role: String, text: Bool)
        case unknown
    }

    static let roleWithoutText: Set<String> = ["AXList", "AXOutline", "AXTable", "AXBrowser", "AXImage"]

    public static func pastes(into target: Target) -> Bool {
        switch target {
        case .noFocus: return false
        case .unknown: return true
        case .focus(let role, let text): return text || !roleWithoutText.contains(role)
        }
    }
}
