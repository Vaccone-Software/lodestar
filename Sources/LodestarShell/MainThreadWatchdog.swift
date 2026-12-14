import Foundation
import LodestarCore
import Stoic

package final class MainThreadWatchdog {
    let interval: TimeInterval
    let ceiling: TimeInterval
    let launchCeiling: TimeInterval
    package enum Response: Equatable {
        case abort
        case logOnly
    }

    package var response = Response.abort
    package var onStall: ((TimeInterval) -> Void)?
    var onLogged: (() -> Void)?

    private func stalled(for seconds: TimeInterval) {
        if let onStall {
            onStall(seconds); return
        }
        switch response {
        case .abort:
            Log.error("main thread stalled", ["seconds": seconds, "stage": LaunchStages.shared.current ?? "run",
                                              "action": "aborting so launchd relaunches; see the crash report"])
            abort()
        case .logOnly:
            Log.error("main thread stalled", ["seconds": seconds, "stage": LaunchStages.shared.current ?? "run",
                                              "action": "safe mode: not aborting, the last launches did not finish"])
            onLogged?()
        }
    }

    let lateThreshold: TimeInterval
    var onLate: (TimeInterval, Bool, [Sample]) -> Void = { seconds, launch, samples in
        Log.error("main thread late", ["ms": Int(seconds * 1000), "during": launch ? "launch" : "run",
                                       "samples": samples.count])
        // Symbols are looked up only after main answers: the lookup can wait on a lock main holds.
        for sample in samples {
            Log.error("main thread was", ["after-ms": Int(sample.after * 1000),
                                          "stack": StackSampler.names(sample.addresses).joined(separator: " ← ")])
        }
    }

    struct Sample: Equatable {
        let after: TimeInterval
        let addresses: [UInt]
    }

    var sampler: (() -> [UInt]?)?
    static let sampleEvery: TimeInterval = 1
    static let samplesPerWait = 4

    // A clock that stops while the Mac sleeps: on wall time a lid closed mid-ping aborted the app on wake.
    private let clock: AnyClock
    typealias Instant = AnyClock.Instant
    private let pause: ((TimeInterval) -> Void)?
    private let target: DispatchQueue

    private var thread: Thread?
    private let lock = NSLock()
    private let answeredSignal = DispatchSemaphore(value: 0)
    private let wakeSignal = DispatchSemaphore(value: 0)
    private var activityToken: UUID?
    private var answeredAt: Instant?
    private var isRunning = false
    private var running: Bool {
        get { lock.withLock { isRunning } }
        set { lock.withLock { isRunning = newValue } }
    }

    package init(interval: TimeInterval = 2.0, ceiling: TimeInterval = 8, launchCeiling: TimeInterval = 60,
                 lateThreshold: TimeInterval = 1, clock: AnyClock = .suspending,
                 pause: ((TimeInterval) -> Void)? = nil,
                 target: DispatchQueue = .main)
    {
        self.clock = clock
        self.pause = pause
        self.target = target
        self.interval = interval
        self.ceiling = ceiling
        self.launchCeiling = max(ceiling, launchCeiling)
        self.lateThreshold = lateThreshold
    }

    package func start() {
        guard thread == nil else { return }
        if sampler == nil, target === DispatchQueue.main, Thread.isMainThread {
            let main = StackSampler.current()
            sampler = { main.addresses() }
        }
        if pause == nil, activityToken == nil {
            let wake = wakeSignal
            activityToken = SessionActivity.shared.observe { quiet in
                if !quiet {
                    wake.signal()
                }
            }
        }
        running = true
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "lodestar.watchdog"
        thread.qualityOfService = .utility
        thread.start()
        self.thread = thread
    }

    package func stop() {
        running = false
        if let token = activityToken {
            SessionActivity.shared.remove(token)
            activityToken = nil
        }
        answeredSignal.signal()
        wakeSignal.signal()
        thread = nil
    }

    enum Verdict: Equatable {
        case waiting
        case answered(late: Duration?)
        case stalled
    }

    static func judge(asked: Instant, now: Instant, answered: Instant?,
                      limit: Duration, lateThreshold: Duration) -> Verdict
    {
        if let answered {
            let took = asked.duration(to: answered)
            return .answered(late: took >= lateThreshold ? took : nil)
        }
        return asked.duration(to: now) >= limit ? .stalled : .waiting
    }

    static let step: TimeInterval = 0.05

    static func seconds(_ duration: Duration) -> TimeInterval {
        TimeInterval(duration.components.seconds) + TimeInterval(duration.components.attoseconds) / 1e18
    }

    private func loop() {
        var limit = launchCeiling
        var launching = true
        while running {
            // While display is asleep or screen is locked in production, suspend watchdog pings completely.
            if pause == nil, SessionActivity.shared.isQuiet {
                _ = wakeSignal.wait(timeout: .distantFuture)
                continue
            }
            // Drain any stale answer signal from a previous cycle before sending the next ping.
            if pause == nil {
                while answeredSignal.wait(timeout: .now()) == .success {}
            }
            lock.lock()
            answeredAt = nil
            lock.unlock()
            let asked = clock.now
            let notify = pause == nil
            target.async { [weak self] in
                guard let self else { return }
                lock.lock()
                answeredAt = clock.now
                lock.unlock()
                if notify {
                    answeredSignal.signal()
                }
            }
            var verdict = Verdict.waiting
            var samples: [Sample] = []
            var nextLook = lateThreshold
            while running, verdict == .waiting {
                if let pause {
                    pause(Self.step)
                } else {
                    let waitedSoFar = Self.seconds(asked.duration(to: clock.now))
                    let nextWake = min(limit, samples.count < Self.samplesPerWait ? nextLook : limit)
                    let remain = max(Self.step, nextWake - waitedSoFar)
                    _ = answeredSignal.wait(timeout: .now() + remain)
                }
                lock.lock()
                let answer = answeredAt
                lock.unlock()
                let now = clock.now
                verdict = Self.judge(asked: asked, now: now, answered: answer,
                                     limit: .seconds(limit), lateThreshold: .seconds(lateThreshold))
                let waited = Self.seconds(asked.duration(to: now))
                if verdict == .waiting, answer == nil, waited >= nextLook, samples.count < Self.samplesPerWait,
                   let sampler
                {
                    if let addresses = sampler() {
                        samples.append(Sample(after: waited, addresses: addresses))
                    }
                    nextLook = waited + Self.sampleEvery
                }
            }
            guard running else { return }
            switch verdict {
            case .stalled:
                stalled(for: limit)
            case let .answered(late?):
                onLate(Self.seconds(late), launching, samples)
            case .answered(nil), .waiting:
                break
            }
            limit = ceiling
            launching = false
            if let pause {
                pause(interval)
            } else {
                _ = wakeSignal.wait(timeout: .now() + interval)
            }
        }
    }
}
