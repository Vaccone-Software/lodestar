import AppKit
import LodestarCore
import StoicProcess
import Stoic
import StoicStore
import StoicTime
import Synchronization

/// Silent self-update for the installed app. The cycle: check the releases
/// feed daily, download and unpack the zip in the background, verify it,
/// then swap bundles only in a quiet moment — the engine idle, no panel
/// up, ten minutes since the last gesture — and let the ordinary pid-file
/// takeover hand the session to the new build. A detached watchdog blesses
/// the successor or puts the old bundle back; the successor flashes once,
/// so the change is quiet but never hidden.
///
/// The verification bar: a zip this process downloads carries no
/// quarantine, so Gatekeeper never assesses it — we are the gate. Nothing
/// touches the install path unless codesign verifies the staged bundle
/// strictly AND its signature chains to Apple with this bundle id and
/// this team, AND its Info.plist version matches the release tag.
final class UpdateController {
    /// The install this instance runs from; nil for dev builds and
    /// translocated copies — the updater stands down entirely.
    private let installURL: URL?

    private static let directory = Paths.update
    /// Survives the rolled-back announcement: the tag we refuse to re-apply.
    private static let refusedFile = directory.appendingPathComponent("refused")
    private static let feedURL = Updater.previewURL
    private static let requirement = """
        anchor apple generic and identifier "com.vaccone.lodestar" \
        and certificate leaf[subject.OU] = "\(Lodestar.teamID)"
        """

    /// Turning updates off mid-run also drops anything already staged: a
    /// bundle parked here for weeks would otherwise be installed, stale, by
    /// the next forced check.
    /// Turned off, the run under way stops (`UpdateRun`: its work is
    /// cancelled and what it says late is dropped) and a staged build goes.
    var enabled = true {
        didSet {
            guard !enabled, oldValue else { return }
            run.send(.turnedOff)
        }
    }
    /// The releases this Mac follows. A switch takes effect at the next
    /// check, and stops a run for the old channel and drops its staged
    /// build; a Mac ahead of its new channel stays where it is until the
    /// channel passes it, because the updater never moves backwards.
    var channel = Updater.Channel.stable {
        didSet {
            guard channel != oldValue else { return }
            run.send(.channel(channel))
        }
    }
    var engineQuiet: () -> Bool = { false }
    /// launchd's view of the login agent, read when a swapped-in build is
    /// started (`launchSuccessor`). Unknown until the app says otherwise,
    /// which starts it the way that needs no answer.
    var agentState: () -> LoginAgent.State = { .unknown("not wired") }
    /// The last moment a hand was at the keyboard, gesture or not.
    var lastActivity: () -> Date = { .distantPast }
    var flash: (String) -> Void = { _ in }
    /// Lodestar speaking, briefly: a sentence in the voice and a line of
    /// facts beneath it. The four moments the app has something to say
    /// about itself; every failure stays a flash, a fact in the
    /// interface's face.
    /// Every one of them carries the mark, lit as far as the update has
    /// come. `stands` keeps a note up until the next one replaces it, for
    /// the download, whose end is the next thing said.
    var voice: (_ sentence: String, _ detail: String?, _ mark: Double, _ stands: Bool) -> Void = { _, _, _, _ in }
    /// The download's progress, for the mark on the note standing now.
    var lightMark: (Double) -> Void = { _ in }

    /// The words, kept in one place so a test can hold them. Lodestar is
    /// named only where Lodestar is the subject, and never says I.
    enum Voice {
        static func found(_ tag: String) -> (String, String) {
            ("A newer Lodestar is on its way", "\(tag.hasPrefix("v") ? String(tag.dropFirst()) : tag) · downloading")
        }
        static func newest(_ version: String) -> (String, String) {
            ("This is the newest Lodestar", version)
        }
        static func takingOver(_ version: String) -> (String, String) {
            ("The new Lodestar takes over in a moment", "\(version) · downloaded and verified")
        }
        static func updated(_ version: String) -> (String, String) {
            ("Lodestar has updated", "Now \(version)")
        }
    }
    /// Whether a successor has to prove it can route clicked links before the
    /// watchdog blesses it. True exactly while Lodestar holds the http role.
    var requiresRouting: () -> Bool = { false }

    /// True when this launch is the one that completed an update, which is a
    /// bad moment to put anything modal on screen: the swap happens while you
    /// are away.
    private(set) var justUpdated = false

    /// The successor's own voice, at boot: the router answered. Written with
    /// this process's pid so no earlier build's marker can stand in for it.
    func confirmRoutingHealthy() {
        let marker = Self.directory.appendingPathComponent("routes-ok")
        Self.writeMarker("\(ProcessInfo.processInfo.processIdentifier)", to: marker,
                         what: "the routing-healthy marker",
                         consequence: "the watchdog will not bless this build and rolls it back")
    }

    /// Write one of the updater's markers, and say so when it does not
    /// land. These were `try?` writes: the refusal tombstone failing
    /// silently once left a rolled-back release on offer, and the
    /// update-and-rollback went round again every check, a relaunch loop.
    /// A failure is an error in the log, with what it will cost.
    @discardableResult
    static func writeMarker(_ text: String, to url: URL, what: String, consequence: String) -> Bool {
        do {
            try Updater.writeMarker(text, to: url)
            return true
        } catch {
            Log.error("update: could not write \(what) at \(url.path) — \(consequence): \(error)")
            return false
        }
    }

    /// The run: one at a time, its work owned by its states, the verified
    /// bundle and its channel carried by `ready` (`UpdateRun`). The retry
    /// waits on the liveness clock, as the run loop's timer it replaced
    /// counted: time asleep does not bring a retry due.
    private typealias Machine = StateMachine<UpdateRun.State, UpdateRun.Event>
    private lazy var run: Machine = makeRun()
    /// Someone pressed Check for Updates and waits for how this run ends:
    /// its notes are said, its download lights the mark, and a verified
    /// build is swapped in at once. Not the run's state: a press joins a
    /// run under way without restarting its work, which entering a state
    /// again would. Set by a press, cleared when a run starts unasked or
    /// waits to retry. Any thread.
    private let asking = Asking()

    /// Whether someone waits for the run, from any thread.
    private final class Asking: Sendable {
        private let value = Mutex(false)
        func withLock<R>(_ body: (inout Bool) -> R) -> R { value.withLock { body(&$0) } }
    }
    /// The first check, the daily one and the apply poll, on the liveness
    /// clock as the run loop's timers they replaced counted: time asleep
    /// does not bring a check due.
    private var firstCheck: Task<Void, Never>?
    private var dailyCheck: Task<Void, Never>?
    private var applyPoll: Task<Void, Never>?
    /// The feed's client, bounded in time and in size (see `UpdateFeed`):
    /// URLSession.shared would let a trickling answer hold the run in
    /// `checking` for days, every later check joining a run that never ends. (The zip is fetched
    /// by `UpdateDownload`, bounded by a deadline of its own: a transfer that
    /// is moving is not cut at three minutes.)
    private let feedClient = UpdateFeed.client()
    private let downloads = UpdateDownload.client()
    private let worker = DispatchQueue(label: "lodestar.update", qos: .utility)
    /// Stoic's ambient context as it was where this controller was made: the
    /// main thread, inside the launch's `withAmbient`, where `StoicLog` is
    /// among the instrumentation. The staging tools run from `worker`, a
    /// dispatch queue, which sees none of it, so the controller keeps it to
    /// hand them (`runTool`).
    private let ambient = Ambient.current

    /// The record of each release on this Mac, beside the markers (see
    /// `ReleaseRecords`); nil for a build that is not installed, which does
    /// nothing about updates at all.
    private let records: ReleaseRecords?

    /// How long after launch what is owed to the person is said: a relay
    /// exits within a second, so it never says it.
    var announcementDelay: Duration = .seconds(4)

    /// How long a download waits for a stage an earlier run left on the
    /// worker: past the staging tools' own deadlines (`toolDeadline`), so
    /// only a tool that will not stop is waited out, and the run then fails
    /// the way a download does rather than waiting silently for ever.
    var workerWait: Duration = .seconds(150)

    /// How long after a delivery that failed it is tried once more, before
    /// the marker's words are said instead.
    var deliveryRetryDelay: Duration = .seconds(10)

    // MARK: - Where the run stands, for a test

    /// A check, a download, staging or a swap is under way.
    var running: Bool {
        switch run.state {
        case .checking, .downloading, .staging, .applying: return true
        case .idle, .ready, .retryWait: return false
        }
    }
    /// The verified build waiting for its moment, if one is.
    var readyVersion: String? {
        if case .ready(let version, _, _) = run.state { return version }
        return nil
    }
    /// Checks that failed in a row, as the retry schedule counts them.
    var failuresInARow: Int {
        switch run.state {
        case .checking(let run), .downloading(_, let run), .staging(_, let run), .retryWait(let run, _): return run.failures
        case .idle, .ready, .applying: return 0
        }
    }
    /// A failed check is waiting to be asked again.
    var retryPending: Bool {
        if case .retryWait = run.state { return true }
        return false
    }

    // MARK: - What a run reaches, each replaceable by a test

    /// The feed's bytes, asked as patiently as `Urgency` says.
    var readFeed: @Sendable (URL, Urgency) async throws -> Data = { _, _ in throw URLError(.notConnectedToInternet) }
    /// The release's zip to `zipPath`, its progress reported as it comes.
    var fetchZip: @Sendable (Updater.Release, (@Sendable (Double) -> Void)?) async throws -> Void = { _, _ in
        throw URLError(.notConnectedToInternet)
    }
    /// The zip unpacked and judged. On the worker queue, which it blocks;
    /// `wanted` turns false once the run that asked has stopped, and the
    /// steps left are not taken.
    var stageRelease: @Sendable (_ release: Updater.Release, _ wanted: @Sendable () -> Bool) -> StageOutcome = { _, _ in
        .failed("not wired")
    }
    /// The new build into the install's place, the old one kept at the third URL.
    var swapBundles: (_ bundle: URL, _ install: URL, _ previous: URL) throws -> Void = UpdateController.swapIn
    /// After the swap: the marker, the watchdog and the successor's launch.
    var handOver: (_ install: URL, _ previous: URL, _ version: String) -> Void = { _, _, _ in }

    /// What staging made of a downloaded zip.
    enum StageOutcome: Equatable, Sendable {
        /// Verified, waiting at `bundle`.
        case staged(version: String, bundle: URL)
        /// A step failed: what failed, for the log and the record.
        case failed(String)
        /// A build this Mac cannot run, and what it needs.
        case incompatible(version: String, why: String)
    }

    /// The real world: the feed's and the download's clients, the staging
    /// tools in the context this controller was made in, and the handover.
    private func reachTheWorld() {
        let feedClient = feedClient, downloads = downloads, ambient = ambient
        readFeed = { url, urgency in
            try await withUrgency(urgency) { try await UpdateFeed.data(from: url, client: feedClient) }
        }
        fetchZip = { release, progress in
            try await UpdateDownload.fetch(release, to: UpdateController.zipPath, client: downloads, progress: progress)
        }
        stageRelease = { release, wanted in UpdateController.unpackAndVerify(release, ambient: ambient, wanted: wanted) }
        handOver = { [weak self] install, previous, version in self?.handOverForReal(install, previous: previous, version: version) }
    }

    init() {
        // Only the installed app updates itself. A signed build run from
        // dist/ to be tested, older than the latest release, would have
        // downloaded that release and replaced itself there.
        let installed = Updater.isInstalled(bundlePath: Bundle.main.bundlePath,
                                            home: Paths.userHome.path)
            ? Bundle.main.bundleURL : nil
        installURL = installed
        records = installed == nil ? nil : ReleaseRecords()
        reachTheWorld()
    }

    /// For a test: an install of its own choosing, and records kept where it says.
    init(installURL: URL?, records: ReleaseRecords?) {
        self.installURL = installURL
        self.records = installURL == nil ? nil : records
        reachTheWorld()
    }

    func start() {
        // Only the installed app has an update story. A build run from the
        // source tree used to read, judge and retire the person's own markers
        // here, which belong to the install.
        guard installURL != nil else { return }
        boot()
        Log.attempt("update: could not make the update folder") {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        }
        // What this launch clears has nothing behind it: a record still
        // showing a download or a staged build is told so.
        records?.abandonInFlight()
        worker.async { Self.clearStaging() }
        // First check well clear of the login rush; the leftover .previous
        // bundle from the last swap is long past its watchdog by then.
        firstCheck = onMain(after: .seconds(180), clock: Ambient.current.livenessClock) { [weak self] in
            guard let self else { return }
            // Only reap the leftover while nothing is in flight: a forced
            // check early in this session could still be mid-swap, and its
            // watchdog needs that bundle to roll back to.
            if case .idle = self.run.state, let install = self.installURL {
                let previous = install.deletingLastPathComponent()
                    .appendingPathComponent("lodestar.app.previous")
                Log.attemptUnlessAbsent("update: could not remove the previous bundle") {
                    try FileManager.default.removeItem(at: previous)
                }
                // And the failed build a rollback set aside, if the
                // watchdog stopped before deleting it.
                Log.attemptUnlessAbsent("update: could not remove the failed bundle a rollback set aside") {
                    try FileManager.default.removeItem(at: previous.appendingPathExtension("failed"))
                }
            }
            self.check(force: false)
        }
        dailyCheck = onMain(every: .seconds(24 * 3600), label: "update.daily-check") { [weak self] in
            guard let self else { return true }
            self.check(force: false)
            return false
        }
        applyPoll = onMain(every: .seconds(60), label: "update.apply") { [weak self] in
            guard let self else { return true }
            self.tryApply(force: false)
            return false
        }
    }

    // MARK: - Boot markers (the successor speaks; the watchdog wrote)

    private static let updatedMarker = directory.appendingPathComponent("updated-to")
    private static let rolledBackMarker = directory.appendingPathComponent("rolled-back")

    /// The markers outlive the instance that reads them first. After an
    /// update the successor is a relay: it hands the session to launchd
    /// and bows out within a second, so a marker it consumed was gone
    /// before the resident booted, and the resident never knew it had
    /// updated (every update since readoption said "ready" and nothing
    /// else). The instance that says ready retires them. Only the installed
    /// app has them to read: a build under test left alone judged, and
    /// retired, the person's own.
    func acknowledgeBoot() {
        guard installURL != nil else { return }
        Log.attemptUnlessAbsent("update: could not retire the updated marker") {
            try FileManager.default.removeItem(at: Self.updatedMarker)
        }
        Log.attemptUnlessAbsent("update: could not retire the rolled back marker") {
            try FileManager.default.removeItem(at: Self.rolledBackMarker)
        }
    }

    /// What this launch found of the last handover, and what it makes of it.
    ///
    /// The markers are the protocol between processes and between builds
    /// (the watchdog is a bash script, and a rollback can land on a build
    /// from before records), so every one is read and written as it always
    /// was. Beside them, each is turned into an event on the release's
    /// record (`ReleaseRecords.boot`), and what is owed to the person is said
    /// from the record, once, by whichever instance stays long enough
    /// (`ReleaseRecords.deliver`). With no record to be had it is said from
    /// the marker four seconds in, as before (`sayFromMarkers`).
    func boot() {
        let updated = Self.text(of: Self.updatedMarker)
        let rolledBack = Self.text(of: Self.rolledBackMarker)
        // Read before this launch writes a tombstone of its own: an earlier
        // build's refusal becomes a record, this launch's is the marker's.
        let tombstone = refusedTag
        let here = Lodestar.version
        let sameVersion = updated.map { Self.isThisBuild($0) } ?? false
        if let version = updated {
            if sameVersion {
                justUpdated = true
                Log.info("update", ["phase": "completed", "version": version])
            } else {
                // Applied, relaunched, and still not that version: the
                // release did not change the binary. v0.32.4 (2026-09-14)
                // was 0.32.3's build under a new label, and every check
                // re-applied it — 194 relaunches in a night, each one
                // restoring parked windows on the way out. Refused the way
                // a rollback is refused, until a newer release ships.
                Log.attemptUnlessAbsent("update: could not remove the updated marker of a build that did not change the binary") {
                    try FileManager.default.removeItem(at: Self.updatedMarker)
                }
                Self.writeMarker(version, to: Self.refusedFile, what: "the refusal tombstone",
                                 consequence: "this release will be offered, applied and relaunched again at the next check — a relaunch loop")
                Log.error("update to \(version) did not change the binary — still \(here); refusing it until a newer release ships")
            }
        }
        if let version = rolledBack {
            // The tombstone outlives the announcement: a release that could
            // not take the pid file must not be offered again, or every
            // check re-applies it and the watchdog rolls it back forever.
            // Written by every instance that reads the marker, which is
            // harmless: it holds the same tag.
            Self.writeMarker(version, to: Self.refusedFile, what: "the refusal tombstone",
                             consequence: "this release will be offered and rolled back again at the next check — a relaunch loop")
            Log.error("update rolled back: \(version) never took the pid file — refusing it until a newer release ships")
        }

        guard let records else { return }
        let input = ReleaseRecords.Boot(version: here, pid: ProcessInfo.processInfo.processIdentifier,
                                        tombstone: tombstone, updated: updated, rolledBack: rolledBack)
        let rolledBackMarker = Self.rolledBackMarker
        // Holds nothing of the controller: a relay that exits is a process
        // that is gone, and the work is the records', which outlive it only
        // as far as the process does.
        let booting = Task { () -> ReleaseRecords.BootResult? in
            let result = await records.boot(input)
            // Once the record holds the verdict the marker has done its work.
            // The marker is the only thing a relay can hand the resident, and
            // now the record is too: it is retired when the record has it,
            // not when it is said, and not at all if the record could not
            // take it.
            if rolledBack != nil, result?.rolledBack == .rolledBack {
                Log.attemptUnlessAbsent("update: could not retire the rolled back marker once it was recorded") {
                    try FileManager.default.removeItem(at: rolledBackMarker)
                }
            }
            return result
        }
        let delay = announcementDelay
        let retryDelay = deliveryRetryDelay
        onMain(after: delay) { [weak self] in
            // A relay's four seconds never come.
            Task { [weak self] in
                let result = await booting.value
                // Owed by the record, said once. A delivery that fails (the
                // store busy past its wait, a write that does not take) is
                // tried once more, and then the marker's words are said, so
                // what the record took but could not say is not lost for the
                // session.
                // A boot the store did not take leaves nothing owed by it: the
                // marker speaks at once, as it did before there were records.
                guard result != nil else {
                    self?.sayFromMarkers(updated: sameVersion ? updated : nil, rolledBack: rolledBack,
                                         recorded: nil, delivered: false)
                    return
                }
                var delivered = await self?.deliverOwed(by: records) ?? false
                if !delivered {
                    do { try await Ambient.sleep(for: retryDelay) } catch { return }
                    delivered = await self?.deliverOwed(by: records) ?? false
                }
                self?.sayFromMarkers(updated: sameVersion ? updated : nil, rolledBack: rolledBack,
                                     recorded: result, delivered: delivered)
            }
        }
    }

    /// The announcements the records owe, put on screen.
    private func deliverOwed(by records: ReleaseRecords) async -> Bool {
        await records.deliver(deciding: Self.decide) { [weak self] delivery in self?.present(delivery) }
    }

    /// Whether an owed announcement is said, where the store is: one owed
    /// by an earlier launch for a release this build is not is let go, since
    /// "Now 0.54.25" on a Mac that is on 0.54.26 would be wrong.
    private static func decide(_ delivery: ReleaseRecords.Delivery) -> DeliveryResult {
        if case .running = delivery.announcement, !isThisBuild(delivery.id) {
            return .discard(reason: "\(delivery.id) is not the release this is")
        }
        return .delivered
    }

    /// What the markers say that the records could not: the same words as
    /// before there were records, from the marker, for the one that the
    /// record did not take.
    private func sayFromMarkers(updated: String?, rolledBack: String?, recorded: ReleaseRecords.BootResult?,
                                delivered: Bool) {
        let rolledBackMarker = Self.rolledBackMarker
        DispatchQueue.main.async {
            if let version = updated, recorded?.updated != .running || !delivered {
                let (sentence, detail) = Voice.updated(version)
                self.voice(sentence, detail, 1, false)
            }
            if let version = rolledBack, recorded?.rolledBack != .rolledBack || !delivered {
                self.flash("⚠ \(version) did not start, so Lodestar went back to \(Lodestar.version)")
                // The marker is retired when the message is said, not when it is
                // read: an instance that exits before the four seconds (a relay)
                // never says it, and leaves the marker for the one that stays.
                Log.attemptUnlessAbsent("update: could not remove the rolled back marker after announcing it") {
                    try FileManager.default.removeItem(at: rolledBackMarker)
                }
            }
        }
    }

    /// An owed announcement on screen. Main thread.
    private func present(_ delivery: ReleaseRecords.Delivery) {
        switch delivery.announcement {
        case .running:
            let (sentence, detail) = Voice.updated(delivery.id)
            voice(sentence, detail, 1, false)
        case .rolledBack:
            flash("⚠ \(delivery.id) did not start, so Lodestar went back to \(Lodestar.version)")
        }
    }

    /// Whether `text` names the version this build is, as versions are
    /// compared: `v0.54.25`, `0.54.25` and `0.54.25.0` are one.
    private static func isThisBuild(_ text: String) -> Bool {
        guard let version = Updater.parseVersion(text), let here = Updater.parseVersion(Lodestar.version) else { return false }
        return Updater.sameVersion(version, here)
    }

    private static func text(of url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    /// The tag of a release that already failed its handover, if any.
    private var refusedTag: String? {
        Self.text(of: Self.refusedFile)
    }

    /// Whether a release may be offered: neither the tombstone, which every
    /// build writes, nor the record, which this one keeps, refuses it. The
    /// record's answer is the snapshot its last piece of work left, so the
    /// feed's answer never waits on a file.
    func mayOffer(_ release: Updater.Release) -> Bool {
        Updater.shouldOffer(release, refusedTag: refusedTag) && records?.refuses(release.tag) != true
    }

    // MARK: - Check, download, verify

    /// force: the menu item — check now, tell the user either way, and
    /// apply immediately instead of waiting for quiet. A repeated press
    /// joins the run in flight; it never starts a second one.
    func check(force: Bool) {
        guard let installURL else {
            if force { flash("✕ Updates apply to the installed app only") }
            return
        }
        guard enabled || force else { return }
        switch run.state {
        case .applying(let version):
            if force { flash("⟲ Already updating to \(version)\nThe new build takes over on its own") }
            return
        case .ready:
            if force { asking.withLock { $0 = true } }
            tryApply(force: force)
            return
        case .checking:
            // Joined: the answer is said to whoever pressed.
            if force { asking.withLock { $0 = true } }
            return
        case .downloading(let release, _), .staging(let release, _):
            if force {
                asking.withLock { $0 = true }
                let (sentence, detail) = Voice.found(release.tag)
                voice(sentence, detail, 0, true)
            }
            return
        case .idle, .retryWait:
            break
        }
        // The swap's cheap preconditions, judged before the expensive part:
        // a read-only install directory would otherwise cost a download,
        // an unpack, and two signature passes on every daily check, every
        // day, only to be discarded. They are re-checked at swap time,
        // because a quiet-moment apply can run hours after this.
        guard canSwap(installURL: installURL, force: force) else { return }
        asking.withLock { $0 = force }
        Log.info("update", ["phase": "checking", "force": "\(force)", "channel": channel.rawValue])
        run.send(.check(channel))
    }

    private func makeRun() -> Machine {
        let machine = Machine(UpdateRun.self, initial: .idle, label: UpdateRun.name,
                              clock: Ambient.current.livenessClock) { [weak self, worker] effect in
            // The folder is the worker's: its clearing is queued there at
            // once, behind a stage the run left and ahead of anything a
            // later run puts there (`download` waits for the queue).
            if case .clearStaging = effect {
                worker.async { Self.clearStaging() }
                return
            }
            DispatchQueue.main.async { self?.perform(effect) }
        }
        // Each state's work holds the controller weakly and never the
        // machine: what it needs of the run it reads once, as it starts.
        machine.whileIn(where: { if case .checking = $0 { true } else { false } }, label: "update.feed") { [weak self] sender in
            await self?.readTheFeed(sender)
        }
        machine.whileIn(where: { if case .downloading = $0 { true } else { false } }, label: "update.download") { [weak self] sender in
            await self?.download(sender)
        }
        machine.whileIn(where: { if case .staging = $0 { true } else { false } }, label: "update.stage") { [weak self] sender in
            await self?.stage(sender)
        }
        return machine
    }

    /// A seed for the retry's wait, drawn here so the run's transition stays pure.
    private static func seed() -> UInt64 {
        var generator = RandomSource.system.generator()
        return generator.next()
    }

    /// The feed, read for the run's channel, as patiently as whoever waits.
    private func readTheFeed(_ sender: Machine.Sender) async {
        guard case .checking(let checking) = run.state else { return }
        let channel = checking.channel
        let feed = channel == .stable ? Updater.stableURL : Self.feedURL
        // Who is waiting decides how patiently the feed is asked: the
        // periodic check is nobody's; the menu item was pressed by someone
        // who will wait seconds for the answer (not a tap's instant
        // feedback), which is also the thirty seconds it always had.
        let urgency: Urgency = asking.withLock { $0 } ? .userInitiated : .background
        let data: Data
        do {
            data = try await readFeed(feed, urgency)
        } catch {
            if Task.isCancelled { return }
            Log.error("update check: \(channel.rawValue) feed unreadable (\(UpdateFeed.problem(error)))")
            sender.send(.feedUnreadable(seed: Self.seed()))
            return
        }
        guard let release = Updater.parse(data, channel: channel) else {
            Log.error("update check: \(channel.rawValue) feed unreadable (no release with a zip)")
            sender.send(.feedUnreadable(seed: Self.seed()))
            return
        }
        guard Updater.isNewer(release.version, than: Updater.parseVersion(Lodestar.version) ?? []) else {
            sender.send(.nothingNewer)
            return
        }
        guard mayOffer(release) else {
            Log.error("update check: refusing \(release.tag): it was rolled back once")
            sender.send(.refusedOffer(tag: release.tag))
            return
        }
        sender.send(.offered(release))
    }

    /// Can this process move bundles at all? Cheap stats only.
    private func canSwap(installURL: URL, force: Bool) -> Bool {
        let parent = installURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            Log.error("update: \(parent.path) is not writable — leaving the manual lanes to it")
            if force { flash("✕ Lodestar cannot update where it is installed\nMove it to Applications") }
            return false
        }
        guard FileManager.default.fileExists(atPath: installURL.path) else {
            Log.error("update: nothing at \(installURL.path) — standing down")
            if force { flash("✕ The installed Lodestar is missing\nDownload it again from the site") }
            return false
        }
        return true
    }

    /// The zip is where `download.zip` has always been, so staging, the
    /// watchdog and `clearStaging` find it there. Its partial and the record
    /// beside it are `download.zip.partial` and `.resume`: kept from one try
    /// to the next, so a transfer cut off resumes, and replaced by the next
    /// release's, which they are not the same download as.
    static let zipPath = directory.appendingPathComponent("download.zip")

    /// The zip, fetched. Only a run someone asked for has a note on screen
    /// to light, and a press that joins the download lights it from then on.
    private func download(_ sender: Machine.Sender) async {
        guard case .downloading(let release, _) = run.state else { return }
        // A stage an earlier run left is still finishing on the worker, and
        // the folder's clearing queued behind it: both go before this run
        // writes a zip either would remove.
        switch await workerDrained() {
        case .drained:
            break
        case .cancelled:
            return
        case .late:
            let problem = "an earlier update's checks did not finish in \(Int(workerWait.components.seconds)) s"
            Log.error("update check: download failed (\(problem))")
            sender.send(.downloadFailed(problem: problem, seed: Self.seed()))
            return
        }
        Log.info("update", ["phase": "downloading", "asset": release.zipName,
                            "digest": UpdateDownload.digest(of: release) == nil ? "none" : "sha256"])
        let light = MarkLight(self)
        let asking = asking
        let progress: @Sendable (Double) -> Void = { share in
            if asking.withLock({ $0 }) { light.report(share) }
        }
        do {
            try await fetchZip(release, progress)
        } catch {
            if Task.isCancelled { return }
            let problem = UpdateDownload.problem(error, release: release)
            Log.error("update check: download failed (\(problem))")
            sender.send(.downloadFailed(problem: problem, seed: Self.seed()))
            return
        }
        sender.send(.downloaded)
    }

    enum Drain: Sendable { case drained, late, cancelled }

    /// Whether the worker came free: what was queued on it before has run,
    /// or `workerWait` passed first, or the run stopped.
    private func workerDrained() async -> Drain {
        let answer = DrainAnswer()
        let wait = workerWait
        let timer = Task {
            do { try await Ambient.sleep(for: wait) } catch { return }
            answer.give(.late)
        }
        defer { timer.cancel() }
        let worker = worker
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Drain, Never>) in
                answer.wait(continuation)
                worker.async { answer.give(.drained) }
            }
        } onCancel: {
            answer.give(.cancelled)
        }
    }

    /// The first of the worker, the deadline and a stop, taken once.
    private final class DrainAnswer: Sendable {
        private let state = Mutex<(continuation: CheckedContinuation<Drain, Never>?, given: Drain?)>((nil, nil))

        func wait(_ continuation: CheckedContinuation<Drain, Never>) {
            let early = state.withLock { state -> Drain? in
                if let given = state.given { return given }
                state.continuation = continuation
                return nil
            }
            if let early { continuation.resume(returning: early) }
        }

        func give(_ drain: Drain) {
            let continuation = state.withLock { state -> CheckedContinuation<Drain, Never>? in
                guard state.given == nil else { return nil }
                state.given = drain
                defer { state.continuation = nil }
                return state.continuation
            }
            continuation?.resume(returning: drain)
        }
    }

    /// Lights the mark as far as the download has come, from the downloading
    /// task to the main thread, once for each face that changes.
    // stoic:allow(unchecked-sendable): `controller` is weak, set once in `init`, and used only inside `DispatchQueue.main.async`; `shown` is read and written only under `lock`
    private final class MarkLight: @unchecked Sendable {
        private weak var controller: UpdateController?
        private let lock = NSLock()
        private var shown = -1

        init(_ controller: UpdateController) { self.controller = controller }

        func report(_ share: Double) {
            DispatchQueue.main.async { [self] in
                let faces = LitMark.litCount(share)
                guard lock.withLock({ defer { shown = faces }; return faces != shown }) else { return }
                controller?.lightMark(share)
            }
        }
    }

    /// The zip unpacked and judged on the worker queue, which the tools
    /// block. A run stopped meanwhile does not wait for them: its visit ends
    /// at once, the tools finish behind it, and what they found is dropped.
    private func stage(_ sender: Machine.Sender) async {
        guard case .staging(let release, _) = run.state else { return }
        let stageRelease = stageRelease
        let worker = worker
        let answer = StagingAnswer()
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<StageOutcome?, Never>) in
                answer.wait(continuation)
                worker.async { answer.give(stageRelease(release, { answer.wanted })) }
            }
        } onCancel: {
            answer.give(nil)
        }
        switch outcome {
        case nil:
            return
        case .staged(let version, let bundle):
            Log.info("update", ["phase": "staged", "version": version])
            sender.send(.staged(version: version, bundle: bundle))
        case .failed(let message):
            Log.error("update staging: \(message)")
            sender.send(.stageFailed(message))
        case .incompatible(let version, let why):
            Log.info("update", ["phase": "refused", "version": version, "reason": why])
            sender.send(.incompatible(version: version, why: why))
        }
    }

    /// Unpack the zip and judge what it holds. Worker queue.
    static func unpackAndVerify(_ release: Updater.Release, ambient: Ambient,
                                wanted: @Sendable () -> Bool = { true }) -> StageOutcome {
        let zip = zipPath
        let abandoned = StageOutcome.failed("the run stopped before staging finished")
        guard wanted() else { return abandoned }
        let staging = directory.appendingPathComponent("staged", isDirectory: true)
        Log.attemptUnlessAbsent("update: could not clear the staging folder") {
            try FileManager.default.removeItem(at: staging)
        }
        func step(_ what: String, _ launchPath: String, _ arguments: String...) -> String? {
            // A run that stopped takes no more steps, and leaves the zip and
            // the folder to the clearing queued behind it.
            guard wanted() else { return "the run stopped before \(what)" }
            switch run(launchPath, arguments, ambient: ambient) {
            case .succeeded: return nil
            case .failed: return "\(what) failed"
            case .timedOut: return "\(what) did not finish in \(Int(toolDeadline.components.seconds)) s"
            }
        }
        if let failed = step("unpack", "/usr/bin/ditto", "-x", "-k", zip.path, staging.path) { return .failed(failed) }
        guard wanted() else { return abandoned }
        Log.attemptUnlessAbsent("update: could not remove the downloaded zip") { try FileManager.default.removeItem(at: zip) }
        let bundle = staging.appendingPathComponent("lodestar.app")

        // The gate, in three locks: integrity, identity, and the version
        // actually being the one the release claims.
        if let failed = step("codesign integrity check",
                             "/usr/bin/codesign", "--verify", "--strict", "--deep", bundle.path) { return .failed(failed) }
        if let failed = step("signature check (this team's Developer ID)",
                             "/usr/bin/codesign", "--verify", "-R=\(requirement)", bundle.path) { return .failed(failed) }
        let plist = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        guard let stagedVersion = plist?["CFBundleShortVersionString"] as? String,
              let staged = Updater.parseVersion(stagedVersion),
              Updater.sameVersion(staged, release.version) else {
            return .failed("staged bundle version does not match the release tag")
        }

        // The fourth lock: this Mac can run it. A build it cannot run is
        // refused by its tag, so it is not fetched again, and said once.
        if let why = Updater.incompatibility(
            architectures: architectures(of: bundle),
            minimumSystem: plist?["LSMinimumSystemVersion"] as? String,
            appleSilicon: appleSilicon, system: ProcessInfo.processInfo.operatingSystemVersion) {
            return .incompatible(version: stagedVersion, why: why)
        }
        return .staged(version: stagedVersion, bundle: bundle)
    }

    /// Staging's answer, taken once: the tools', or nil when the run stopped first.
    private final class StagingAnswer: Sendable {
        private let state = Mutex<(continuation: CheckedContinuation<StageOutcome?, Never>?, given: Bool)>((nil, false))

        func wait(_ continuation: CheckedContinuation<StageOutcome?, Never>) {
            let early = state.withLock { state -> Bool in
                if state.given { return true }
                state.continuation = continuation
                return false
            }
            if early { continuation.resume(returning: nil) }
        }

        /// Nobody has had an answer yet: the run still waits for one.
        var wanted: Bool { !state.withLock { $0.given } }

        func give(_ outcome: StageOutcome?) {
            let continuation = state.withLock { state -> CheckedContinuation<StageOutcome?, Never>? in
                guard !state.given else { return nil }
                state.given = true
                defer { state.continuation = nil }
                return state.continuation
            }
            continuation?.resume(returning: outcome)
        }
    }

    /// What a step of the run owes. Main.
    private func perform(_ effect: UpdateRun.Effect) {
        switch effect {
        case .offer(let tag, let because):
            records?.offered(tag, because: because)
        case .record(let event, let tag, let because):
            records?.record(event, of: tag, because: because)
        case .refuse(let tag):
            Self.writeMarker(tag, to: Self.refusedFile, what: "the refusal tombstone",
                             consequence: "this release will be downloaded and refused again at the next check")
        case .clearStaging:
            // Queued on the worker where the run made the step (`makeRun`).
            break
        case .say(let note):
            if note.always || asking.withLock({ $0 }) { say(note) }
        case .retrying(let delay, let failures):
            Log.info("update", ["retry-in-minutes": Int(delay.inSeconds / 60), "failures": failures])
            // A retry is nobody's press. A press that landed between the
            // failure and this (the run already checking again) is kept.
            if case .retryWait = run.state { asking.withLock { $0 = false } }
        case .reachedReady:
            tryApply(force: asking.withLock { $0 })
        }
    }

    /// A run's note, in the words it has always had.
    private func say(_ note: UpdateRun.Note) {
        switch note {
        case .couldNotCheck: flash("✕ Could not check for updates")
        case .newest:
            let (sentence, detail) = Voice.newest(Lodestar.version)
            voice(sentence, detail, 1, false)
        case .alreadyFailed(let tag): flash("✓ \(tag) already failed to start here\nLodestar waits for a newer release")
        case .found(let tag):
            let (sentence, detail) = Voice.found(tag)
            voice(sentence, detail, 0, true)
        case .notDownloaded: flash("✕ The update did not download")
        case .failedItsCheck: flash("✕ The update failed its check and was not installed")
        case .incompatible(let version, let why): flash("⚠ Lodestar \(version) \(why), so this Mac stays on \(Lodestar.version)")
        case .takingOver(let version):
            let (sentence, detail) = Voice.takingOver(version)
            voice(sentence, detail, 1, false)
        case .didNotInstall: flash("✕ The update did not install")
        }
    }

    /// The architectures a bundle's executable was built for.
    static func architectures(of bundle: URL) -> Set<String> {
        let types = Bundle(url: bundle)?.executableArchitectures?.map(\.intValue) ?? []
        return Set(types.compactMap { type -> String? in
            switch type {
            case NSBundleExecutableArchitectureARM64: return "arm64"
            case NSBundleExecutableArchitectureX86_64: return "x86_64"
            default: return nil
            }
        })
    }

    /// Apple silicon, even when this build runs translated.
    static var appleSilicon: Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }

    private static func clearStaging() {
        Log.attemptUnlessAbsent("update: could not clear the downloaded zip") {
            try FileManager.default.removeItem(at: Self.directory.appendingPathComponent("download.zip"))
        }
        Log.attemptUnlessAbsent("update: could not clear the staging folder") {
            try FileManager.default.removeItem(at: Self.directory.appendingPathComponent("staged"))
        }
    }

    /// How long one of the staging tools may take. `ditto` unpacking a
    /// bundle and `codesign` verifying it take seconds; two minutes is far
    /// past any healthy run, and short of leaving the update `.checking`
    /// for ever, which refuses every later check.
    static let toolDeadline: Duration = .seconds(120)

    enum RunOutcome: Equatable { case succeeded, failed, timedOut }

    /// A tool that never exits is stopped at the deadline, with whatever
    /// it started (`ChildProcess.run`, design/33). The calling thread is
    /// the update's worker queue, which blocks here by design.
    /// `ambient` is the Stoic context the run reports in (`process.*`,
    /// `deadline.expired`): the caller's own when none is named, which a
    /// dispatch queue has none of (see `runTool`).
    static func run(_ launchPath: String, _ arguments: [String],
                    within deadline: Duration = toolDeadline,
                    ambient: Ambient = .current) -> RunOutcome {
        let name = URL(fileURLWithPath: launchPath).lastPathComponent
        switch Programs.runBlocking(Programs.quiet(launchPath, arguments), timeout: deadline,
                                    label: "update.\(name)", ambient: ambient) {
        case .success(let result) where result.timedOut:
            return .timedOut
        case .success(let result):
            return result.succeeded ? .succeeded : .failed
        case .failure(let error):
            Log.error("update: \(name) could not be run: \(error)")
            return .failed
        }
    }

    /// `run` in the context this controller was made in, which is what the
    /// worker queue calls it with.
    func runTool(_ launchPath: String, _ arguments: [String],
                 within deadline: Duration = toolDeadline) -> RunOutcome {
        Self.run(launchPath, arguments, within: deadline, ambient: ambient)
    }

    // MARK: - The swap

    private func tryApply(force: Bool) {
        guard case .ready(let version, _, let bundle) = run.state, let installURL else { return }
        if !force {
            guard enabled, Updater.mayApply(
                engineQuiet: engineQuiet(),
                secondsSinceActivity: Moment.now.date.timeIntervalSince(lastActivity())
            ) else { return }
        }
        guard canSwap(installURL: installURL, force: force) else {
            run.send(.cannotSwap)
            return
        }
        let parent = installURL.deletingLastPathComponent()

        // Preflight: the swap moves exactly two things, and both slots must
        // look untouched. A lingering .previous means some other actor — a
        // watchdog mid-verdict, a manual reinstall — is still mid-story;
        // deleting it from here is how an install died once. This one is
        // usually transient (a watchdog reaps it within ~45s), so the
        // verified bundle is kept and the 60s poll retries rather than
        // paying for the whole download again.
        let previous = parent.appendingPathComponent("lodestar.app.previous")
        guard !FileManager.default.fileExists(atPath: previous.path) else {
            Log.info("update", ["phase": "deferred", "reason": "an earlier swap is still unresolved"])
            if force { flash("⟲ An earlier update is still finishing\nLodestar tries again on its own") }
            return
        }

        // Whoever moved it is who hears it: the poll's quiet swap is nobody's.
        asking.withLock { $0 = force }
        run.send(.apply)
        guard case .applying = run.state else { return }
        Log.info("update", ["phase": "applying", "to": version])

        do {
            try swapBundles(bundle, installURL, previous)
        } catch {
            Log.error("update swap failed: \(error)")
            run.send(.swapFailed("\(error)"))
            return
        }

        // The build is in place. The record is told now (the watchdog starts
        // after the marker, so it cannot be named here: the pid this process
        // has is the one it watches the pid file for), and the marker and the
        // watchdog follow at once, since the watchdog is what undoes a swap
        // that does not take.
        records?.record(.apply, of: version,
                        because: "swapped in over \(Lodestar.version) by pid \(ProcessInfo.processInfo.processIdentifier); its watchdog follows")
        handOver(installURL, previous, version)
    }

    /// The marker and the watchdog, then the successor. Main.
    private func handOverForReal(_ installURL: URL, previous: URL, version: String) {
        let marker = Self.directory.appendingPathComponent("updated-to")
        Self.writeMarker(version, to: marker, what: "the updated-to marker",
                         consequence: "the new build will not announce the update")
        spawnWatchdog(app: installURL, previous: previous, version: version)
        // The successor confirms the record it finds, so it is launched once
        // the apply is committed, where an apply still queued met a successor
        // that confirmed a staged record and wrote the release's history wrong.
        // Bounded: a record never holds up an update, and the store that does
        // not answer in two seconds leaves the marker to carry it, as before.
        guard let records else {
            launchSuccessor(installURL)
            return
        }
        Task { @MainActor in
            do {
                try await abandoningAsyncAfter(.seconds(2), label: "update.apply-recorded") { await records.settled() }
            } catch {
                Log.warning("update", ["record": "apply not committed before the relaunch", "error": "\(error)",
                                       "consequence": "the successor's marker carries the update"])
            }
            self.launchSuccessor(installURL)
        }
    }

    /// The swapped-in build starts once. When launchd's job is this
    /// instance, launchd restarts the job: it stops this process and starts
    /// the new build in its place, already the supervised one. Every update
    /// used to boot twice, a new instance through LaunchServices and then
    /// launchd's after it handed the session over, two full launches and
    /// two handovers of the keys a couple of seconds apart. The run stays
    /// `applying`: this process is done deciding things.
    private func launchSuccessor(_ installURL: URL) {
        let me = ProcessInfo.processInfo.processIdentifier
        guard LoginAgent.successorStart(state: agentState(), me: me) == .restartJob else {
            return openSuccessor(installURL)
        }
        guard let helper = SystemEvents.spawnDetached(LoginAgent.restart(uid: getuid())) else {
            Log.error("update", ["successor": "the job could not be restarted, so a new instance starts"])
            return openSuccessor(installURL)
        }
        Log.info("update", ["successor": "launchd restarts its job from the new build"])
        // A refusal comes back as an exit status; the restart itself ends
        // this process. Refused, the new build starts the other way, and
        // the watchdog still judges whichever comes up.
        DetachedProcess.onFailure(of: helper) { [weak self] exit in
            Log.error("update", ["successor": "launchd refused the restart, so a new instance starts", "exit": "\(exit)"])
            self?.openSuccessor(installURL)
        }
    }

    private func openSuccessor(_ installURL: URL) {
        // The successor's boot takes over the pid file and SIGTERMs this
        // process — the same handoff every manual reinstall already uses.
        //
        // createsNewApplicationInstance is the launch: by default
        // LaunchServices "opens" a running app by activating the running
        // process, so the swapped-in build would never start — the old
        // instance would just come forward, the pid file would never
        // change hands, and the watchdog would roll the swap back.
        SystemEvents.openApplication(at: installURL, configuration: Self.successorLaunch) { _, _ in }
    }

    /// The new build into the install's place, the old one kept at
    /// `previous`. In one step wherever the file system allows it, so there
    /// is no moment with no app at the path: a crash in that moment would
    /// leave no Lodestar to relaunch, and a login agent that reads a missing
    /// app as an uninstall. A failure puts everything back as it was.
    static func swapIn(_ bundle: URL, at install: URL, keepingOldAt previous: URL) throws {
        let files = FileManager.default
        do {
            try PosixFileSystem().exchange(bundle.path, install.path)
        } catch {
            // Another volume, or one that cannot exchange: two moves.
            Log.info("update", ["swap": "two moves", "reason": "\(error)"])
            do {
                try files.moveItem(at: install, to: previous)
                try files.moveItem(at: bundle, to: install)
            } catch {
                if !files.fileExists(atPath: install.path), files.fileExists(atPath: previous.path) {
                    Log.attempt("update: could not put the previous bundle back after a failed swap") {
                        try files.moveItem(at: previous, to: install)
                    }
                }
                throw error
            }
            return
        }
        // The new build is in place, and the old one sits where it was staged.
        do {
            try files.moveItem(at: bundle, to: previous)
        } catch {
            Log.attempt("update: could not exchange the bundles back after a failed move") {
                try PosixFileSystem().exchange(bundle.path, install.path)
            }
            throw error
        }
    }

    /// How the successor is launched. A new instance, for the reason above,
    /// and never activated: brought forward, it was the frontmost app for
    /// the seconds of the handover, and with no window to take a key it
    /// answered every key typed meanwhile with the alert.
    static var successorLaunch: NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        return configuration
    }

    // MARK: - The watchdog (bless or roll back)

    /// A detached observer, in its own session so neither our exit nor
    /// launchd's process-group cleanup takes it down. It never decides health
    /// itself: the pid file changing hands is the verdict, plus the
    /// successor's word that its router answered when links depend on it.
    private func spawnWatchdog(app: URL, previous: URL, version: String) {
        let path = Self.directory.appendingPathComponent("watchdog.sh")
        Self.writeMarker(Self.watchdogScript, to: path, what: "the watchdog script",
                         consequence: "the swap has no one to roll it back, or an older script runs in its place")
        let pidFile = Paths.pidFile
        DetachedProcess.spawn(["/bin/bash", path.path, app.path, previous.path,
                       "\(ProcessInfo.processInfo.processIdentifier)", version,
                       Self.directory.path, pidFile.path,
                       requiresRouting() ? "1" : "0"])
    }

    /// The watchdog, as text: a static so a test can read what it will
    /// do. Two verdicts bless a successor — the pid file changed hands,
    /// and the successor *answers*. A frozen build writes its pid and
    /// looks alive; it does not answer `state` on its control socket,
    /// because the verb runs on the main thread and that is the thread
    /// that froze. So the probe asks, with a three-second alarm, and a
    /// build that never answers inside the window is rolled back like
    /// one that never booted.
    static let watchdogScript = """
    #!/bin/bash
    # lodestar update watchdog: bless the new build or put the old one back.
    APP="$1"; PREVIOUS="$2"; OLDPID="$3"; VERSION="$4"; MARKERS="$5"; PIDFILE="$6"
    ROUTING="$7"
    CLI="$APP/Contents/MacOS/lodestar"
    for _ in 1 2 3 4 5 6 7 8 9; do
        sleep 5
        PID=$(cat "$PIDFILE" 2>/dev/null)
        if [ -n "$PID" ] && [ "$PID" != "$OLDPID" ] && kill -0 "$PID" 2>/dev/null; then
            # Alive is not enough: the successor has to answer on its
            # control socket, from its main thread, inside three seconds.
            # A frozen main thread holds the pid and answers nothing.
            if ! perl -e 'alarm shift; exec @ARGV' 3 "$CLI" state --json >/dev/null 2>&1; then
                continue
            fi
            # While Lodestar holds the browser role, booting is not proof.
            # The successor has to say its router answered, in its own
            # voice: the marker carries the new pid, so a stale one from
            # the build being replaced cannot bless anything.
            if [ "$ROUTING" = "1" ] && [ "$(cat "$MARKERS/routes-ok" 2>/dev/null)" != "$PID" ]; then
                continue
            fi
            rm -rf "$PREVIOUS"
            exit 0
        fi
    done
    rm -f "$MARKERS/routes-ok"
    # The handover failed, whatever happens next: drop the success
    # marker first, above the rollback gate. Left behind, it would fire
    # a false "updated" flash whenever that version finally does boot.
    rm -f "$MARKERS/updated-to"
    # Roll back only while the old bundle is still there to restore.
    # If .previous is gone, another actor already resolved this swap —
    # deleting the app with nothing to put back is never the answer.
    [ -d "$PREVIOUS" ] || exit 0
    # The failed build steps aside, and is deleted only once the old one
    # stands in its place. Deleting it first left no app at the path for
    # as long as the delete took, and a watchdog stopped inside it left
    # half an app with the old build stranded beside it. If the old build
    # will not move back, the failed one returns: an app at the path,
    # even the wrong one, is still something to launch.
    FAILED="$PREVIOUS.failed"
    rm -rf "$FAILED"
    mv "$APP" "$FAILED" || exit 1
    if ! mv "$PREVIOUS" "$APP"; then
        mv "$FAILED" "$APP"
        exit 1
    fi
    printf '%s' "$VERSION" > "$MARKERS/rolled-back"
    # -n: launch a fresh instance even though the old process may still
    # be running — its boot takes the pid file and announces the marker.
    # -g: behind the app in front, so keys typed meanwhile never reach it.
    open -g -n "$APP"
    rm -rf "$FAILED"
    """
}
