import Foundation
import Stoic
import StoicTime

public struct NextApp: Equatable {
    public static let historyCap = 8
    public static let appCap = 32
    public static let secondOrderFloor = 3.0

    public struct Tuning: Equatable {
        public var weight: Double
        public var decay: Double
        public var secondOrder: Bool

        public init(weight: Double = 0.5, decay: Double = 0.5, secondOrder: Bool = false) {
            self.weight = weight
            self.decay = decay
            self.secondOrder = secondOrder
        }
    }

    private(set) var first: [String: [String: Double]] = [:]
    private(set) var second: [String: [String: Double]] = [:]
    public private(set) var history: [String] = []
    public var tuning = Tuning()

    public init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
    }

    public mutating func observe(_ app: String) {
        let name = app.lowercased()
        guard !name.isEmpty, name != history.last else { return }
        if let current = history.last {
            if first[current] != nil || first.count < Self.appCap {
                first[current, default: [:]][name, default: 0] += 1
            }
            if history.count >= 2 {
                let key = "\(history[history.count - 2])|\(current)"
                if second[key] != nil || second.count < Self.appCap * Self.appCap {
                    second[key, default: [:]][name, default: 0] += 1
                }
            }
        }
        history.append(name)
        if history.count > Self.historyCap {
            history.removeFirst()
        }
    }

    public enum Strategy: String, CaseIterable {
        case markov
        case previous
        case mru
        case blend
        case markov2
        case tuned
    }

    public func predict(_ strategy: Strategy, k: Int = 3) -> [String] {
        guard let current = history.last else { return [] }
        switch strategy {
        case .previous:
            return history.count >= 2 ? [history[history.count - 2]] : []
        case .mru:
            return Array(recency(decay: 0.5).map(\.app).prefix(k))
        case .markov:
            return Array(top(chainScores(row: first[current]), k: k))
        case .blend:
            return Array(top(blended(row: first[current], tuning: Tuning()), k: k))
        case .markov2:
            return Array(top(blended(row: deepRow(), tuning: Tuning()), k: k))
        case .tuned:
            let row = tuning.secondOrder ? deepRow() : first[current]
            return Array(top(blended(row: row, tuning: tuning), k: k))
        }
    }

    private func deepRow() -> [String: Double]? {
        guard let current = history.last else { return nil }
        if history.count >= 2 {
            let key = "\(history[history.count - 2])|\(current)"
            if let deep = second[key], deep.values.reduce(0, +) >= Self.secondOrderFloor {
                return deep
            }
        }
        return first[current]
    }

    private func recency(decay: Double) -> [(app: String, weight: Double)] {
        var seen: Set<String> = [history.last ?? ""]
        var out: [(String, Double)] = []
        for app in history.reversed() where seen.insert(app).inserted {
            out.append((app, pow(decay, Double(out.count))))
        }
        return out
    }

    private func chainScores(row: [String: Double]?) -> [String: Double] {
        guard let row, let current = history.last else { return [:] }
        let others = row.filter { $0.key != current }
        let mass = others.values.reduce(0, +)
        guard mass > 0 else { return [:] }
        return others.mapValues { $0 / mass }
    }

    private func blended(row: [String: Double]?, tuning: Tuning) -> [String: Double] {
        var scores = chainScores(row: row).mapValues { $0 * tuning.weight }
        for (app, weight) in recency(decay: tuning.decay) {
            scores[app, default: 0] += (1 - tuning.weight) * weight
        }
        return scores
    }

    private func top(_ scores: [String: Double], k: Int) -> [String] {
        scores.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
            .prefix(k).map(\.key)
    }

    public struct Score: Equatable {
        public let strategy: Strategy
        public let switches: Int
        public let hits: [Double]
    }

    static func replay(focuses: [FocusStamp], tuning: Tuning, warmup: Int,
                       strategies: [Strategy]) -> (hits: [Strategy: [Int]], switches: Int)
    {
        var model = NextApp(tuning: tuning)
        var seen = 0
        var counted = 0
        var hits: [Strategy: [Int]] = [:]
        for strategy in strategies {
            hits[strategy] = [0, 0, 0]
        }
        for event in chronological(focuses) {
            guard let app = event.app?.lowercased(), !app.isEmpty,
                  app != model.history.last else { continue }
            if seen >= warmup, model.history.last != nil {
                counted += 1
                for strategy in strategies {
                    if let rank = model.predict(strategy, k: 3).firstIndex(of: app) {
                        for slot in rank ..< 3 {
                            hits[strategy]![slot] += 1
                        }
                    }
                }
            }
            model.observe(app)
            seen += 1
        }
        return (hits, counted)
    }

    static let weightGrid: [Double] = [0.3, 0.4, 0.5, 0.6, 0.7]
    static let decayGrid: [Double] = [0.35, 0.5, 0.65]
    public static let scoringWindow = 20000

    static func focuses(of events: [ObservationEvent]) -> [FocusStamp] {
        events.compactMap { $0.kind == .focus ? FocusStamp(t: $0.t, app: $0.app) : nil }
    }

    static func chronological(_ focuses: [FocusStamp]) -> [FocusStamp] {
        focuses.indices.sorted {
            focuses[$0].t < focuses[$1].t || (focuses[$0].t == focuses[$1].t && $0 < $1)
        }.map { focuses[$0] }
    }

    static func recentFocuses(_ focuses: [FocusStamp]) -> [FocusStamp] {
        Array(chronological(focuses).suffix(scoringWindow))
    }

    public static func seeded(tuning: Tuning, focuses: [FocusStamp]) -> NextApp {
        var model = NextApp(tuning: tuning)
        for focus in chronological(focuses) {
            if let app = focus.app {
                model.observe(app)
            }
        }
        return model
    }

    public struct Seed {
        public var tuning: Tuning
        public var scores: [Score]
        public var model: NextApp
    }

    public static func seed(from log: EventLog, days: Int = EventLog.advisorWindowDays, retune: Bool,
                            current: Tuning, now: Date = Moment.now.date) -> Seed
    {
        seed(focuses: log.focusStream(days: days, now: now), retune: retune, current: current)
    }

    public static func seed(focuses: [FocusStamp], retune: Bool, current: Tuning) -> Seed {
        let tuning = retune ? tune(focuses: focuses) : current
        let scores = retune ? evaluate(focuses: focuses, tuning: tuning) : []
        return Seed(tuning: tuning, scores: scores, model: seeded(tuning: tuning, focuses: focuses))
    }

    public static func tune(events: [ObservationEvent], warmup: Int = 50) -> Tuning {
        tune(focuses: focuses(of: events), warmup: warmup)
    }

    public static func tune(focuses: [FocusStamp], warmup: Int = 50) -> Tuning {
        var cells: [Tuning] = []
        for secondOrder in [false, true] {
            for weight in weightGrid {
                for decay in decayGrid {
                    cells.append(Tuning(weight: weight, decay: decay, secondOrder: secondOrder))
                }
            }
        }
        var hits = [Int](repeating: 0, count: cells.count)
        var model = NextApp()
        var seen = 0
        var switches = 0
        for event in recentFocuses(focuses) {
            guard let app = event.app?.lowercased(), !app.isEmpty,
                  app != model.history.last else { continue }
            if seen >= warmup, let current = model.history.last {
                switches += 1
                let shallow = model.chainScores(row: model.first[current])
                let deep = model.chainScores(row: model.deepRow())
                let recencies = decayGrid.map { model.recency(decay: $0) }
                for (index, cell) in cells.enumerated() {
                    let chain = cell.secondOrder ? deep : shallow
                    let decayIndex = decayGrid.firstIndex(of: cell.decay) ?? 0
                    var scores = chain.mapValues { $0 * cell.weight }
                    for (name, weight) in recencies[decayIndex] {
                        scores[name, default: 0] += (1 - cell.weight) * weight
                    }
                    guard let own = scores[app] else { continue }
                    var rank = 0
                    for (other, score) in scores where other != app {
                        if score > own || (score == own && other < app) {
                            rank += 1
                        }
                    }
                    if rank < 3 {
                        hits[index] += 3 - rank
                    }
                }
            }
            model.observe(app)
            seen += 1
        }
        guard switches > 0, let best = hits.indices.max(by: { hits[$0] < hits[$1] })
        else { return Tuning() }
        return cells[best]
    }

    public static func evaluate(events: [ObservationEvent], tuning: Tuning? = nil,
                                warmup: Int = 50) -> [Score]
    {
        evaluate(focuses: focuses(of: events), tuning: tuning, warmup: warmup)
    }

    public static func evaluate(focuses: [FocusStamp], tuning: Tuning? = nil,
                                warmup: Int = 50) -> [Score]
    {
        let recent = recentFocuses(focuses)
        let chosen = tuning ?? tune(focuses: recent, warmup: warmup)
        let (hits, switches) = replay(focuses: recent, tuning: chosen,
                                      warmup: warmup, strategies: Strategy.allCases)
        guard switches > 0 else { return [] }
        return Strategy.allCases.map { strategy in
            Score(strategy: strategy, switches: switches,
                  hits: hits[strategy]!.map { Double($0) / Double(switches) })
        }
    }

    public static func best(_ scores: [Score]) -> Strategy {
        scores.max {
            $0.hits[2] < $1.hits[2] || ($0.hits[2] == $1.hits[2] && $0.hits[1] < $1.hits[1])
        }?.strategy ?? .blend
    }
}
