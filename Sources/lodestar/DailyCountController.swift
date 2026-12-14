import AppKit
import LodestarConfig
import LodestarCore
import LodestarShell
import Stoic
import StoicHTTP

final class DailyCountController {
    private let eligible: Bool
    private let clock: Clock
    private let client: HTTPClient
    private let random: RandomSource

    var enabled = true {
        didSet {
            guard enabled != oldValue else { return }
            if !enabled {
                cancelSend()
                if stateKnown() {
                    var record = read()
                    record.pending = nil
                    write(record)
                }
            }
            handledUntil = nil
        }
    }

    var channel: () -> Updater.Channel = { .stable }
    var lastHumanKeyAt: () -> Date = { .distantPast }
    var stateKnown: () -> Bool = { false }
    var read: () -> DailyCount.Record = { DailyCount.Record() }
    var write: (DailyCount.Record) -> Void = { _ in }
    var evidence: () -> [Date?] = { [] }

    private var handledUntil: Date?
    private var sendWork: DispatchWorkItem?
    private var sending = false
    private(set) var inFlight: Task<Void, Never>?
    private var retries: Schedule.Stepper?
    private var wakeObserver: NSObjectProtocol?

    init(eligible: Bool = DailyCount.thisProcessIsEligible(), clock: Clock = .live,
         client: HTTPClient = DailyCount.client(), random: RandomSource = .system)
    {
        self.eligible = eligible
        self.clock = clock
        self.client = client
        self.random = random
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    func start() {
        guard eligible, wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main,
        ) { [weak self] _ in
            self?.resume()
        }
        resume()
    }

    func stateSettled() {
        guard wakeObserver != nil else { return }
        resume()
    }

    func used(byHand: Bool? = nil) {
        guard eligible, enabled else { return }
        let now = clock.now()
        if let handledUntil, now < handledUntil {
            return
        }
        let human = byHand ?? (now.timeIntervalSince(lastHumanKeyAt()) <= DailyCount.handWindow)
        guard human, stateKnown() else { return }
        var record = read()
        if record.installedAt == nil {
            record.installedAt = DailyCount.installedAt(evidence: evidence(), now: now)
            write(record)
        }
        let delay = Double.random(in: 0 ... DailyCount.maximumDelay, using: &generator)
        switch DailyCount.use(record, now: now, enabled: enabled, delay: delay) {
        case .nothing:
            handledUntil = Self.nextUTCMidnight(after: now)
        case let .schedule(pending):
            record.pending = pending
            write(record)
            handledUntil = Self.nextUTCMidnight(after: now)
            Log.info("daily-count", ["waiting-minutes": Int(pending.due.timeIntervalSince(now) / 60)])
            scheduleSend(at: pending.due)
        }
    }

    private lazy var generator = random.generator()

    private func resume() {
        guard eligible, enabled, stateKnown() else { return }
        let now = clock.now()
        var record = read()
        let live = DailyCount.live(record.pending, now: now)
        if live != record.pending {
            record.pending = live
            write(record)
        }
        guard let live else { return }
        handledUntil = Self.nextUTCMidnight(after: now)
        scheduleSend(at: max(live.due, now.addingTimeInterval(Self.settle)))
    }

    static let settle: TimeInterval = 60

    private func scheduleSend(at due: Date) {
        sendWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.sendIfDue() }
        sendWork = work
        clock.after(max(0, due.timeIntervalSince(clock.now())), work)
    }

    private func cancelSend() {
        sendWork?.cancel()
        sendWork = nil
        retries = nil
    }

    private func sendIfDue() {
        sendWork = nil
        guard eligible, enabled, !sending, stateKnown() else { return }
        let now = clock.now()
        let record = read()
        guard DailyCount.isDue(record.pending, now: now), let pending = record.pending else {
            if record.pending != nil, DailyCount.live(record.pending, now: now) == nil {
                var cleared = record
                cleared.pending = nil
                write(cleared)
            }
            return
        }
        guard let installedAt = record.installedAt else { return }
        let payload = DailyCount.Payload(channel: channel(), age: DailyCount.Age(installedAt: installedAt, now: now))
        sending = true
        let client = client
        inFlight = Task { @MainActor [weak self] in
            let outcome: DailyCount.Outcome
            do {
                outcome = try await DailyCount.classify(client.send(payload.httpRequest))
            } catch {
                outcome = DailyCount.classify(error)
            }
            self?.finish(outcome, day: pending.day)
        }
    }

    private func finish(_ outcome: DailyCount.Outcome, day: String) {
        sending = false
        Log.info("daily-count", ["outcome": "\(outcome)"])
        guard stateKnown() else { return }
        var record = read()
        switch outcome {
        case .counted, .refused:
            retries = nil
            if outcome == .counted {
                record.lastSentDay = max(record.lastSentDay ?? "", day)
            }
            if record.pending?.day == day {
                record.pending = nil
            }
            write(record)
        case .later:
            var walk = retries ?? DailyCount.retrySchedule.makeStepper(random: random.generator())
            guard let delay = walk.next(elapsed: .zero) else {
                retries = nil
                return
            }
            retries = walk
            scheduleSend(at: clock.now().addingTimeInterval(delay.inSeconds))
        }
    }

    static func nextUTCMidnight(after date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? date.addingTimeInterval(86400)
    }
}
