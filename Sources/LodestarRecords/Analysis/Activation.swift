import Foundation

public enum Activation {
    public static let decay = 0.5

    public static func exact(uses: [Date], at now: Date, d: Double = Activation.decay)
        -> Double?
    {
        let ages = uses.map { now.timeIntervalSince($0) }.filter { $0 > 0 }
        guard !ages.isEmpty else { return nil }
        let sum = ages.reduce(0) { $0 + pow(max($1, 60), -d) }
        return log(sum)
    }

    public static func approximate(_ usage: Observations.MultiScale, at now: Date) -> Double? {
        let day = usage.value(scale: 0, at: now)
        let week = usage.value(scale: 1, at: now)
        let six = usage.value(scale: 2, at: now)
        let sum = day * pow(43200, -decay) + week * pow(302_400, -decay)
            + six * pow(1_814_400, -decay)
        guard sum > 0 else { return nil }
        return log(sum)
    }

    public static func uses(from events: [ObservationEvent]) -> [String: [Date]] {
        var uses: [String: [Date]] = [:]
        for event in events where event.kind == .chain {
            guard let chain = event.chain else { continue }
            uses[Observations.key(chain), default: []].append(event.t)
        }
        return uses
    }
}
