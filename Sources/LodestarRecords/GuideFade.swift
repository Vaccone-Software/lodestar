import Foundation
import Stoic
import StoicTime

public struct GuideFade: Equatable {
    public static let maxSeconds: TimeInterval = 2.0
    public static let minimumDelay: TimeInterval = 0.2
    public static let stumbleHold: TimeInterval = 3600
    public static let decayHorizon: TimeInterval = 28 * 86400

    private var stumbles: [String: Date] = [:]

    public init() {}

    public mutating func stumbled(prefix: [String], at now: Date = Moment.now.date) {
        stumbles[Observations.key(prefix)] = now
        if stumbles.count > 64 {
            let cutoff = now.addingTimeInterval(-Self.stumbleHold)
            stumbles = stumbles.filter { $0.value >= cutoff }
        }
    }

    public func delay(prefix: [String], leaves: [[String]],
                      observations: Observations, now: Date = Moment.now.date) -> TimeInterval
    {
        guard !prefix.isEmpty, !leaves.isEmpty else { return 0 }
        for depth in 0 ... prefix.count {
            let key = Observations.key(Array(prefix.prefix(depth)))
            if let at = stumbles[key], now.timeIntervalSince(at) < Self.stumbleHold {
                return 0
            }
        }
        var weakest = 1.0
        for chain in leaves {
            let record = observations.addresses[Observations.key(chain)]
            let samples = record?.trigger.n ?? 0
            var strength = Double(samples) / Double(Coach.bentCompletions)
            if let last = record?.lastUsed, last != .distantPast {
                let idle = now.timeIntervalSince(last) - Self.decayHorizon
                if idle > 0 {
                    strength *= max(0, 1 - idle / Self.decayHorizon)
                }
            }
            weakest = min(weakest, strength)
        }
        let delay = Self.maxSeconds * weakest
        return delay >= Self.minimumDelay ? delay : 0
    }
}
