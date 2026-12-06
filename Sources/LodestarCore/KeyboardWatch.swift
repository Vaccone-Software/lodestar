import Foundation

public struct KeyboardWatch: Equatable {
    private var drawn: [String]?

    public init() {}

    public var isWatching: Bool {
        drawn != nil
    }

    public mutating func drew(_ ids: [String]) {
        drawn = ids
    }

    public mutating func stopped() {
        drawn = nil
    }

    public mutating func shouldRedraw(_ ids: [String]) -> Bool {
        guard let drawn, ids != drawn else { return false }
        self.drawn = ids
        return true
    }
}
