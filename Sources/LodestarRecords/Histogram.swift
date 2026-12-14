import Foundation

public struct Histogram: Equatable, Sendable {
    public static let base = 0.008
    public static let perOctave = 4.0
    public static let count = 64

    public private(set) var bins: [Int]

    public init() {
        bins = [Int](repeating: 0, count: Self.count)
    }

    public init(bins: [Int]) {
        var padded = bins.prefix(Self.count).map(\.self)
        padded.append(contentsOf: [Int](repeating: 0, count: Self.count - padded.count))
        self.bins = padded
    }

    public static func index(for seconds: Double) -> Int {
        guard seconds > base else { return 0 }
        let raw = perOctave * log2(seconds / base)
        return min(count - 1, max(0, Int(raw.rounded(.down))))
    }

    public static func edge(_ index: Int) -> Double {
        base * pow(2, Double(index) / perOctave)
    }

    public static func midpoint(_ index: Int) -> Double {
        edge(index) * pow(2, 0.5 / perOctave)
    }

    public mutating func add(_ seconds: Double) {
        bins[Self.index(for: seconds)] += 1
    }

    public mutating func merge(_ other: Histogram) {
        for i in 0 ..< Self.count {
            bins[i] += other.bins[i]
        }
    }

    public var total: Int {
        bins.reduce(0, +)
    }

    public var isEmpty: Bool {
        total == 0
    }

    public func quantile(_ p: Double) -> Double? {
        let n = total
        guard n > 0, p >= 0, p <= 1 else { return nil }
        let target = max(1, Int((Double(n) * p).rounded(.up)))
        var seen = 0
        for i in 0 ..< Self.count {
            seen += bins[i]
            if seen >= target {
                return Self.midpoint(i)
            }
        }
        return Self.midpoint(Self.count - 1)
    }

    public var median: Double? {
        quantile(0.5)
    }

    public func mass(atOrAbove seconds: Double) -> Double? {
        let n = total
        guard n > 0 else { return nil }
        let from = Self.index(for: seconds)
        let tail = bins[from...].reduce(0, +)
        return Double(tail) / Double(n)
    }

    public var mean: Double? {
        let n = total
        guard n > 0 else { return nil }
        var sum = 0.0
        for i in 0 ..< Self.count where bins[i] > 0 {
            sum += Self.midpoint(i) * Double(bins[i])
        }
        return sum / Double(n)
    }
}

extension Histogram: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        try self.init(bins: container.decode([Int].self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        let last = bins.lastIndex(where: { $0 != 0 }) ?? -1
        try container.encode(Array(bins.prefix(last + 1)))
    }
}
