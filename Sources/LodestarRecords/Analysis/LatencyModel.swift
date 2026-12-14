import Foundation

public struct LatencyModel: Equatable {
    public struct Sample: Equatable {
        public let address: String
        public let chain: [String]
        public let pos: Int
        public let log: Double

        public init(address: String, chain: [String], pos: Int, log: Double) {
            self.address = address
            self.chain = chain
            self.pos = pos
            self.log = log
        }
    }

    public let coefficients: [Double]
    public let residualSD: Double
    public let fluency: [String: (residual: Double, n: Int)]
    public let samples: Int

    public static func == (a: LatencyModel, b: LatencyModel) -> Bool {
        a.coefficients == b.coefficients && a.residualSD == b.residualSD && a.samples == b.samples
    }

    static func features(chain: [String], pos: Int) -> [Double] {
        guard pos > 0, chain.indices.contains(pos), chain.indices.contains(pos - 1) else {
            return [1, 1, 0, 0, 0]
        }
        let digraph = Keyboard.digraph(chain[pos - 1], chain[pos])
        return [1, 0, digraph.sameHand, digraph.sameFinger, digraph.rowDistance]
    }

    public static func fit(samples: [Sample], minimumSamples: Int = 30) -> LatencyModel? {
        guard samples.count >= minimumSamples else { return nil }
        let rows = samples.map { features(chain: $0.chain, pos: $0.pos) }
        let y = samples.map(\.log)
        guard let beta = Maths.ridge(rows: rows, y: y) else { return nil }
        var residuals: [String: [Double]] = [:]
        var all: [Double] = []
        for (sample, row) in zip(samples, rows) {
            let predicted = zip(beta, row).reduce(0) { $0 + $1.0 * $1.1 }
            let residual = sample.log - predicted
            residuals[sample.address, default: []].append(residual)
            all.append(residual)
        }
        let sd = (Maths.variance(all) ?? 0.25).squareRoot()
        let groups = residuals.map { (key: $0.key, mean: Maths.mean($0.value) ?? 0,
                                      n: $0.value.count) }
        let shrunk = Maths.shrink(groupMeans: groups.map { ($0.mean, $0.n) },
                                  withinVariance: sd * sd)
        var fluency: [String: (residual: Double, n: Int)] = [:]
        for (group, value) in zip(groups, shrunk) {
            fluency[group.key] = (value, group.n)
        }
        return LatencyModel(coefficients: beta, residualSD: sd, fluency: fluency,
                            samples: samples.count)
    }

    public func expectedLog(chain: [String], pos: Int) -> Double {
        zip(coefficients, Self.features(chain: chain, pos: pos)).reduce(0) { $0 + $1.0 * $1.1 }
    }

    public func chainSeconds(_ chain: [String]) -> Double {
        (0 ..< chain.count).reduce(0) { $0 + exp(expectedLog(chain: chain, pos: $1)) }
    }

    public func chainSeconds(_ chain: [String], address: String) -> Double {
        let offset = fluency[address]?.residual ?? 0
        return (0 ..< chain.count).reduce(0) {
            $0 + exp(expectedLog(chain: chain, pos: $1) + offset)
        }
    }

    public static func samples(from events: [ObservationEvent]) -> [Sample] {
        events.compactMap { event -> [Sample]? in
            guard event.kind == .chain, let chain = event.chain, let gaps = event.gaps else {
                return nil
            }
            let key = Observations.key(chain)
            return gaps.enumerated().compactMap { pos, gap in
                guard gap > 0, gap <= Observations.recallCeiling else { return nil }
                return Sample(address: key, chain: chain, pos: pos, log: log(gap))
            }
        }.flatMap(\.self)
    }
}
