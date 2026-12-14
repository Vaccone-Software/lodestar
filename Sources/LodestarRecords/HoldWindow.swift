import Foundation
import LodestarCore
import Stoic
import StoicTime

public struct HoldWindow: Equatable {
    public static let length: TimeInterval = 90
    public static let minimum = 30
    public static let pairGap: TimeInterval = 2.0
    public static let holdCeiling: TimeInterval = 1.0

    private var start: Date?
    private var presses: [KeyPress] = []

    public init() {}

    public var isOpen: Bool {
        start != nil
    }

    public var openedAt: Date? {
        start
    }

    public var count: Int {
        presses.count
    }

    public mutating func add(_ press: KeyPress) -> WindowStats? {
        var closed: WindowStats?
        if let start, press.down.timeIntervalSince(start) >= Self.length {
            closed = close()
        }
        if start == nil {
            start = press.down
        }
        presses.append(press)
        return closed
    }

    public mutating func close() -> WindowStats? {
        guard let start else { return nil }
        let stats = Self.stats(start: start, presses: presses)
        self.start = nil
        presses.removeAll(keepingCapacity: true)
        return stats
    }

    public mutating func closeIfStale(now: Date) -> WindowStats? {
        guard let start, now.timeIntervalSince(start) >= Self.length else { return nil }
        return close()
    }

    public static func stats(start: Date, presses: [KeyPress]) -> WindowStats {
        var stats = WindowStats(start: start)
        let ordered = presses.sorted { $0.down < $1.down }
        stats.presses = ordered.count
        stats.seconds = ordered.last.map { $0.down.timeIntervalSince(start) } ?? 0
        var fingers = [Int](repeating: 0, count: Keys.Finger.allCases.count)
        var modifierHold = Moments()
        var modifiers = 0
        var struck = 0
        for press in ordered {
            stats.kinds[Int(press.kind.rawValue)] += 1
            fingers[Int(press.finger.rawValue)] += 1
            if press.kind == .modifier {
                modifiers += 1
                struck += press.struck
                if let hold = press.hold, hold > 0 {
                    modifierHold.add(hold)
                }
            }
            if press.shift {
                stats.shift += 1
            }
            if press.chord {
                stats.chord += 1
            }
            if press.gesture {
                stats.gesture += 1
            }
            if press.lens {
                stats.lens += 1
            }
            if press.repeated {
                stats.repeated += 1
            }
            if press.hold == nil {
                stats.unseen += 1
            }
            stats.keyboardTypes[String(press.keyboardType), default: 0] += 1
        }
        stats.fingers = fingers
        stats.modifiers = modifiers
        stats.struck = struck
        stats.modifierHold = modifierHold
        let typing = ordered.filter { press in
            press.isTyping && (press.hold.map { $0 > 0 && $0 <= holdCeiling } ?? false)
        }
        stats.typing = typing.count
        stats.valid = typing.count >= minimum
        let holds = typing.map { $0.hold! }
        for h in holds {
            stats.hold.add(h)
        }
        let sorted = holds.sorted()
        stats.holdQ = [0.05, 0.10, 0.25, 0.50, 0.75, 0.90, 0.95].map { quantile(sorted, $0) }
        stats.holdCDF = [0.125, 0.25, 0.375, 0.5].map { edge in sorted.filter { $0 < edge }.count }
        if sorted.count >= 4 {
            let q1 = quantile(sorted, 0.25), q3 = quantile(sorted, 0.75)
            let iqr = q3 - q1
            stats.outliers = sorted.filter { $0 < q1 - 1.5 * iqr || $0 > q3 + 1.5 * iqr }.count
        }
        for hand in [Keys.Hand.left, .right] {
            let side = typing.filter { $0.hand == hand }.map { $0.hold! }.sorted()
            var stat = WindowStats.Side()
            for h in side {
                stat.hold.add(h)
            }
            stat.q = [0.25, 0.5, 0.75].map { quantile(side, $0) }
            if hand == .left {
                stats.left = stat
            } else {
                stats.right = stat
            }
        }
        var fluctuations: [Double] = []
        for i in 1 ..< max(1, typing.count) {
            let a = typing[i - 1], b = typing[i]
            let latency = b.down.timeIntervalSince(a.down)
            guard latency > 0, latency <= pairGap else { continue }
            let flight = latency - a.hold!
            stats.latency.add(latency)
            stats.flight.add(flight)
            let overlap = max(0, -flight)
            stats.overlap.add(overlap)
            if overlap > 0 {
                stats.overlapN += 1
            }
            let d = log(b.hold! / a.hold!)
            stats.fluct.add(d)
            fluctuations.append(d)
            switch (a.hand, b.hand) {
            case (.left, .left): stats.ll.add(latency: latency, flight: flight)
            case (.left, .right): stats.lr.add(latency: latency, flight: flight)
            case (.right, .left): stats.rl.add(latency: latency, flight: flight)
            case (.right, .right): stats.rr.add(latency: latency, flight: flight)
            default: break
            }
        }
        let sortedFluct = fluctuations.sorted()
        stats.fluctQ = [0.25, 0.5, 0.75].map { quantile(sortedFluct, $0) }
        return stats
    }

    public static func quantile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        guard sorted.count > 1 else { return sorted[0] }
        let position = p * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = min(sorted.count - 1, lower + 1)
        let fraction = position - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * fraction
    }
}

public struct Moments: Codable, Equatable, Sendable {
    public var n = 0
    public var sum = 0.0
    public var sumSq = 0.0
    public var sumCube = 0.0
    public var sumQuad = 0.0

    public init() {}

    public mutating func add(_ x: Double) {
        n += 1
        sum += x
        let x2 = x * x
        sumSq += x2
        sumCube += x2 * x
        sumQuad += x2 * x2
    }

    public mutating func merge(_ other: Moments) {
        n += other.n
        sum += other.sum
        sumSq += other.sumSq
        sumCube += other.sumCube
        sumQuad += other.sumQuad
    }

    public var mean: Double? {
        n > 0 ? sum / Double(n) : nil
    }

    public var sd: Double? {
        guard n > 1, let mean else { return nil }
        return max(0, (sumSq - Double(n) * mean * mean) / Double(n - 1)).squareRoot()
    }

    private func central(_ k: Int) -> Double? {
        guard n > 0, let m = mean else { return nil }
        let nn = Double(n)
        switch k {
        case 2: return sumSq / nn - m * m
        case 3: return sumCube / nn - 3 * m * sumSq / nn + 2 * m * m * m
        case 4: return sumQuad / nn - 4 * m * sumCube / nn + 6 * m * m * sumSq / nn - 3 * m * m * m * m
        default: return nil
        }
    }

    public var skewness: Double? {
        guard n > 2, let m2 = central(2), m2 > 0, let m3 = central(3) else { return nil }
        return m3 / pow(m2, 1.5)
    }

    public var kurtosis: Double? {
        guard n > 3, let m2 = central(2), m2 > 0, let m4 = central(4) else { return nil }
        return m4 / (m2 * m2) - 3
    }
}

public struct WindowStats: Codable, Equatable, Sendable {
    public struct Side: Codable, Equatable, Sendable {
        public var hold = Moments()
        public var q: [Double] = []
        public init() {}
    }

    public struct Pair: Codable, Equatable, Sendable {
        public var n = 0
        public var latency = Moments()
        public var flight = Moments()
        public init() {}
        public mutating func add(latency: Double, flight: Double) {
            n += 1
            self.latency.add(latency)
            self.flight.add(flight)
        }
    }

    public var start: Date
    public var seconds = 0.0
    public var presses = 0
    public var typing = 0
    public var valid = false
    public var hold = Moments()
    public var holdQ: [Double] = []
    public var holdCDF: [Int] = []
    public var outliers = 0
    public var fluct = Moments()
    public var fluctQ: [Double] = []
    public var flight = Moments()
    public var overlap = Moments()
    public var overlapN = 0
    public var latency = Moments()
    public var left = Side()
    public var right = Side()
    public var ll = Pair()
    public var lr = Pair()
    public var rl = Pair()
    public var rr = Pair()
    public var kinds = [Int](repeating: 0, count: Keys.Kind.allCases.count)
    public var shift = 0
    public var chord = 0
    public var gesture = 0
    public var lens = 0
    public var repeated = 0
    public var unseen = 0
    public var keyboardTypes: [String: Int] = [:]
    public var fingers: [Int]?
    public var modifiers: Int?
    public var struck: Int?
    public var modifierHold: Moments?
    public var app: String?
    public var category: String?
    public var declaredCategory: String?
    public var role: String?
    public var keyboards: [String]?
    public var pointers: [String]?
    public var power: String?
    public var screens: Int?
    public var displays: [DisplayInfo]?
    public var lid: Bool?
    public var layout: String?
    public var dictation: Bool?
    public var tz: Int?
    public var boutSeconds: Double?

    public init(start: Date) {
        self.start = start
    }

    public var vIQR: Double? {
        guard holdQ.count == 7 else { return nil }
        let q1 = holdQ[2], q2 = holdQ[3], q3 = holdQ[4]
        return q3 > q1 ? (q2 - q1) / (q3 - q1) : nil
    }

    public var vOut: Double? {
        typing > 0 ? Double(outliers) / Double(typing) : nil
    }

    public var vHist: [Double]? {
        guard holdCDF.count == 4, typing > 0 else { return nil }
        var previous = 0
        return holdCDF.map { edge in
            defer { previous = edge }
            return Double(edge - previous) / Double(typing)
        }
    }

    public var asymmetry: Double? {
        guard left.q.count == 3, right.q.count == 3, left.hold.n > 0, right.hold.n > 0 else { return nil }
        return left.q[1] - right.q[1]
    }
}

public enum WindowSummary {
    public struct Report: Equatable {
        public var windows = 0
        public var valid = 0
        public var holdSDMedian: Double?
        public var holdSDSpread: Double?
        public var holdMedian: Double?
        public var fluctSDMedian: Double?
        public var vIQRMedian: Double?
        public var vOutMedian: Double?
        public var overlapShare: Double?
        public var asymmetryMedian: Double?
        public var keyboards: Set<String> = []
        public var apps = 0
    }

    public static func report(events: [ObservationEvent], days: Int, now: Date = Moment.now.date) -> Report? {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let windows = events.filter { $0.kind == .window && $0.t >= cutoff }.compactMap(\.window)
        guard !windows.isEmpty else { return nil }
        var report = Report()
        report.windows = windows.count
        let valid = windows.filter(\.valid)
        report.valid = valid.count
        var apps: Set<String> = []
        for w in windows {
            for id in w.keyboards ?? [] {
                report.keyboards.insert(id)
            }
            if let app = w.app {
                apps.insert(app)
            }
        }
        report.apps = apps.count
        guard !valid.isEmpty else { return report }
        func median(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            return HoldWindow.quantile(values.sorted(), 0.5)
        }
        let holdSDs = valid.compactMap(\.hold.sd)
        report.holdSDMedian = median(holdSDs)
        var spread = Moments()
        for sd in holdSDs {
            spread.add(sd)
        }
        report.holdSDSpread = spread.sd
        report.holdMedian = median(valid.compactMap { $0.holdQ.count == 7 ? $0.holdQ[3] : nil })
        report.fluctSDMedian = median(valid.compactMap(\.fluct.sd))
        report.vIQRMedian = median(valid.compactMap(\.vIQR))
        report.vOutMedian = median(valid.compactMap(\.vOut))
        let pairs = valid.reduce(0) { $0 + $1.latency.n }
        let rolled = valid.reduce(0) { $0 + $1.overlapN }
        report.overlapShare = pairs > 0 ? Double(rolled) / Double(pairs) : nil
        report.asymmetryMedian = median(valid.compactMap(\.asymmetry))
        return report
    }
}
