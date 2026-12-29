import Foundation
import LodestarCore
import LodestarText
import Stoic
import StoicStore
import StoicTime

public final class ObservationStore {
    public static let defaultFile = Paths.data.appendingPathComponent(RecordFiles.observationsFile)

    public let file: URL
    public let vault: Vault
    private let fileSystem: any FileSystem
    private var viewFile: SealedValueFile {
        SealedValueFile(url: file, ring: vault.ring(.logbook), fileSystem: fileSystem, durability: .standard)
    }

    private let viewBlocked = Locked(false)
    private var heldForView: [ObservationEvent] = []
    public let log: EventLog
    public let healthLog: EventLog
    public private(set) var observations = Observations()
    private var pendingSave: Task<Void, Never>?
    private var enabled = true
    private let saveQueue = DispatchQueue(label: "lodestar.observations", qos: .utility)
    private let rollupQueue = DispatchQueue(label: "lodestar.observations.rollup", qos: .utility)
    var rollupWillRun: (@Sendable () -> Void)?

    public init(file: URL = ObservationStore.defaultFile, vault: Vault, log: EventLog? = nil,
                healthLog: EventLog? = nil, fileSystem: any FileSystem = OwnerOnly.fileSystem)
    {
        self.file = file
        self.vault = vault
        self.fileSystem = fileSystem
        self.log = log ?? EventLog(file: file.deletingLastPathComponent().appendingPathComponent("events.jsonl"),
                                   ring: vault.ring(.logbook), archiveRing: vault.ring(.health),
                                   fileSystem: fileSystem)
        let health = healthLog ?? EventLog(file: file.deletingLastPathComponent()
            .appendingPathComponent(Self.healthLogName), ring: vault.ring(.health), fileSystem: fileSystem)
        health.excludedFromBackup = false
        health.behavioralBound = Int64.max
        self.healthLog = health
    }

    public static let healthLogBase = "health-events"
    public static let healthLogName = healthLogBase + ".jsonl"

    public func setLogbookBound(_ bytes: Int64) {
        let shrank = bytes < log.behavioralBound
        log.behavioralBound = bytes
        if shrank, enabled {
            log.compactSoon()
        }
    }

    public func allEvents() -> [ObservationEvent] {
        Self.allEvents(log, healthLog)
    }

    private static func allEvents(_ log: EventLog, _ healthLog: EventLog) -> [ObservationEvent] {
        var events: [ObservationEvent] = []
        log.readAll(into: &events)
        healthLog.readAll(into: &events)
        events.sort { $0.t < $1.t }
        return events
    }

    public func moveHealthOutOfTheRing() {
        let marker = file.deletingLastPathComponent().appendingPathComponent(".health-split")
        guard !FileManager.default.fileExists(atPath: marker.path), log.ring.keyring() != nil, healthLog.ring.keyring() != nil else { return }
        let seen = Set(healthLog.readAll().map { HealthKey($0) })
        let legacy = log.readAll().filter { ObservationEvent.healthKinds.contains($0.kind) }
        for event in legacy where !seen.contains(HealthKey(event)) {
            healthLog.append(event)
        }
        healthLog.flush()
        let kept = Set(healthLog.readAll().map { HealthKey($0) })
        guard legacy.allSatisfy({ kept.contains(HealthKey($0)) }) else {
            Log.error("observations: the health log did not take every event — the ring keeps them")
            return
        }
        let taken = log.extract(kinds: ObservationEvent.healthKinds)
        healthLog.compact()
        Log.attempt("observations: could not write the marker that the health events were moved") {
            try Data().write(to: marker)
        }
        if !taken.isEmpty {
            Log.info("observations: moved \(taken.count) health events out of the ring")
        }
    }

    private struct HealthKey: Hashable {
        let t: TimeInterval
        let kind: ObservationEvent.Kind
        init(_ event: ObservationEvent) {
            t = event.t.timeIntervalSince1970; kind = event.kind
        }
    }

    public func setEnabled(_ on: Bool) {
        enabled = on
        if !on {
            pendingSave?.cancel()
            pendingSave = nil
            saveQueue.sync {}
        }
    }

    public func tendSoon() {
        if enabled {
            rollupSoon()
            log.compactSoon()
        }
        if healthEnabled {
            healthLog.compactSoon()
        }
    }

    public func load(compacting: Bool = true) {
        if compacting {
            tendSoon()
        }
        loadView()
    }

    private func loadView() {
        let stored = viewFile.read()
        if case .unavailable = stored {
            viewBlocked.withLock { $0 = true }
            return
        }
        var data: [UInt8]?
        var reason: String?
        switch stored {
        case let .value(bytes, _): data = bytes
        case let .unreadable(why): reason = why
        case .absent, .unavailable: break
        }
        if let data, let decoded = try? JSONDecoder().decode(Observations.self, from: Data(data)),
           decoded.version == Observations.currentVersion
        {
            observations = decoded
            settleView()
            return
        }
        let existed = data != nil || reason != nil
        if existed {
            let quarantine = Quarantine.setAside(file)
            Log.error("observations: \(file.lastPathComponent) would not decode — quarantined at \(quarantine.lastPathComponent), replaying the ring")
        }
        viewBlocked.withLock { $0 = false }
        heldForView = []
        let events = log.readAll()
        if !events.isEmpty {
            Log.info("observations: rebuilding view from \(events.count) events")
            observations = Observations.rebuild(from: events)
            saveSoon()
        } else if existed {
            Log.error("observations: the ring is empty — starting fresh; the quarantined file holds the history")
        }
    }

    public func expectLoad() {
        viewBlocked.withLock { $0 = true }
    }

    public func resume() {
        guard viewBlocked.withLock({ $0 }) else { return }
        loadView()
    }

    private func settleView() {
        viewBlocked.withLock { $0 = false }
        let held = heldForView
        heldForView = []
        for event in held {
            observations.apply(event)
        }
        if !held.isEmpty {
            saveSoon()
        }
    }

    public func chainCompleted(_ letters: [String], gaps: [TimeInterval], peeked: Bool,
                               at now: Date = Moment.now.date)
    {
        var event = ObservationEvent(t: now, kind: .chain)
        event.chain = letters.map { $0.lowercased() }
        event.gaps = gaps
        event.peeked = peeked
        record(event)
    }

    public func chainAbandoned(_ letters: [String], hover: TimeInterval,
                               at now: Date = Moment.now.date)
    {
        guard !letters.isEmpty else { return }
        var event = ObservationEvent(t: now, kind: .abandon)
        event.chain = letters.map { $0.lowercased() }
        event.hover = hover
        record(event)
    }

    public func wrongKey(after letters: [String], pressed: String, at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .wrongKey)
        event.chain = letters.map { $0.lowercased() }
        event.pressed = pressed.lowercased()
        record(event)
    }

    public func reached(_ app: String, via route: Observations.Route,
                        cost: Observations.LauncherCost? = nil, at now: Date = Moment.now.date)
    {
        var event = ObservationEvent(t: now, kind: .reach)
        event.app = app.lowercased()
        event.route = route.rawValue
        if let cost {
            event.typed = cost.typed
            event.queryPrefix = cost.prefix
            event.rank = cost.rank
            event.listLength = cost.listLength
            event.openToFirstKey = cost.openToFirstKey
            event.openToCommit = cost.openToCommit
        }
        record(event)
    }

    public func breathRestored(path: String, apps: [String], at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .reach)
        event.route = Observations.Route.breath.rawValue
        event.chain = [path.lowercased()]
        event.apps = apps.map { $0.lowercased() }
        event.app = event.apps?.first
        record(event)
    }

    public func composed(app: String, beside: [String], at now: Date = Moment.now.date) {
        let arrival = app.lowercased()
        let others = Set(beside.map { $0.lowercased() }).subtracting([arrival, ""])
        guard !arrival.isEmpty, !others.isEmpty else { return }
        var event = ObservationEvent(t: now, kind: .compose)
        event.app = arrival
        event.apps = others.sorted()
        record(event)
    }

    public func edited(action: String, kind: String?, app: String, via: String? = nil,
                       mark: String? = nil, stood: TimeInterval? = nil, sort: String? = nil,
                       at now: Date = Moment.now.date)
    {
        var event = ObservationEvent(t: now, kind: .editor)
        event.change = sort
        event.action = action
        event.rec = kind
        event.app = app.lowercased()
        event.row = via
        event.source = mark
        event.seconds = stood.map { ($0 * 10).rounded() / 10 }
        record(event)
    }

    public func launcherAbandoned(typed: Int, at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .launcherAbandon)
        event.typed = typed
        record(event)
    }

    public func selected(app: String, action: String, source: String,
                         outcome: String?, typed: Int, seconds: TimeInterval,
                         matches: Int? = nil, firstKey: TimeInterval? = nil,
                         entryChips: Int? = nil, pointerOn: Bool? = nil,
                         at now: Date = Moment.now.date)
    {
        var event = ObservationEvent(t: now, kind: .select)
        event.pointerOn = pointerOn
        event.app = app.lowercased()
        event.action = action
        event.source = source
        event.row = outcome
        event.typed = typed
        event.seconds = seconds
        event.listLength = matches
        event.openToFirstKey = firstKey
        event.rank = entryChips
        record(event)
    }

    public func scrolled(app: String, seconds: TimeInterval, keys: Int, pages: Int,
                         ends: Int, aims: Int, aimsLanded: Int, aimsAway: Int,
                         exit: String, at now: Date = Moment.now.date)
    {
        var event = ObservationEvent(t: now, kind: .scroll)
        event.app = app.lowercased()
        event.seconds = seconds
        event.keys = keys
        event.pages = pages
        event.ends = ends
        event.aims = aims
        event.aimsLanded = aimsLanded
        event.aimsAway = aimsAway
        event.action = exit
        record(event)
    }

    public func drafted(app: String, door: String, action: String, row: String?,
                        seconds: TimeInterval, typed: Int, words: Int, backspaces: Int,
                        switches: Int, pointerActs: Int = 0, firstKey: TimeInterval?, firstWord: TimeInterval?,
                        warm: Bool, peakDb: Double? = nil, editing: Draft.EditingStyle,
                        at now: Date = Moment.now.date)
    {
        var event = ObservationEvent(t: now, kind: .draft)
        event.app = app.lowercased()
        event.source = door
        event.action = action
        event.row = row
        event.seconds = seconds
        event.typed = typed
        event.words = words
        event.backspaces = backspaces
        event.switches = switches
        event.pointerActs = pointerActs
        event.openToFirstKey = firstKey
        event.firstWord = firstWord
        event.warm = warm
        event.peakDb = peakDb
        event.editing = editing.rawValue
        record(event)
    }

    public func verbUsed(_ verb: String, at now: Date = Moment.now.date) {
        guard !verb.isEmpty else { return }
        var event = ObservationEvent(t: now, kind: .verb)
        event.verb = verb
        record(event)
    }

    public func pasted(app: String, action: String, source: String?, row: String?,
                       rank: Int?, typed: Int, seconds: TimeInterval,
                       firstKey: TimeInterval?, matches: Int? = nil, visible: Int? = nil,
                       recents: Int? = nil, depth: Int? = nil,
                       closed: String? = nil, after: String? = nil, at now: Date = Moment.now.date)
    {
        var event = ObservationEvent(t: now, kind: .paste)
        event.app = app.lowercased()
        event.action = action
        event.source = source
        event.row = row
        event.rank = rank
        event.typed = typed
        event.seconds = seconds
        event.openToFirstKey = firstKey
        event.matches = matches
        event.visible = visible
        event.recents = recents
        event.depth = depth
        event.closed = closed
        event.after = after
        record(event)
    }

    public func webOpened(host: String?, profile: String?, source: String, row: String? = nil,
                          at now: Date = Moment.now.date)
    {
        var event = ObservationEvent(t: now, kind: .web)
        event.host = host?.lowercased()
        event.profile = profile
        event.source = source
        event.row = row
        record(event)
    }

    public func focused(app: String, road: String? = nil, pulled: Bool? = nil,
                        at now: Date = Moment.now.date)
    {
        var event = ObservationEvent(t: now, kind: .focus)
        event.app = app.lowercased()
        event.route = road
        event.pulled = pulled
        record(event)
    }

    public func meetingChip(action: String, provider: String, decider: String?,
                            lead: Double? = nil, at now: Date = Moment.now.date)
    {
        var event = ObservationEvent(t: now, kind: .meeting)
        event.action = action
        event.app = provider
        event.row = decider
        event.lead = lead
        record(event)
    }

    public func epochBumped(address letters: [String], change: String,
                            to: [String]? = nil, at now: Date = Moment.now.date)
    {
        var event = ObservationEvent(t: now, kind: .epoch)
        event.address = Observations.key(letters)
        event.change = change
        if let to {
            event.chain = to.map { $0.lowercased() }
        }
        event.epoch = observations.epoch + 1
        record(event)
    }

    public func coach(action: String, rec: Recommendation, at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .coach)
        event.action = action
        event.rec = rec.kind.rawValue
        event.app = rec.target
        event.seconds = rec.secondsPerWeek
        switch rec.edit {
        case let .bindTarget(chain, _), let .removeChain(chain):
            event.address = Observations.key(chain)
        case let .supersede(_, new, _):
            event.address = Observations.key(new)
        case let .composeBreath(_, path):
            event.address = Observations.key(path.map(String.init))
        case let .closeRoad(_, chain):
            event.address = Observations.key(chain)
        case .addRoute, .enableMeetings, nil:
            break
        }
        record(event)
    }

    private func predatesClear(_ start: Date) -> Bool {
        healthClearedAt.map { start < $0 } ?? false
    }

    public func healthPulse(_ event: ObservationEvent) {
        guard event.kind == .pulse, !predatesClear(event.t) else { return }
        recordHealth(event)
    }

    public func healthWindow(_ event: ObservationEvent) {
        guard event.kind == .window, !predatesClear(event.t) else { return }
        recordHealth(event)
    }

    public func voice(_ stats: VoiceStats, app: String?, at start: Date) {
        guard !predatesClear(start) else { return }
        var event = ObservationEvent(t: start, kind: .voice)
        event.voice = stats
        event.app = app
        recordHealth(event)
    }

    public func clickPulse(_ event: ObservationEvent) {
        guard event.kind == .clicks, !predatesClear(event.t) else { return }
        recordHealth(event)
    }

    public func era(_ event: ObservationEvent) {
        guard event.kind == .era else { return }
        recordHealth(event)
    }

    public func blind(_ event: ObservationEvent) {
        guard event.kind == .blind else { return }
        recordHealth(event)
    }

    public func setHealthEnabled(_ on: Bool) {
        healthEnabled = on
    }

    private var healthEnabled = true
    private var healthClearedAt: Date?

    public func latency(surface: String, seconds: TimeInterval, at now: Date = Moment.now.date) {
        guard seconds > 0, !surface.isEmpty else { return }
        var event = ObservationEvent(t: now, kind: .latency)
        event.verb = surface
        event.seconds = seconds
        record(event)
    }

    private func recordHealth(_ event: ObservationEvent) {
        guard healthEnabled else { return }
        healthLog.append(event)
    }

    private func record(_ event: ObservationEvent) {
        guard enabled else { return }
        log.append(event)
        observations.apply(event)
        if viewBlocked.withLock({ $0 }) {
            heldForView.append(event)
        }
        saveSoon()
    }

    public var rollupFile: URL {
        file.deletingLastPathComponent().appendingPathComponent(RecordFiles.rollupsFile)
    }

    public func rollupSoon(now: Date = Moment.now.date) {
        guard enabled else { return }
        rollupQueue.async { [rollupFile, fileSystem, ring = vault.ring(.logbook), log, healthLog, rollupWillRun] in
            rollupWillRun?()
            let outcome = Self.roll(log: log, healthLog: healthLog, file: rollupFile, ring: ring,
                                    fileSystem: fileSystem, now: now)
            if !outcome.added.isEmpty {
                Log.info("rollup", ["archived": outcome.added.joined(separator: " ")])
            }
        }
    }

    @discardableResult
    public func roll(now: Date = Moment.now.date) -> Rollup.Outcome {
        rollupQueue.sync {
            Self.roll(log: log, healthLog: healthLog, file: rollupFile, ring: vault.ring(.logbook),
                      fileSystem: fileSystem, now: now)
        }
    }

    private static func roll(log: EventLog, healthLog: EventLog, file: URL, ring: Vault.Ring,
                             fileSystem: any FileSystem, now: Date) -> Rollup.Outcome
    {
        do {
            return try Rollup.roll(stream: MonthStream([log, healthLog]), file: file, ring: ring,
                                   fileSystem: fileSystem, now: now)
        } catch is EventLog.LogUnavailable {
            var outcome = Rollup.Outcome()
            outcome.held = true
            return outcome
        } catch {
            Log.warning("rollup: a shard holds a line of another month — reading the whole ring this time")
            return Rollup.roll(events: allEvents(log, healthLog), file: file, ring: ring,
                               fileSystem: fileSystem, now: now)
        }
    }

    public func clear() {
        clearLogbook()
        clearHealth()
    }

    public func clearHealth() {
        healthClearedAt = Moment.now.date
        healthLog.clear()
        let directory = file.deletingLastPathComponent()
        let root = directory.path
        for name in RecordFiles.names(in: root, fileSystem: fileSystem) {
            let archive = name.hasPrefix("health-") && (name.hasSuffix(".jsonl.z")
                || name.hasSuffix(".jsonl.z" + RecordFiles.archiveSealedSuffix))
            let aside = name.hasPrefix("health-unreadable-")
            if archive || aside {
                Log.attemptUnlessAbsent("observations: could not remove a health archive", ["name": name]) {
                    try fileSystem.removeTree(root + "/" + name)
                }
            }
        }
        for name in [KeyStore.subdirectory, PointerStore.subdirectory] + RecordFiles.healthWholeFiles
            + [Install.file, ".health-split"]
        {
            Log.attemptUnlessAbsent("observations: could not remove a health file", ["name": name]) {
                try fileSystem.removeTree(root + "/" + name)
            }
        }
        for stray in RecordFiles.healthWholeFiles.map({ $0 + ".sealing" }) {
            Log.attemptUnlessAbsent("observations: could not remove a health file", ["name": stray]) {
                try fileSystem.remove(root + "/" + stray)
            }
        }
        rollupQueue.sync {
            if !Rollup.clearHealth(file: rollupFile, ring: vault.ring(.logbook), fileSystem: fileSystem) {
                Log.error("observations: the monthly rollup could not be read, so its health summaries were left in it")
            }
        }
        vault.ring(.health).destroy()
    }

    public func clearLogbook() {
        observations = Observations()
        heldForView = []
        pendingSave?.cancel()
        pendingSave = nil
        saveQueue.sync {}
        rollupQueue.sync {}
        log.clear()
        Log.attemptUnlessAbsent("observations: could not remove the logbook file") { try fileSystem.remove(file.path) }
        Log.attemptUnlessAbsent("observations: could not remove the monthly rollup") { try fileSystem.remove(rollupFile.path) }
        let root = file.deletingLastPathComponent().path
        for name in RecordFiles.names(in: root, fileSystem: fileSystem) where name.hasPrefix("logbook-unreadable-") {
            Log.attemptUnlessAbsent("observations: could not remove an unreadable logbook", ["name": name]) {
                try fileSystem.removeTree(root + "/" + name)
            }
        }
        viewBlocked.withLock { $0 = false }
        vault.ring(.logbook).destroy()
    }

    private var clearRequestFile: URL {
        file.deletingLastPathComponent().appendingPathComponent("observations.clear-request")
    }

    private var healthClearRequestFile: URL {
        file.deletingLastPathComponent().appendingPathComponent("health.clear-request")
    }

    public func requestClear(logbook: Bool = true, health: Bool = true) {
        if logbook {
            Log.attempt("observations: could not write the request to clear the logbook") { try Data().write(to: clearRequestFile) }
        }
        if health {
            Log.attempt("observations: could not write the request to clear the health record") {
                try Data().write(to: healthClearRequestFile)
            }
        }
    }

    public func consumeClearRequest() -> (logbook: Bool, health: Bool) {
        let fm = FileManager.default
        let logbook = fm.fileExists(atPath: clearRequestFile.path)
        let health = fm.fileExists(atPath: healthClearRequestFile.path)
        Log.attemptUnlessAbsent("observations: could not remove the logbook clear request") { try fm.removeItem(at: clearRequestFile) }
        Log.attemptUnlessAbsent("observations: could not remove the health clear request") {
            try fm.removeItem(at: healthClearRequestFile)
        }
        return (logbook, health)
    }

    public func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        log.flush()
        healthLog.flush()
        guard enabled else { return }
        saveQueue.sync { [snapshot = observations] in self.write(snapshot) }
    }

    private static var saveDebounce: Duration {
        TestRun.active ? .seconds(5) : .seconds(60)
    }

    private func saveSoon() {
        guard pendingSave == nil else { return }
        let store = MainQueueOnly(value: WeakRef(self))
        pendingSave = onMain(after: Self.saveDebounce) {
            guard let self = store.value.object else { return }
            self.pendingSave = nil
            self.log.flushSoon()
            guard self.enabled, !self.viewBlocked.withLock({ $0 }) else { return }
            let snapshot = self.observations
            let (view, blocked, file) = (self.viewFile, self.viewBlocked, self.file)
            self.saveQueue.async { Self.write(snapshot, to: view, at: file, blocked: blocked) }
        }
    }

    private func write(_ snapshot: Observations) {
        Self.write(snapshot, to: viewFile, at: file, blocked: viewBlocked)
    }

    private static func write(_ snapshot: Observations, to viewFile: SealedValueFile, at file: URL,
                              blocked viewBlocked: Locked<Bool>)
    {
        guard !viewBlocked.withLock({ $0 }) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        switch viewFile.write([UInt8](data)) {
        case .written:
            Paths.excludeFromBackup(file)
        case .paused:
            break
        case let .failed(why):
            Log.error("observations: could not write \(file.lastPathComponent) (\(why))")
        }
    }

    @discardableResult
    public func migrateLegacy() -> RecordMigration {
        var total = log.migrateLegacy() + healthLog.migrateLegacy() + healthLog.migrateArchives()
        let (fileSystem, vault) = (self.fileSystem, vault)
        func seal(_ url: URL, ring: Vault.Ring) -> RecordMigration {
            var outcome = RecordMigration()
            do {
                let name = url.lastPathComponent
                switch SealedValueFile(url: url, ring: ring, fileSystem: fileSystem).migrate() {
                case .nothing: break
                case let .sealed(bytes):
                    outcome.files += 1
                    outcome.bytes += Int64(bytes)
                case .paused:
                    outcome.paused = true
                    outcome.remaining += 1
                case let .failed(why):
                    outcome.remaining += 1
                    outcome.failed.append(name)
                    Log.error("observations: could not seal \(name) (\(why)) — the plaintext was kept")
                }
            }
            return outcome
        }
        let ring = vault.ring(.logbook)
        total += saveQueue.sync { seal(file, ring: ring) }
        total += rollupQueue.sync { seal(rollupFile, ring: ring) }
        return total
    }
}
