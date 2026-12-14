import Foundation
import LodestarCore

public struct HealthMeasurement: Encodable, Equatable, Sendable {
    public enum Basis: String, Codable, Sendable {
        case era
        case inferred
    }

    public enum HoldClock: String, Codable, Sendable {
        case none
        case callback
        case eventStamp
    }

    public enum KeyboardList: String, Codable, Sendable {
        case none
        case launchSnapshot
        case live
    }

    public enum PressKeyboard: String, Codable, Sendable {
        case none
        case lid
        case keyboardType
        case exact
    }

    @Nullable public var build: String? = nil
    public var basis: Basis
    public var holdClock: HoldClock
    public var bouts: Bool
    public var windows: Bool
    public var keyboardList: KeyboardList
    public var pressKeyboard: PressKeyboard
    public var blindSpans: Bool
    public var reportIntervals: Bool
    public var voice: Bool
    @Nullable public var pointerSchema: Int? = nil

    public struct Period: Encodable, Equatable, Sendable {
        public var basis: Basis
        public var holdClock: HoldClock
        public var keyboardList: KeyboardList
        public var recorded: Recorded

        public struct Recorded: Encodable, Equatable, Sendable {
            public var bouts = 0.0
            public var windows = 0.0
            public var blindSpans = 0.0
            public var voice = 0.0
        }
    }

    func meansTheSame(as other: HealthMeasurement) -> Bool {
        holdClock == other.holdClock && keyboardList == other.keyboardList
    }

    func periodReadsTheSame(as other: HealthMeasurement) -> Bool {
        meansTheSame(as: other) && bouts == other.bouts && windows == other.windows
            && blindSpans == other.blindSpans && voice == other.voice
    }

    enum Since {
        static let holds = [0, 31, 2]
        static let eventStamp = [0, 34, 0]
        static let liveRoster = [0, 39, 2]
        static let blindSpans = [0, 46, 0]
        static let voice = [0, 53, 0]
    }

    public init(era: EraInfo) {
        let version = Self.numbers(era.appVersion)
        func since(_ release: [Int]) -> Bool {
            !Updater.isNewer(release, than: version)
        }
        build = era.appVersion
        basis = .era
        holdClock = since(Since.eventStamp) ? .eventStamp : since(Since.holds) ? .callback : .none
        bouts = since(Since.holds)
        windows = since(Since.eventStamp)
        keyboardList = since(Since.liveRoster) ? .live : since(Since.eventStamp) ? .launchSnapshot : .none
        pressKeyboard = era.exactKeyboards == true ? .exact
            : since(Since.liveRoster) ? .keyboardType : since(Since.eventStamp) ? .lid : .none
        blindSpans = since(Since.blindSpans)
        reportIntervals = era.reportIntervals != nil
        voice = since(Since.voice)
        pointerSchema = era.pointerSchema
    }

    init(inferredStage stage: Int) {
        build = nil
        basis = .inferred
        holdClock = stage >= 2 ? .eventStamp : stage == 1 ? .callback : .none
        bouts = stage >= 1
        windows = stage >= 2
        keyboardList = stage >= 2 ? .launchSnapshot : .none
        pressKeyboard = stage >= 2 ? .lid : .none
        blindSpans = false
        reportIntervals = false
        voice = false
        pointerSchema = nil
    }

    static func numbers(_ version: String) -> [Int] {
        version.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }

    public struct Timeline: Equatable, Sendable {
        public let stretches: [(start: Date, measurement: HealthMeasurement)]
        public let intervals: [String: ReportInterval]

        public static func == (lhs: Timeline, rhs: Timeline) -> Bool {
            lhs.stretches.map(\.start) == rhs.stretches.map(\.start)
                && lhs.stretches.map(\.measurement) == rhs.stretches.map(\.measurement)
                && lhs.intervals == rhs.intervals
        }

        public init(events: [ObservationEvent]) {
            let sorted = events.sorted { $0.t < $1.t }
            let eras = sorted.filter { $0.kind == .era && $0.era != nil }
            let firstEra = eras.first?.t ?? .distantFuture
            let pulses = sorted.lazy.filter { $0.kind == .pulse && $0.t < firstEra }
            var stretches: [(start: Date, measurement: HealthMeasurement)] = [(.distantPast, HealthMeasurement(inferredStage: 0))]
            if let holds = pulses.first(where: { $0.holdN != nil }) {
                stretches.append((holds.t, HealthMeasurement(inferredStage: 1)))
            }
            if let stamped = pulses.first(where: { $0.jitterN != nil }) {
                stretches.append((stamped.t, HealthMeasurement(inferredStage: 2)))
            }
            var intervals: [String: ReportInterval] = [:]
            for event in eras {
                guard let era = event.era else { continue }
                let measurement = HealthMeasurement(era: era)
                if stretches.last?.measurement != measurement {
                    stretches.append((event.t, measurement))
                }
                for (id, interval) in era.reportIntervals ?? [:] {
                    if case .microseconds = interval {
                        intervals[id] = interval
                    } else if intervals[id] == nil {
                        intervals[id] = .unknown
                    }
                }
            }
            self.stretches = stretches
            self.intervals = intervals
        }

        public func at(_ t: Date) -> HealthMeasurement {
            var low = 0
            var high = stretches.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if stretches[mid].start <= t {
                    low = mid
                } else {
                    high = mid - 1
                }
            }
            return stretches[low].measurement
        }

        public var periodStretches: [(start: Date, measurement: HealthMeasurement)] {
            var out: [(start: Date, measurement: HealthMeasurement)] = []
            for stretch in stretches where !(out.last?.measurement.periodReadsTheSame(as: stretch.measurement) ?? false) {
                out.append(stretch)
            }
            return out
        }

        public func pieces(from start: Date, to end: Date)
            -> [(start: Date, end: Date, measurement: Period, builds: [String])]
        {
            let inside = stretches.filter { $0.start > start && $0.start < end }
            let cuts = [(start, at(start))] + inside.map { ($0.start, $0.measurement) }
            var groups: [[(start: Date, end: Date, measurement: HealthMeasurement)]] = []
            for (index, cut) in cuts.enumerated() {
                let stretch = (start: cut.0, end: index + 1 < cuts.count ? cuts[index + 1].0 : end, measurement: cut.1)
                if let last = groups.last?.last, last.measurement.meansTheSame(as: stretch.measurement) {
                    groups[groups.count - 1].append(stretch)
                } else {
                    groups.append([stretch])
                }
            }
            return groups.map { group in
                let first = group[0]
                let length = max(1, group.last!.end.timeIntervalSince(first.start))
                func share(_ recorded: (HealthMeasurement) -> Bool) -> Double {
                    group.filter { recorded($0.measurement) }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } / length
                }
                let period = Period(
                    basis: group.contains { $0.measurement.basis == .inferred } ? .inferred : .era,
                    holdClock: first.measurement.holdClock, keyboardList: first.measurement.keyboardList,
                    recorded: Period.Recorded(bouts: share(\.bouts), windows: share(\.windows),
                                              blindSpans: share(\.blindSpans), voice: share(\.voice)),
                )
                var builds: [String] = []
                for stretch in group {
                    if let build = stretch.measurement.build, !builds.contains(build) {
                        builds.append(build)
                    }
                }
                return (first.start, group.last!.end, period, builds)
            }
        }
    }
}
