import AppKit
import CoreGraphics
import CoreMediaIO
import LodestarCore
import LodestarRecords
import LodestarShell
import Stoic
import StoicTime

enum CameraProbe {
    private static var cached = false
    private static var cachedAt = Date.distantPast

    static func anyCameraRunning(now: Date = Moment.now.date) -> Bool {
        if now.timeIntervalSince(cachedAt) < 30 {
            return cached
        }
        cachedAt = now
        cached = probe()
        return cached
    }

    private static func probe() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain),
        )
        var dataSize: UInt32 = 0
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &dataSize) == 0,
              dataSize > 0 else { return false }
        let count = Int(dataSize) / MemoryLayout<CMIOObjectID>.size
        var devices = [CMIOObjectID](repeating: 0, count: count)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, dataSize, &used,
                                        &devices) == 0 else { return false }
        var running = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain),
        )
        for device in devices {
            var value: UInt32 = 0
            var valueUsed: UInt32 = 0
            let size = UInt32(MemoryLayout<UInt32>.size)
            if CMIOObjectGetPropertyData(device, &running, 0, nil, size, &valueUsed,
                                         &value) == 0, value != 0
            {
                return true
            }
        }
        return false
    }
}

/// CGEventPost resets the system idle clock (both taps, both state IDs), so presence reads hardware-only input.
enum PresenceProbe {
    static func userIsPresent(humanIdle: TimeInterval) -> Bool {
        var locked = false
        var onConsole = true
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
            locked = (session["CGSSessionScreenIsLocked"] as? Int ?? 0) != 0
            onConsole = (session["kCGSSessionOnConsoleKey"] as? Int ?? 1) != 0
        }
        return Coach.isPresent(humanIdle: humanIdle, screenLocked: locked,
                               displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
                               onConsole: onConsole)
    }
}

final class CoachController {
    var enabled = true {
        didSet {
            if !enabled {
                cancelSettle()
                dismissChip(record: false)
            }
        }
    }

    var observations: ObservationStore?

    var contextInputs: () -> (observations: Observations,
                              leaves: [Advisor.Leaf],
                              webRoutes: [String: String],
                              profileKeys: [String: String],
                              meetingsEnabled: Bool,
                              breathPaths: [String],
                              breaths: [Advisor.Breath])? = { nil }
    var applyEdit: (ConfigEdit) -> String? = { _ in "coach is not wired" }
    var engineQuiet: () -> Bool = { false }

    var suppressed: () -> Bool = { false }
    var inputWasHuman: () -> Bool = { true }
    var humanIdle: () -> TimeInterval = { 0 }
    var showChip: (Coach.Chip) -> Void = { _ in }
    var hideChip: () -> Void = {}
    var ownsSurface: () -> Bool = { true }
    var standingSinceFor: (String) -> Date = { _ in Moment.now.date }
    var flash: (String) -> Void = { _ in }
    var note: (String) -> Void = { _ in }
    var lessonDue: () -> Curriculum.Lesson? = { nil }
    var showLesson: (Curriculum.Lesson) -> Void = { _ in }
    var onParkedChange: () -> Void = {}
    var cameraRunning: () -> Bool = { CameraProbe.anyCameraRunning() }
    var present: (TimeInterval) -> Bool = { PresenceProbe.userIsPresent(humanIdle: $0) }

    static let cueWaitDays = 4.0
    static let refreshInterval: TimeInterval = 30 * 60

    private(set) var standing: Recommendation?
    private var standingSince = Date.distantPast
    private(set) var chipVisible = false
    private var chipHide: DispatchWorkItem?
    private var chipSeen: DispatchWorkItem?
    private var settleWork: DispatchWorkItem?
    private var lastShownAt = Date.distantPast
    private var loggedHolds: Set<Coach.Hold> = []
    private var offerCounted = false
    private var ignoreRecorded = false
    private var refreshedAt = Date.distantPast
    private var refreshing = false
    private let clock: Clock

    init(clock: Clock = .live) {
        self.clock = clock
    }

    func stand(_ rec: Recommendation, since: Date) {
        standing = rec
        standingSince = since
        offerCounted = false
        ignoreRecorded = false
        loggedHolds = []
        onParkedChange()
    }

    #if DEBUG
        private var demo = false
    #endif

    private var isDemo: Bool {
        #if DEBUG
            demo
        #else
            false
        #endif
    }

    #if DEBUG
        func armDemo(_ rec: Recommendation) {
            stand(rec, since: .distantPast)
            demo = true
        }
    #endif

    var parkedHeadline: String? {
        guard enabled, !chipVisible, let standing, let observations, isDemo || observations.observations.ledger.contains(where: {
            $0.id == "\(standing.kind.rawValue):\(standing.target)" && $0.offers > 0
        }) else { return nil }
        return Coach.chip(for: standing, observations: observations.observations).headline
    }

    func noteBoundary(app: String?) {
        refreshIfStale()
        considerShowing(cueApp: app, cueHost: nil)
    }

    func noteWebOpen(host: String?) {
        refreshIfStale()
        considerShowing(cueApp: nil, cueHost: host)
    }

    func surfaceClaimed() {
        cancelSettle()
        dismissChip(record: false)
    }

    func lodeDoubleTapped() {
        guard enabled, chipVisible, let rec = standing, let edit = rec.edit else { return }
        dismissChip(record: false)
        if let problem = applyEdit(edit) {
            flash("✕ \(problem)")
            return
        }
        if !isDemo {
            observations?.coach(action: "accepted", rec: rec, at: clock.now())
        }
        endDemo()
        standing = nil
        onParkedChange()
        scheduleRefresh(after: 5)
    }

    func lodeDelete() -> Bool {
        guard enabled, chipVisible, let rec = standing else { return false }
        dismissChip(record: false)
        if !isDemo {
            observations?.coach(action: "never", rec: rec, at: clock.now())
        }
        endDemo()
        note(Coach.declinedNote)
        standing = nil
        onParkedChange()
        return true
    }

    private func endDemo() {
        #if DEBUG
            demo = false
        #endif
    }

    func presentParked() {
        guard enabled, let rec = standing else { return }
        show(rec, countable: false)
    }

    private func moment(for rec: Recommendation) -> Coach.Moment {
        let now = clock.now()
        let ledger = isDemo ? [] : (observations?.observations.ledger ?? [])
        let entry = ledger.first { $0.id == "\(rec.kind.rawValue):\(rec.target)" }
        let answered = ledger.compactMap(\.lastAnsweredAt).max()
        let offered = ledger.map(\.lastOfferedAt).filter { $0 != .distantPast }.max()
        let thisOffered = entry.flatMap {
            $0.lastOfferedAt == .distantPast ? nil : $0.lastOfferedAt
        }
        return Coach.Moment(
            enabled: enabled, chipVisible: chipVisible, offerSpent: offerCounted,
            sinceLastShown: now.timeIntervalSince(lastShownAt),
            sinceAnswered: answered.map(now.timeIntervalSince) ?? .infinity,
            sinceOffered: offered.map(now.timeIntervalSince) ?? .infinity,
            sinceThisOffered: thisOffered.map(now.timeIntervalSince) ?? .infinity,
            channelOffers: ledger.reduce(0) { $0 + $1.offers },
            thisOffers: entry?.offers ?? 0,
            thisStoodFull: entry?.lastShowingStood ?? false,
            engineQuiet: engineQuiet(), cameraRunning: cameraRunning(),
            present: present(humanIdle()),
            inputWasHuman: inputWasHuman(),
            pacingScale: isDemo ? 1.0 : (observations.map {
                Coach.pacingScale(observations: $0.observations, kind: rec.kind, now: now)
            } ?? 1.0),
        )
    }

    private func considerShowing(cueApp: String?, cueHost: String?) {
        guard !suppressed() else { return }
        guard let rec = standing else {
            considerLesson()
            return
        }
        let hold = Coach.hold(moment(for: rec))
        guard hold == .speak else {
            if loggedHolds.insert(hold).inserted {
                Log.info("coach", ["held": "\(hold)", "target": rec.target])
            }
            return
        }
        let scale = isDemo ? 1.0 : (observations.map {
            Coach.pacingScale(observations: $0.observations, kind: rec.kind, now: clock.now())
        } ?? 1.0)
        if let cue = Coach.cue(for: rec),
           clock.now().timeIntervalSince(standingSince) < Self.cueWaitDays * scale * 86400
        {
            switch cue {
            case let .app(name): guard cueApp == name.lowercased() else { return }
            case let .host(host): guard cueHost == host.lowercased() else { return }
            case .meeting:
                let appHit = cueApp.map { Meetings.meetingApps.contains($0) } ?? false
                let hostHit = cueHost.map { Meetings.isMeetingHost($0) } ?? false
                guard appHit || hostHit else { return }
            }
        }
        armSettle(rec)
    }

    private func considerLesson() {
        guard enabled, !chipVisible, !isDemo, let lesson = lessonDue(), engineQuiet(), !cameraRunning(), present(humanIdle()), inputWasHuman() else { return }
        cancelSettle()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            settleWork = nil
            guard enabled, !suppressed(), standing == nil, !chipVisible,
                  engineQuiet(), !cameraRunning(), present(humanIdle()),
                  let due = lessonDue(), due == lesson else { return }
            showLesson(due)
        }
        settleWork = work
        clock.after(Coach.settleSeconds, work)
    }

    private func armSettle(_ rec: Recommendation) {
        cancelSettle()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            settleWork = nil
            guard enabled, !suppressed(), let standing,
                  standing.kind == rec.kind, standing.target == rec.target,
                  Coach.hold(self.moment(for: rec)) == .speak else { return }
            show(rec)
        }
        settleWork = work
        clock.after(Coach.settleSeconds, work)
    }

    private func cancelSettle() {
        settleWork?.cancel()
        settleWork = nil
    }

    private func show(_ rec: Recommendation, countable: Bool = true) {
        guard let observations else { return }
        let chip = Coach.chip(for: rec, observations: observations.observations)
        chipVisible = true
        lastShownAt = clock.now()
        if countable {
            ignoreRecorded = false
        }
        showChip(chip)
        onParkedChange()
        if countable {
            let seen = DispatchWorkItem { [weak self] in self?.countOffer(rec) }
            chipSeen?.cancel()
            chipSeen = seen
            clock.after(Coach.seenSeconds, seen)
        }
        let work = DispatchWorkItem { [weak self] in self?.dismissChip(record: true) }
        chipHide?.cancel()
        chipHide = work
        clock.after(Coach.chipSeconds, work)
    }

    private func countOffer(_ rec: Recommendation) {
        guard chipVisible, !offerCounted else { return }
        guard Coach.offerCounts(stoodFor: Coach.seenSeconds,
                                ownsSurface: ownsSurface(),
                                present: present(humanIdle()))
        else {
            dismissChip(record: false)
            return
        }
        if !isDemo {
            observations?.coach(action: "offered", rec: rec, at: clock.now())
        }
        if rec.kind == standing?.kind, rec.target == standing?.target {
            offerCounted = true
        }
    }

    private func dismissChip(record: Bool) {
        chipHide?.cancel()
        chipHide = nil
        chipSeen?.cancel()
        chipSeen = nil
        if record, offerCounted, !ignoreRecorded, chipVisible,
           let rec = standing, !isDemo
        {
            ignoreRecorded = true
            observations?.coach(action: "ignored", rec: rec, at: clock.now())
        }
        guard chipVisible else { return }
        chipVisible = false
        if ownsSurface() {
            hideChip()
        }
        onParkedChange()
    }

    private func refreshIfStale() {
        guard clock.now().timeIntervalSince(refreshedAt) >= Self.refreshInterval else { return }
        refresh()
    }

    func scheduleRefresh(after seconds: TimeInterval) {
        clock.after(seconds, DispatchWorkItem { [weak self] in self?.refresh() })
    }

    func refresh() {
        guard enabled, !refreshing, !isDemo, let inputs = contextInputs() else { return }
        refreshing = true
        let now = clock.now()
        refreshedAt = now
        let log = observations?.log
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let events = log?.snapshot(days: EventLog.advisorWindowDays) ?? []
            let context = Advisor.Context(
                observations: inputs.observations, events: events,
                leaves: inputs.leaves, webRoutes: inputs.webRoutes,
                profileKeys: inputs.profileKeys,
                meetingsEnabled: inputs.meetingsEnabled,
                breathPaths: inputs.breathPaths,
                breaths: inputs.breaths,
            )
            let recommendations = Advisor.recommend(context)
            let offer = Coach.standingOffer(observations: inputs.observations,
                                            recommendations: recommendations,
                                            now: now)
            let slotBusy = Coach.slotBusy(observations: inputs.observations, now: now)
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshing = false
                let changed = offer?.target != self.standing?.target
                    || offer?.kind != self.standing?.kind
                if changed {
                    if self.chipVisible {
                        self.dismissChip(record: false)
                    }
                    self.standing = offer
                    self.standingSince = offer.map {
                        self.standingSinceFor("\($0.kind.rawValue):\($0.target)")
                    } ?? .distantPast
                    self.offerCounted = false
                    self.ignoreRecorded = false
                    self.loggedHolds = []
                    self.onParkedChange()
                    if let offer {
                        Log.info("coach", [
                            "standing": "\(offer.kind.rawValue):\(offer.target)",
                            "seconds": "\(Int(offer.secondsPerWeek.rounded()))",
                            "candidates": "\(recommendations.count)",
                        ])
                    } else {
                        Log.info("coach", [
                            "standing": "none",
                            "why": slotBusy ? "a habit is still being learned"
                                : "no candidate cleared the gates",
                            "candidates": "\(recommendations.count)",
                        ])
                    }
                }
            }
        }
    }
}
