import Foundation

public enum Presence {
    public static let microphoneCeiling: TimeInterval = 4 * 3600

    public static func microphoneHolds(openSince: Date?, now: Date) -> Bool {
        guard let openSince else { return false }
        return now.timeIntervalSince(openSince) <= microphoneCeiling
    }
}
