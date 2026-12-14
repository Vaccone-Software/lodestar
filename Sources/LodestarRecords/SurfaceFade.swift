import Foundation
import Stoic
import StoicTime

public struct SurfaceFade: Equatable {
    public static let maxSeconds: TimeInterval = GuideFade.maxSeconds
    public static let minimumDelay: TimeInterval = GuideFade.minimumDelay
    public static let bentUses = 30
    public static let stumbleHold: TimeInterval = GuideFade.stumbleHold
    public static let decayHorizon: TimeInterval = GuideFade.decayHorizon

    private var stumbles: [String: Date] = [:]

    public init() {}

    public mutating func stumbled(surface: String, at now: Date = Moment.now.date) {
        stumbles[surface] = now
    }

    public func delay(surface: String, observations: Observations,
                      now: Date = Moment.now.date) -> TimeInterval
    {
        if let at = stumbles[surface], now.timeIntervalSince(at) < Self.stumbleHold {
            return 0
        }
        let uses = observations.verbs[surface] ?? 0
        var strength = min(1.0, Double(uses) / Double(Self.bentUses))
        if let last = observations.verbsLastUsed?[surface] {
            let idle = now.timeIntervalSince(last) - Self.decayHorizon
            if idle > 0 {
                strength *= max(0, 1 - idle / Self.decayHorizon)
            }
        }
        let delay = Self.maxSeconds * strength
        return delay >= Self.minimumDelay ? delay : 0
    }
}
