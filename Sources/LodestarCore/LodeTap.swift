import Foundation

public struct LodeTapDetector: Equatable {
    public static let maxHold: TimeInterval = 0.35
    public static let window: TimeInterval = 0.5

    private var downAt: TimeInterval?
    private var poisoned = false
    private var lastTapAt: TimeInterval?
    public private(set) var justTapped = false

    public init() {}

    public mutating func keyDown() {
        poisoned = true
        lastTapAt = nil
        justTapped = false
    }

    public mutating func lodeChanged(held: Bool, at now: TimeInterval) -> Bool {
        justTapped = false
        if held {
            if downAt == nil {
                downAt = now
                poisoned = false
            }
            return false
        }
        guard let pressed = downAt else { return false }
        downAt = nil
        guard !poisoned, now - pressed < Self.maxHold else {
            lastTapAt = nil
            return false
        }
        if let last = lastTapAt, now - last < Self.window {
            lastTapAt = nil
            return true
        }
        lastTapAt = now
        justTapped = true
        return false
    }
}
