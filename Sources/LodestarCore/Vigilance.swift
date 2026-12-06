import Foundation
import Stoic
import StoicTime

public enum Vigilance {
    public static let bins: [(label: String, upTo: Double)] = [
        ("0 to 15m", 15), ("15 to 30m", 30), ("30 to 60m", 60), ("over 60m", .infinity),
    ]

    public struct Drift: Equatable {
        public var binned: [Double?] = Array(repeating: nil, count: bins.count)
        public var binCounts: [Int] = Array(repeating: 0, count: bins.count)
        public var perHour: Double?
        public var standardError: Double?
        public var fitted = 0

        public var isDistinguishable: Bool {
            guard let slope = perHour, let se = standardError, se > 0 else { return false }
            return abs(slope) > 2 * se
        }
    }

    public struct Report: Equatable {
        public var bouts = 0
        public var meanBoutMinutes: Double?
        public var longestBoutMinutes: Double?
        public var pulses = 0

        public var correctionRate = Drift()
        public var pauseShare = Drift()
        public var holdTime = Drift()
    }

    struct Sample {
        var bout: Int
        var elapsedHours: Double
        var correctionRate: Double?
        var pauseShare: Double?
        var holdTime: Double?
        var weight: Double
    }

    public struct Bout: Equatable, Sendable {
        public var start: Date
        public var minutes: Double
        public var pulses = 0
        public var keys = 0
        public var backspaces = 0
        public var holdN = 0
        public var holdSum = 0.0
        public var joined = false
    }

    public static func bouts(events: [ObservationEvent]) -> [Bout] {
        let pulses = events.filter { $0.kind == .pulse && $0.boutIndex != nil }.sorted { $0.t < $1.t }
        var out: [Bout] = []
        var offsets: [Double] = []
        for (pulse, ordinal) in zip(pulses, boutOrdinals(pulses)) {
            if ordinal == out.count {
                out.append(Bout(start: pulse.t, minutes: 0, joined: pulse.boutIndex != 0))
                offsets.append((pulse.boutSeconds ?? 0) / 60)
            }
            out[ordinal].minutes = max(out[ordinal].minutes, minutesInto(pulse) - offsets[ordinal])
            out[ordinal].pulses += 1
            out[ordinal].keys += pulse.keys ?? 0
            out[ordinal].backspaces += pulse.backspaces ?? 0
            out[ordinal].holdN += pulse.holdN ?? 0
            out[ordinal].holdSum += pulse.holdSum ?? 0
        }
        return out
    }

    static func boutOrdinals(_ pulses: [ObservationEvent]) -> [Int] {
        var bout = -1
        return pulses.map { pulse in
            if pulse.boutIndex == 0 || bout < 0 {
                bout += 1
            }
            return bout
        }
    }

    static func minutesInto(_ pulse: ObservationEvent) -> Double {
        (pulse.boutSeconds ?? 0) / 60 + Double(pulse.activeMinutes ?? 0)
    }

    public static func report(events: [ObservationEvent], days: Int,
                              now: Date = Moment.now.date) -> Report?
    {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let pulses = events.filter { $0.kind == .pulse && $0.t >= cutoff && $0.boutIndex != nil }
            .sorted { $0.t < $1.t }
        guard !pulses.isEmpty else { return nil }

        let ordinals = boutOrdinals(pulses)
        var samples: [Sample] = []
        var boutMinutes: [Int: Double] = [:]
        for (pulse, bout) in zip(pulses, ordinals) {
            let elapsed = pulse.boutSeconds ?? 0
            boutMinutes[bout] = max(boutMinutes[bout] ?? 0, minutesInto(pulse))

            let keys = pulse.keys ?? 0
            let gaps = (pulse.ikN ?? 0) + (pulse.ikTailN ?? 0)
            let holdN = pulse.holdN ?? 0
            samples.append(Sample(
                bout: bout,
                elapsedHours: elapsed / 3600,
                correctionRate: keys > 0 ? Double(pulse.backspaces ?? 0) / Double(keys) : nil,
                pauseShare: gaps > 0 ? Double(pulse.ikTailN ?? 0) / Double(gaps) : nil,
                holdTime: holdN > 0 ? (pulse.holdSum ?? 0) / Double(holdN) : nil,
                weight: Double(max(1, keys)),
            ))
        }

        var out = Report()
        out.pulses = samples.count
        out.bouts = boutMinutes.count
        if !boutMinutes.isEmpty {
            out.meanBoutMinutes = boutMinutes.values.reduce(0, +) / Double(boutMinutes.count)
            out.longestBoutMinutes = boutMinutes.values.max()
        }
        out.correctionRate = drift(samples, value: { $0.correctionRate })
        out.pauseShare = drift(samples, value: { $0.pauseShare })
        out.holdTime = drift(samples, value: { $0.holdTime })
        return out
    }

    static func drift(_ samples: [Sample], value: (Sample) -> Double?) -> Drift {
        var out = Drift()
        var binSums = [Double](repeating: 0, count: bins.count)
        var usable: [(bout: Int, x: Double, y: Double)] = []
        for sample in samples {
            guard let y = value(sample) else { continue }
            let minutes = sample.elapsedHours * 60
            let bin = bins.firstIndex { minutes < $0.upTo } ?? bins.count - 1
            binSums[bin] += y
            out.binCounts[bin] += 1
            usable.append((sample.bout, sample.elapsedHours, y))
        }
        for i in bins.indices where out.binCounts[i] > 0 {
            out.binned[i] = binSums[i] / Double(out.binCounts[i])
        }

        var grouped: [Int: [(x: Double, y: Double)]] = [:]
        for row in usable {
            grouped[row.bout, default: []].append((row.x, row.y))
        }
        var sxx = 0.0
        var sxy = 0.0
        var centred: [(x: Double, y: Double)] = []
        for (_, rows) in grouped where rows.count >= 2 {
            let xBar = rows.reduce(0) { $0 + $1.x } / Double(rows.count)
            let yBar = rows.reduce(0) { $0 + $1.y } / Double(rows.count)
            for row in rows {
                let dx = row.x - xBar
                let dy = row.y - yBar
                sxx += dx * dx
                sxy += dx * dy
                centred.append((dx, dy))
            }
        }
        out.fitted = centred.count
        guard sxx > 0, centred.count >= 4 else { return out }
        let slope = sxy / sxx
        out.perHour = slope
        let bouts = grouped.values.filter { $0.count >= 2 }.count
        let dof = centred.count - bouts - 1
        guard dof > 0 else { return out }
        let residual = centred.reduce(0.0) { sum, row in
            let error = row.y - slope * row.x
            return sum + error * error
        }
        out.standardError = (residual / Double(dof) / sxx).squareRoot()
        return out
    }
}
