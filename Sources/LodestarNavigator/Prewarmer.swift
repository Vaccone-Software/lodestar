import AppKit
import LodestarCore
import LodestarRecords
import LodestarShell
import Stoic

package final class Prewarmer {
    static let settle: TimeInterval = 0.4
    static let count = 3
    static let seedInterval: TimeInterval = 30 * 60
    static let tuneInterval: TimeInterval = 6 * 3600
    static let bootDelay: TimeInterval = 10
    static let slowBatch: TimeInterval = 0.05

    package var observations: ObservationStore?

    package init() {}
    package var runningApps: () -> [String: pid_t] = { [:] }

    private var model = NextApp()
    private var strategy: NextApp.Strategy = .blend
    private var tuning = NextApp.Tuning()
    private let settling = TaskSlot<Void, any Error>(label: "prewarm.settle")
    private var seededAt = ContinuousClock.now
    private var tunedAt: ContinuousClock.Instant?
    private var refreshing = false
    private let queue = DispatchQueue(label: "lodestar.prewarm", qos: .utility)

    private(set) var lastPredicted: [String] = []

    func focused(app: String) {
        model.observe(app)
        settling.settle(for: self, after: .seconds(Self.settle)) { $0.warmPredicted() }
        // `focused(app:)` already feeds `model.observe(app)` live; only re-read the 28-day log when retuning is due.
        if tunedAt.map({ $0.secondsElapsed >= Self.tuneInterval }) == true {
            refresh()
        }
    }

    package func boot() {
        onMain(after: .seconds(Self.bootDelay)) { [weak self] in
            self?.refresh()
        }
    }

    private func warmPredicted() {
        let predicted = model.predict(strategy, k: Self.count)
        lastPredicted = predicted
        guard !predicted.isEmpty else { return }
        let running = runningApps()
        let pids = predicted.compactMap { running[$0] }
        guard !pids.isEmpty else { return }
        queue.async { [weak self] in
            let began = ContinuousClock.now
            var warmed = 0
            for pid in pids where AXWarmer.warm(pid) {
                warmed += 1
            }
            let elapsed = began.secondsElapsed
            guard warmed > 0, elapsed >= Self.slowBatch else { return }
            DispatchQueue.main.async {
                self?.observations?.latency(surface: "prewarm", seconds: elapsed)
            }
        }
    }

    func refresh() {
        guard !refreshing, let log = observations?.log else { return }
        refreshing = true
        seededAt = ContinuousClock.now
        let retune = tunedAt.map { $0.secondsElapsed >= Self.tuneInterval } ?? true
        let current = tuning
        queue.async { [weak self] in
            let learned = NextApp.seed(from: log, retune: retune, current: current)
            let tuning = learned.tuning
            let scores = learned.scores
            var seeded = learned.model
            DispatchQueue.main.async {
                guard let self else { return }
                for app in self.model.history {
                    seeded.observe(app)
                }
                self.model = seeded
                self.tuning = tuning
                self.refreshing = false
                guard retune else { return }
                self.tunedAt = ContinuousClock.now
                self.strategy = NextApp.best(scores)
                if let chosen = scores.first(where: { $0.strategy == self.strategy }) {
                    Log.info("prewarm", [
                        "strategy": self.strategy.rawValue,
                        "switches": "\(chosen.switches)",
                        "hit3": String(format: "%.0f%%", chosen.hits[2] * 100),
                    ])
                }
            }
        }
    }
}
