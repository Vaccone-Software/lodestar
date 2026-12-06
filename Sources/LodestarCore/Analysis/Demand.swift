import Foundation

public struct Demand: Equatable {
    public let perWeek: Double
    public let se: Double
    public let fano: Double
    public let weeks: Int

    public static func weeklyCounts(app: String, events: [ObservationEvent], now: Date)
        -> [Int]
    {
        let name = app.lowercased()
        var byWeek: [Int: Int] = [:]
        for event in events where event.kind == .reach && event.app == name {
            byWeek[Observations.week(event.t), default: 0] += 1
        }
        return series(byWeek: byWeek, now: now)
    }

    public static func weeklySearcherCounts(app: String, events: [ObservationEvent], now: Date)
        -> [Int]
    {
        series(byWeek: weeklySearcherCountsByApp(events: events)[app.lowercased()] ?? [:],
               now: now)
    }

    public static func weeklySearcherCountsByApp(events: [ObservationEvent])
        -> [String: [Int: Int]]
    {
        var byApp: [String: [Int: Int]] = [:]
        for event in events where event.kind == .reach && event.route == "searcher" {
            guard let app = event.app else { continue }
            byApp[app, default: [:]][Observations.week(event.t), default: 0] += 1
        }
        return byApp
    }

    public static func series(byWeek: [Int: Int], now: Date) -> [Int] {
        guard let first = byWeek.keys.min() else { return [] }
        let current = Observations.week(now)
        guard current >= first else { return [] }
        return (first ... current).map { byWeek[$0] ?? 0 }
    }

    public static func fit(weeklyCounts: [Int]) -> Demand? {
        guard !weeklyCounts.isEmpty else { return nil }
        let values = weeklyCounts.map(Double.init)
        guard let mean = Maths.mean(values) else { return nil }
        let variance = Maths.variance(values) ?? mean
        let spread = max(variance, mean)
        return Demand(perWeek: mean,
                      se: (spread / Double(values.count)).squareRoot(),
                      fano: mean > 0 ? variance / mean : 1,
                      weeks: values.count)
    }

    public func horizonUses(weeks: Int, halfLife: Double = 8) -> Double {
        (0 ..< weeks).reduce(0) { $0 + perWeek * pow(0.5, Double($1) / halfLife) }
    }
}
