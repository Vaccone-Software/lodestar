import Foundation

public struct EditorReadCost {
    public struct Summary: Equatable {
        public let app: String
        public let reads: Int
        public let p50: Double
        public let p90: Double
        public let max: Double
        public let totalMs: Double
    }

    public let batch: Int
    private var app: String?
    private var samples: [Double] = []

    public init(batch: Int = 200) {
        self.batch = batch
    }

    public mutating func add(app: String, ms: Double) -> Summary? {
        var done: Summary?
        if let current = self.app, current != app {
            done = flush()
        }
        self.app = app
        samples.append(ms)
        if samples.count >= batch {
            done = flush()
        }
        return done
    }

    public mutating func flush() -> Summary? {
        guard let app, !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let summary = Summary(app: app, reads: sorted.count, p50: sorted[sorted.count / 2],
                              p90: sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))],
                              max: sorted.last!, totalMs: sorted.reduce(0, +))
        samples = []
        return summary
    }
}
