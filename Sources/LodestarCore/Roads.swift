import Foundation

public struct FocusRoads: Equatable {
    public static let window: TimeInterval = 1.5
    public static let cmdTab = "cmd-tab"
    public static let click = "click"
    public static let other = "other"

    private var summonAt = Date.distantPast
    private var summonRoute = ""
    private var summonPulled = false
    private var cmdTabAt = Date.distantPast
    private var clickAt = Date.distantPast

    public init() {}

    public mutating func summoned(via route: Observations.Route, at now: Date) {
        summonAt = now
        summonRoute = route.rawValue
        summonPulled = false
    }

    public mutating func placed(pulled: Bool, at now: Date) {
        summonAt = now
        summonPulled = pulled
    }

    public mutating func cmdTabbed(at now: Date) {
        cmdTabAt = now
    }

    public mutating func clicked(at now: Date) {
        clickAt = now
    }

    public func road(at now: Date) -> String {
        freshest(at: now).road
    }

    public func pulled(at now: Date) -> Bool {
        freshest(at: now).pulled
    }

    private func freshest(at now: Date) -> (road: String, pulled: Bool) {
        func fresh(_ at: Date) -> Bool {
            guard at != .distantPast else { return false }
            let age = now.timeIntervalSince(at)
            return age >= 0 && age <= Self.window
        }
        var best: (at: Date, road: String, pulled: Bool)?
        for (at, road, pulled) in [(summonAt, summonRoute, summonPulled),
                                   (cmdTabAt, Self.cmdTab, false), (clickAt, Self.click, false)]
            where fresh(at) && !road.isEmpty
        {
            if best == nil || at > best!.at {
                best = (at, road, pulled)
            }
        }
        return (best?.road ?? Self.other, best?.pulled ?? false)
    }
}
