import Foundation
import StoicStore
import Stoic
import StoicTime

/// Owns both halves of the observation system: the event log (the truth)
/// and the aggregate view (the cache). Every semantic method builds one
/// `ObservationEvent`, appends it to the log, and applies it to the view —
/// the same event, the same `apply`, so the two can never drift.
///
/// Files live in `~/.local/share`, beside the clipboard and the state file,
/// deliberately not in `~/.config`, which is what people commit to dotfiles
/// repositories. Writes are coalesced, because this is fed from the event
/// tap and a keystroke must never wait on a disk.
///
/// Everything here is sealed at rest (`Vault`): the ring, `observations.json`
/// and `rollups.json` under the logbook's key, the health log and its archive
/// under the health record's. With a key unavailable the store reads and
/// writes nothing of that record, and above all **never writes a fresh view
/// over a sealed one it could not read**: `observations` stays untrusted
/// (and unsaved) until a load has seen the file.
public final class ObservationStore {
    public static let defaultFile = Paths.data.appendingPathComponent("observations.json")

    public let file: URL
    public let vault: Vault
    private let fileSystem: any FileSystem
    /// The view's file, sealed with the logbook.
    private var viewFile: SealedValueFile {
        SealedValueFile(url: file, ring: vault.ring(.logbook), fileSystem: fileSystem)
    }
    /// True while the view's file is unread, and no save replaces an unread
    /// view: a save writes this run's events alone, and over a history never
    /// read that is the history lost. It is set by `expectLoad` and by a load
    /// that found the file sealed with the key unavailable, and it ends when
    /// a load or `resume` has read the file (or replayed the log in its
    /// place) or a clear has left nothing to read. A store never told to
    /// expect a load (the command line's, a test's) saves as it always did.
    private let viewBlocked = Locked(false)
    /// Events recorded while the view was blocked, applied to it once it is read.
    private var heldForView: [ObservationEvent] = []
    /// What the coach reads: how the hand moves between apps, windows and
    /// gestures: the logbook. `observations.logbook` gates every write to it.
    public let log: EventLog
    /// The health record's events (pulses, windows, click pulses, eras),
    /// in a log of their own beside the ring, gated by `observations.health`
    /// alone: the two switches answer different questions, and turning one
    /// off must leave the other's history standing. Health research reads
    /// both (`allEvents`); the coach reads only `log`.
    public let healthLog: EventLog
    public private(set) var observations = Observations()
    private var pendingSave: Task<Void, Never>?
    private var enabled = true
    /// Where the coalesced save encodes and writes. `Observations` is a
    /// value, so the work item carries a snapshot and the main thread is
    /// done the moment it is taken — a quarter-megabyte of pretty-printed
    /// JSON every few busy seconds is exactly the bill the tap's run loop
    /// must never pay.
    private let saveQueue = DispatchQueue(label: "lodestar.observations", qos: .utility)
    /// Where the monthly archive is rolled, cleared and sealed: a queue of
    /// its own, because a roll reads every month the logs hold and the quit
    /// save must never stand behind it. Abandoning a roll at quit loses
    /// nothing: it is add-only, written whole or not at all, and the next
    /// one does it again.
    private let rollupQueue = DispatchQueue(label: "lodestar.observations.rollup", qos: .utility)
    /// Runs on the rollup queue just before a roll: a seam for the tests.
    var rollupWillRun: (@Sendable () -> Void)?

    public init(file: URL = ObservationStore.defaultFile, vault: Vault, log: EventLog? = nil,
                healthLog: EventLog? = nil, fileSystem: any FileSystem = OwnerOnly.fileSystem) {
        self.file = file
        self.vault = vault
        self.fileSystem = fileSystem
        // Beside this store's own file, never at a global default, so a
        // store in a scratch directory keeps its logs there too.
        self.log = log ?? EventLog(file: file.deletingLastPathComponent().appendingPathComponent("events.jsonl"),
                                   ring: vault.ring(.logbook), archiveRing: vault.ring(.health),
                                   fileSystem: fileSystem)
        let health = healthLog ?? EventLog(file: file.deletingLastPathComponent()
            .appendingPathComponent(Self.healthLogName), ring: vault.ring(.health), fileSystem: fileSystem)
        health.excludedFromBackup = false
        // The health record is never pruned by its own instrument.
        health.behavioralBound = Int64.max
        self.healthLog = health
    }

    /// The health log's base name: `health-events.jsonl` (legacy plaintext),
    /// `health-events.sj`, shards `health-events-YYYY-MM.sj`.
    public static let healthLogBase = "health-events"
    public static let healthLogName = healthLogBase + ".jsonl"

    /// `observations.logbook-mb`. A smaller bound takes effect now, not at
    /// the next launch: the oldest months leave once the change is made,
    /// and only while the logbook is on.
    public func setLogbookBound(_ bytes: Int64) {
        let shrank = bytes < log.behavioralBound
        log.behavioralBound = bytes
        if shrank, enabled { log.compactSoon() }
    }

    /// Both logs, oldest first: the material health research reads.
    public func allEvents() -> [ObservationEvent] {
        Self.allEvents(log, healthLog)
    }

    private static func allEvents(_ log: EventLog, _ healthLog: EventLog) -> [ObservationEvent] {
        // One array, read into and sorted where it stands: joining two arrays
        // made a third the size of both, and `sorted` a fourth.
        var events: [ObservationEvent] = []
        log.readAll(into: &events)
        healthLog.readAll(into: &events)
        events.sort { $0.t < $1.t }
        return events
    }

    /// The health record's kinds once lived in the ring. Move them into
    /// the health log, once: copied first and checked, then taken out of
    /// the ring, then marked done. A crash between the steps leaves
    /// duplicates the next run skips, never a gap.
    public func moveHealthOutOfTheRing() {
        let marker = file.deletingLastPathComponent().appendingPathComponent(".health-split")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        // Both records must be readable for "copied and checked" to mean
        // anything: with either key unavailable the split waits, and the
        // marker is not written.
        guard log.ring.keyring() != nil, healthLog.ring.keyring() != nil else { return }
        let seen = Set(healthLog.readAll().map { HealthKey($0) })
        let legacy = log.readAll().filter { ObservationEvent.healthKinds.contains($0.kind) }
        for event in legacy where !seen.contains(HealthKey(event)) { healthLog.append(event) }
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
        if !taken.isEmpty { Log.info("observations: moved \(taken.count) health events out of the ring") }
    }

    private struct HealthKey: Hashable {
        let t: TimeInterval
        let kind: ObservationEvent.Kind
        init(_ event: ObservationEvent) { t = event.t.timeIntervalSince1970; kind = event.kind }
    }

    /// Off means nothing is recorded and nothing is written. Somebody who
    /// does not want to be watched by their own window manager should get
    /// exactly that, not a smaller file. Turning off drains the save queue
    /// first: a snapshot already in flight would otherwise land after the
    /// switch, which is the one write "off" must make impossible.
    public func setEnabled(_ on: Bool) {
        enabled = on
        if !on {
            pendingSave?.cancel()
            pendingSave = nil
            saveQueue.sync {}
        }
    }

    /// The logs' upkeep: the monthly archive rolled and each log's ring
    /// rotated, queued and never awaited. Each log is tended only while its
    /// switch is on: off means the files are left exactly as they were.
    /// The app starts this once it is the resident instance and has
    /// settled, never on the launch path: a rotation is a full decode and
    /// rewrite on the log's own queue, and a relay that launchd's instance
    /// replaced a moment after it booted waited behind it to quit, every
    /// update, until the successor gave up on it at five seconds.
    public func tendSoon() {
        if enabled {
            rollupSoon()
            log.compactSoon()
        }
        if healthEnabled { healthLog.compactSoon() }
    }

    /// Read the store.
    ///
    /// `compacting` is false for read-only callers — the `observations`
    /// CLI, for one. Compaction atomically rewrites `events.jsonl`, and a
    /// short-lived reporting process doing that underneath the running app
    /// discards whatever the app had buffered since it last flushed.
    /// Rotation is the running instance's job.
    public func load(compacting: Bool = true) {
        // Rotation is queued, not awaited: the ring is a full decode and
        // rewrite, and boot must not stand behind it. The rebuild path's
        // own read is serialized after it, so a replay still sees the
        // rotated file. The archive rides the same moment: every
        // completed month is rolled up before its days start falling out
        // of the ring's window.
        if compacting { tendSoon() }
        loadView()
    }

    /// Read the view's file, in either form. What it was not able to read is
    /// never replaced: a key that cannot be asked for leaves the view
    /// untrusted and unsaved (`resume` reads it again), and a file that is
    /// there and will not decode is set aside before the ring is replayed.
    private func loadView() {
        let stored = viewFile.read()
        if case .unavailable = stored {
            viewBlocked.withLock { $0 = true }
            return
        }
        var data: [UInt8]?
        var reason: String?
        switch stored {
        case .value(let bytes, _): data = bytes
        case .unreadable(let why): reason = why
        case .absent, .unavailable: break
        }
        if let data, let decoded = try? JSONDecoder().decode(Observations.self, from: Data(data)),
           decoded.version == Observations.currentVersion {
            observations = decoded
            settleView()
            return
        }
        // Absent, unreadable, or a previous schema. The log is the
        // truth, so the honest recovery is a replay, not a rescue —
        // but a file that existed and would not decode is evidence of
        // a bug, so it is quarantined and said out loud, never silently
        // overwritten by whatever the ring still holds.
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

    /// A load is on its way: until it has read the view, nothing is saved
    /// over it and what is recorded waits to join it. Called on main by the
    /// one that will call `load`, before anything can record.
    public func expectLoad() {
        viewBlocked.withLock { $0 = true }
    }

    /// The key came back (the keychain unlocked): read what the pause kept
    /// unread. Main thread, like `load`.
    public func resume() {
        guard viewBlocked.withLock({ $0 }) else { return }
        loadView()
    }

    /// The view is read: what was recorded while it was blocked joins it, and
    /// is saved, because the saves it asked for were refused.
    private func settleView() {
        viewBlocked.withLock { $0 = false }
        let held = heldForView
        heldForView = []
        for event in held { observations.apply(event) }
        if !held.isEmpty { saveSoon() }
    }

    // MARK: - Recording

    /// A chain that resolved. `gaps` are the pauses between its keys, index
    /// 0 the trigger→first-letter recall; `peeked` says the map was up
    /// before the first letter landed.
    public func chainCompleted(_ letters: [String], gaps: [TimeInterval], peeked: Bool,
                               at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .chain)
        event.chain = letters.map { $0.lowercased() }
        event.gaps = gaps
        event.peeked = peeked
        record(event)
    }

    /// A chain started and escaped out of — the clearest negative signal
    /// there is. `hover` is how long the hand sat on the prefix first:
    /// an instant escape is "wrong tool", a long one is "couldn't recall".
    public func chainAbandoned(_ letters: [String], hover: TimeInterval,
                               at now: Date = Moment.now.date) {
        guard !letters.isEmpty else { return }
        var event = ObservationEvent(t: now, kind: .abandon)
        event.chain = letters.map { $0.lowercased() }
        event.hover = hover
        record(event)
    }

    /// A key that was not legal where it was pressed. The key itself is the
    /// evidence: it is the letter the hand believed in.
    public func wrongKey(after letters: [String], pressed: String, at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .wrongKey)
        event.chain = letters.map { $0.lowercased() }
        event.pressed = pressed.lowercased()
        record(event)
    }

    /// An app was reached, and by which road. `cost` rides along for the
    /// launcher, where the road's price was actually measured.
    public func reached(_ app: String, via route: Observations.Route,
                        cost: Observations.LauncherCost? = nil, at now: Date = Moment.now.date) {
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

    /// A saved breath was restored: `path` is its letter, `apps` every app
    /// in the layout it brought back. Recorded as a reach by the breath
    /// road for each of them, so the coach can see a breath being used —
    /// before this, an accepted breath left no trace at all.
    public func breathRestored(path: String, apps: [String], at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .reach)
        event.route = Observations.Route.breath.rawValue
        event.chain = [path.lowercased()]
        event.apps = apps.map { $0.lowercased() }
        event.app = event.apps?.first
        record(event)
    }

    /// The hand stood `app` beside `beside` — the apps already in the
    /// layout it joined. Only apps other than the arrival count; two
    /// windows of one app side by side are not a pair a breath could hold.
    public func composed(app: String, beside: [String], at now: Date = Moment.now.date) {
        let arrival = app.lowercased()
        let others = Set(beside.map { $0.lowercased() }).subtracting([arrival, ""])
        guard !arrival.isEmpty, !others.isEmpty else { return }
        var event = ObservationEvent(t: now, kind: .compose)
        event.app = arrival
        event.apps = others.sorted()
        record(event)
    }

    /// The editor's record of a mark: that it stood, how it ended, or that a
    /// fix was taken back. Never the text: the words are the writer's.
    ///
    /// `stood` is how long the mark stood before it ended (rounded to a
    /// tenth), kept on the outcome events; `mark` is the kind of mark an
    /// answer was about, for the outcomes whose `kind` says something else
    /// (a dismissal's reach); `sort` a grammar mark's sort
    /// (`EditorIssue.sort`). `EventLog` lists what the actions mean.
    public func edited(action: String, kind: String?, app: String, via: String? = nil,
                       mark: String? = nil, stood: TimeInterval? = nil, sort: String? = nil,
                       at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .editor)
        event.change = sort
        event.action = action
        event.rec = kind
        event.app = app.lowercased()
        // Which road the answer took: the lens's keys or the card's mouse.
        event.row = via
        event.source = mark
        event.seconds = stood.map { ($0 * 10).rounded() / 10 }
        record(event)
    }

    /// The launcher opened, took typing, and was escaped without a pick.
    public func launcherAbandoned(typed: Int, at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .launcherAbandon)
        event.typed = typed
        record(event)
    }

    /// A select mode ended — counts and timings, never the text.
    /// `firstKey` is entry-to-first-keystroke — the hesitation measure the
    /// click door's entry-chips verdict rests on. `entryChips` rides in
    /// `rank`: how many tree-named targets wore chips at entry, so the
    /// hesitation can be split by whether chips were there to read.
    public func selected(app: String, action: String, source: String,
                         outcome: String?, typed: Int, seconds: TimeInterval,
                         matches: Int? = nil, firstKey: TimeInterval? = nil,
                         entryChips: Int? = nil, pointerOn: Bool? = nil,
                         at now: Date = Moment.now.date) {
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

    /// A scroll mode session ended — counts and the way out, never the
    /// word the aim landed on.
    public func scrolled(app: String, seconds: TimeInterval, keys: Int, pages: Int,
                         ends: Int, aims: Int, aimsLanded: Int, aimsAway: Int,
                         exit: String, at now: Date = Moment.now.date) {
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

    /// A draft ended — counts and timings, never the text.
    public func drafted(app: String, door: String, action: String, row: String?,
                        seconds: TimeInterval, typed: Int, words: Int, backspaces: Int,
                        switches: Int, pointerActs: Int = 0, firstKey: TimeInterval?, firstWord: TimeInterval?,
                        warm: Bool, peakDb: Double? = nil, editing: Draft.EditingStyle,
                        at now: Date = Moment.now.date) {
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

    /// The strip closed — how the card was reached and what it cost,
    /// never which clip it was.
    public func pasted(app: String, action: String, source: String?, row: String?,
                       rank: Int?, typed: Int, seconds: TimeInterval,
                       firstKey: TimeInterval?, matches: Int? = nil, visible: Int? = nil,
                       recents: Int? = nil, depth: Int? = nil,
                       closed: String? = nil, after: String? = nil, at now: Date = Moment.now.date) {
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

    /// A destination opened in a browser profile. The host, never the URL:
    /// the path and query are the content, the host is the routing fact.
    public func webOpened(host: String?, profile: String?, source: String, row: String? = nil,
                          at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .web)
        event.host = host?.lowercased()
        event.profile = profile
        event.source = source
        event.row = row
        record(event)
    }

    /// Focus landed on an app, by any road — Lodestar's or the system's.
    public func focused(app: String, road: String? = nil, pulled: Bool? = nil,
                        at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .focus)
        event.app = app.lowercased()
        // The road, when the shell could name one (`FocusRoads`), and
        // whether the switch pulled its window into view.
        event.route = road
        event.pulled = pulled
        record(event)
    }

    /// The meeting chip's life. Provider and decider only — a meeting's
    /// title and link are the content, and the content is nobody's.
    public func meetingChip(action: String, provider: String, decider: String?,
                            lead: Double? = nil, at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .meeting)
        event.action = action
        event.app = provider
        event.row = decider
        event.lead = lead
        record(event)
    }

    /// A graph binding changed at config reload. Every edit is a natural
    /// experiment; the epoch stamp is what makes it readable as one.
    public func epochBumped(address letters: [String], change: String,
                            to: [String]? = nil, at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .epoch)
        event.address = Observations.key(letters)
        event.change = change
        // A move carries where the address went; the redirect table is
        // a view over exactly this.
        if let to { event.chain = to.map { $0.lowercased() } }
        event.epoch = observations.epoch + 1
        record(event)
    }

    /// The coach spoke or was answered. Events like everything else, so
    /// the ledger the curriculum runs on is rebuildable like everything
    /// else. `action` is offered | accepted | never.
    public func coach(action: String, rec: Recommendation, at now: Date = Moment.now.date) {
        var event = ObservationEvent(t: now, kind: .coach)
        event.action = action
        event.rec = rec.kind.rawValue
        event.app = rec.target
        event.seconds = rec.secondsPerWeek
        // The address the ledger keeps is always the one being learned:
        // the new chain for a supersede, so `slotBusy` watches the curve
        // that has to bend and `supersededBy` knows where the old address
        // went.
        switch rec.edit {
        case .bindTarget(let chain, _), .removeChain(let chain):
            event.address = Observations.key(chain)
        case .supersede(_, let new, _):
            event.address = Observations.key(new)
        case .composeBreath(_, let path):
            // The breath's letters, keyed like any address; nothing reads
            // it as a learning slot — a breath needs no curve to bend.
            event.address = Observations.key(path.map(String.init))
        case .closeRoad(_, let chain):
            // The address the closed road is teaching: the slot watches
            // its completions since the acceptance.
            event.address = Observations.key(chain)
        case .addRoute, .enableMeetings, nil:
            break
        }
        record(event)
    }

    /// A quarter hour of the hands, already folded to counts and moments
    /// by `HealthPulse`. Gated separately from the master switch because
    /// it watches all typing, not just Lodestar's gestures —
    /// `observations.health false` turns exactly this off.
    public func healthPulse(_ event: ObservationEvent) {
        guard event.kind == .pulse else { return }
        recordHealth(event)
    }

    /// A window of presses, folded by `HoldWindow`. The pulse's gate.
    public func healthWindow(_ event: ObservationEvent) {
        guard event.kind == .window else { return }
        recordHealth(event)
    }

    /// One spoken draft's voice, measured once it closed: health's switch,
    /// since it describes the person and not Lodestar.
    public func voice(_ stats: VoiceStats, app: String?, at start: Date) {
        // A draft that began before the record was deleted belongs to the
        // record that is gone.
        if let cleared = healthClearedAt, start < cleared { return }
        var event = ObservationEvent(t: start, kind: .voice)
        event.voice = stats
        event.app = app
        recordHealth(event)
    }

    /// A quarter hour of clicks in one app, folded by `ClickPulse`. The
    /// same gate as the pulse: it watches every click, not Lodestar's.
    public func clickPulse(_ event: ObservationEvent) {
        guard event.kind == .clicks else { return }
        recordHealth(event)
    }

    /// The instrument's own state changed. The pulse's gate: it is part
    /// of the health record and travels with it.
    public func era(_ event: ObservationEvent) {
        guard event.kind == .era else { return }
        recordHealth(event)
    }

    /// A span the instrument could not see. The pulse's gate: the record
    /// of its own blindness travels with the health record it qualifies.
    public func blind(_ event: ObservationEvent) {
        guard event.kind == .blind else { return }
        recordHealth(event)
    }

    /// Off means no pulse is recorded; the accumulator upstream also stops
    /// feeding, but the store enforces its own gate so a straggler flush
    /// cannot land after the switch.
    public func setHealthEnabled(_ on: Bool) {
        healthEnabled = on
    }

    private var healthEnabled = true
    /// When the health record was last deleted under this launch.
    private var healthClearedAt: Date?

    /// The instrument observing itself: a surface's warmup, in seconds.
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
        if viewBlocked.withLock({ $0 }) { heldForView.append(event) }
        saveSoon()
    }

    // MARK: - Lifecycle

    /// The archive lives beside this store's own file — never at a global
    /// default. A store pointed at a scratch directory must archive into
    /// that scratch directory, or every test that loads one writes its
    /// synthetic months into the user's real archive, where the add-only
    /// law would keep them forever. Found the hard way, within the hour.
    public var rollupFile: URL {
        file.deletingLastPathComponent().appendingPathComponent("rollups.json")
    }

    /// Archive every completed month the ring still holds. Off the main
    /// thread and add-only: months already written stand forever, so
    /// running this daily costs one read and, at most one morning a
    /// month, one write. Boot calls it; a long-lived process re-calls it
    /// on its daily cadence, because a machine that never reboots still
    /// crosses month ends.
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

    /// The roll, on the rollup queue and waited for: what `rollupSoon` queues,
    /// for a caller that needs the archive written when it returns.
    @discardableResult
    public func roll(now: Date = Moment.now.date) -> Rollup.Outcome {
        rollupQueue.sync {
            Self.roll(log: log, healthLog: healthLog, file: rollupFile, ring: vault.ring(.logbook),
                      fileSystem: fileSystem, now: now)
        }
    }

    /// Both logs read a month at a time, so a roll holds a month's lines and
    /// not the ring's events: the old whole read held every event of both
    /// logs, and a sorted copy of them, at once. A shard that holds a line of
    /// another month cannot be read in that order, and then the ring is read
    /// whole, as it was.
    private static func roll(log: EventLog, healthLog: EventLog, file: URL, ring: Vault.Ring,
                             fileSystem: any FileSystem, now: Date) -> Rollup.Outcome {
        do {
            return try Rollup.roll(stream: MonthStream([log, healthLog]), file: file, ring: ring,
                                   fileSystem: fileSystem, now: now)
        } catch {
            Log.warning("rollup: a shard holds a line of another month — reading the whole ring this time")
            return Rollup.roll(events: allEvents(log, healthLog), file: file, ring: ring,
                               fileSystem: fileSystem, now: now)
        }
    }

    /// Both records.
    public func clear() {
        clearLogbook()
        clearHealth()
    }

    /// The health record, all of it: the health log, the archive of months
    /// the ring once retired, the per-press and pointer day journals, the era
    /// fingerprint, the span ledger, the split marker and the install's name;
    /// the health summaries the monthly rollup holds; any unreadable files
    /// set aside when a key was lost; and then **the health key**, so that
    /// whatever the disk still holds of it (an SSD keeps the blocks of a
    /// deleted file) is noise for good.
    ///
    /// A person's explicit act: it needs no key, and it deletes what it
    /// cannot read as it deletes what it can. The rollup's health columns are
    /// cleared only if the rollup can be read; if it cannot, it is left as it
    /// is and the log says so.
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
        for name in [KeyStore.subdirectory, PointerStore.subdirectory, "era.json", "blind.json", Person.file, Install.file,
                     ".health-split"] {
            Log.attemptUnlessAbsent("observations: could not remove a health file", ["name": name]) {
                try fileSystem.removeTree(root + "/" + name)
            }
        }
        for stray in ["era.json.sealing", "blind.json.sealing", Person.file + ".sealing"] {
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

    /// What the coach reads: the ring, the view and the monthly archive,
    /// and then the logbook's key (see `clearHealth`).
    public func clearLogbook() {
        observations = Observations()
        heldForView = []
        pendingSave?.cancel()
        pendingSave = nil
        // Drain before deleting: a snapshot already on the save queue
        // would land after the removal and quietly resurrect the history
        // the user just asked to be rid of.
        saveQueue.sync {}
        rollupQueue.sync {}
        log.clear()
        Log.attemptUnlessAbsent("observations: could not remove the logbook file") { try fileSystem.remove(file.path) }
        // The archive is history too: cleared means cleared, months and
        // all — deletability is half the consent.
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

    /// A CLI clear has to reach the running instance, or the copy it holds
    /// in memory is written straight back over the deletion. The clipboard
    /// learned this first; the handshake is the same file-as-a-flag.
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

    /// Which clears the CLI asked for, consumed.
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

    /// Synchronous: both files are settled when this returns. Shutdown's
    /// path — the steady state coalesces through `saveSoon` instead.
    public func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        log.flush()
        healthLog.flush()
        guard enabled else { return }
        saveQueue.sync { [snapshot = observations] in self.write(snapshot) }
    }

    private func saveSoon() {
        guard pendingSave == nil else { return }
        let store = MainQueueOnly(value: WeakRef(self))
        // Longer than the state store's half second: nothing here is worth
        // losing sleep over if a crash takes the last few events with it.
        pendingSave = onMain(after: .seconds(5)) {
            guard let self = store.value.object else { return }
            self.pendingSave = nil
            self.log.flushSoon()
            guard self.enabled else { return }
            // Judged here on main, where `settleView` runs: a snapshot taken
            // of a view still unread would be written after the read.
            guard !self.viewBlocked.withLock({ $0 }) else { return }
            // The snapshot is taken here on main; the encode and the disk
            // leave with it.
            let snapshot = self.observations
            let (view, blocked, file) = (self.viewFile, self.viewBlocked, self.file)
            self.saveQueue.async { Self.write(snapshot, to: view, at: file, blocked: blocked) }
        }
    }

    /// Runs on `saveQueue` only; the enabled check already happened on
    /// main, where that flag lives. Nothing is written while the view is
    /// blocked (see `viewBlocked`), or while the key is unavailable.
    private func write(_ snapshot: Observations) {
        Self.write(snapshot, to: viewFile, at: file, blocked: viewBlocked)
    }

    private static func write(_ snapshot: Observations, to viewFile: SealedValueFile, at file: URL,
                              blocked viewBlocked: Locked<Bool>) {
        guard !viewBlocked.withLock({ $0 }) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        switch viewFile.write([UInt8](data)) {
        case .written:
            Paths.excludeFromBackup(file)
        case .paused:
            break
        case .failed(let why):
            Log.error("observations: could not write \(file.lastPathComponent) (\(why))")
        }
    }

    // MARK: - Migrating

    /// Seal what an earlier build left in the clear: the ring and the health
    /// log (taken into their journals), the archive months, the view and the
    /// monthly rollup (each sealed in place, verified, then renamed over).
    /// Runs wherever it is called from, never on main: it may wait on the
    /// keychain. Resumable and idempotent; see the stores it calls.
    @discardableResult
    public func migrateLegacy() -> RecordMigration {
        var total = log.migrateLegacy() + healthLog.migrateLegacy() + healthLog.migrateArchives()
        let (fileSystem, vault) = (self.fileSystem, self.vault)
        func seal(_ url: URL, ring: Vault.Ring) -> RecordMigration {
            var outcome = RecordMigration()
            do {
                let name = url.lastPathComponent
                switch SealedValueFile(url: url, ring: ring, fileSystem: fileSystem).migrate() {
                case .nothing: break
                case .sealed(let bytes):
                    outcome.files += 1
                    outcome.bytes += Int64(bytes)
                case .paused:
                    outcome.paused = true
                    outcome.remaining += 1
                case .failed(let why):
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
