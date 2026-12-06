import Foundation

public struct ModelHold: Sendable {
    public static let quiet: TimeInterval = 5 * 60
    public static let longest: TimeInterval = 30 * 60

    private var pressedAt: Date?

    public init() {}

    public mutating func pressed(at now: Date) {
        pressedAt = now
    }

    public func holds(at now: Date, level: @autoclosure () -> MemoryLevel) -> Bool {
        guard let pressedAt else { return false }
        let since = now.timeIntervalSince(pressedAt)
        if since >= Self.longest {
            return false
        }
        return since < Self.quiet || level() != .normal
    }
}
