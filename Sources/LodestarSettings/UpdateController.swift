import AppKit
import LodestarConfig
import LodestarCore
import LodestarShell
import Stoic
import StoicProcess
import StoicStore
import StoicTime
import Synchronization

package final class UpdateController {
    private let installURL: URL?

    private static let directory = Paths.update
    private static let refusedFile = directory.appendingPathComponent("refused")
    private static let feedURL = Updater.previewURL
    private static let requirement = """
    anchor apple generic and identifier "com.vaccone.lodestar" \
    and certificate leaf[subject.OU] = "\(Lodestar.teamID)"
    """

    package var enabled = true {
        didSet {
            guard !enabled, oldValue else { return }
            run.send(.turnedOff)
        }
    }

    package var channel = Updater.Channel.stable {
        didSet {
            guard channel != oldValue else { return }
            run.send(.channel(channel))
        }
    }

    package var engineQuiet: () -> Bool = { false }
    package var agentState: () -> LoginAgent.State = { .unknown("not wired") }
    package var lastActivity: () -> Date = { .distantPast }
    package var flash: (String) -> Void = { _ in }
    package var voice: (_ sentence: String, _ detail: String?, _ mark: Double, _ stands: Bool) -> Void = { _, _, _, _ in }
    package var lightMark: (Double) -> Void = { _ in }

    package enum Voice {
        package static func found(_ tag: String) -> (String, String) {
            ("A newer Lodestar is on its way", "\(tag.hasPrefix("v") ? String(tag.dropFirst()) : tag) · downloading")
        }

        static func newest(_ version: String) -> (String, String) {
            ("This is the newest Lodestar", version)
        }

        package static func takingOver(_ version: String) -> (String, String) {
            ("The new Lodestar takes over in a moment", "\(version) · downloaded and verified")
        }

        package static func updated(_ version: String) -> (String, String) {
            ("Lodestar has updated", "Now \(version)")
        }
    }

    package var requiresRouting: () -> Bool = { false }

    package private(set) var justUpdated = false

    package func confirmRoutingHealthy() {
        let marker = Self.directory.appendingPathComponent("routes-ok")
        Self.writeMarker("\(ProcessInfo.processInfo.processIdentifier)", to: marker,
                         what: "the routing-healthy marker",
                         consequence: "the watchdog will not bless this build and rolls it back")
    }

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

    private typealias Machine = StateMachine<UpdateRun.State, UpdateRun.Event>
    private lazy var run: Machine = makeRun()
    private let asking = Asking()

    private final class Asking: Sendable {
        private let value = Mutex(false)
        func withLock<R>(_ body: (inout Bool) -> R) -> R {
            value.withLock { body(&$0) }
        }
    }

    private var firstCheck: Task<Void, Never>?
    private var dailyCheck: Task<Void, Never>?
    private var applyPoll: Task<Void, Never>?
    // Not URLSession.shared: a trickling response would hold the run in checking for days.
    private let feedClient = UpdateFeed.client()
    private let downloads = UpdateDownload.client()
    private let worker = DispatchQueue(label: "lodestar.update", qos: .utility)
    private let ambient = Ambient.current

    private let records: ReleaseRecords?

    var announcementDelay: Duration = .seconds(4)

    var workerWait: Duration = .seconds(150)

    var deliveryRetryDelay: Duration = .seconds(10)

    var running: Bool {
        switch run.state {
        case .checking, .downloading, .staging, .applying: true
        case .idle, .ready, .retryWait: false
        }
    }

    var readyVersion: String? {
        if case let .ready(version, _, _) = run.state {
            return version
        }
        return nil
    }

    var failuresInARow: Int {
        switch run.state {
        case let .checking(run), let .downloading(_, run), let .staging(_, run), let .retryWait(run, _): run.failures
        case .idle, .ready, .applying: 0
        }
    }

    var retryPending: Bool {
        if case .retryWait = run.state {
            return true
        }
        return false
    }

    var readFeed: @Sendable (URL, Urgency) async throws -> Data = { _, _ in throw URLError(.notConnectedToInternet) }
    var fetchZip: @Sendable (Updater.Release, (@Sendable (Double) -> Void)?) async throws -> Void = { _, _ in
        throw URLError(.notConnectedToInternet)
    }

    var stageRelease: @Sendable (_ release: Updater.Release, _ wanted: @Sendable () -> Bool) -> StageOutcome = { _, _ in
        .failed("not wired")
    }

    var swapBundles: (_ bundle: URL, _ install: URL, _ previous: URL) throws -> Void = UpdateController.swapIn
    var startWatchdog: (_ install: URL, _ previous: URL, _ version: String) -> Void = { _, _, _ in }
    var handOver: (_ install: URL, _ version: String) -> Void = { _, _ in }

    enum StageOutcome: Equatable, Sendable {
        case staged(version: String, bundle: URL)
        case failed(String)
        case incompatible(version: String, why: String)
    }

    private func reachTheWorld() {
        let feedClient = feedClient, downloads = downloads, ambient = ambient
        readFeed = { url, urgency in
            try await withUrgency(urgency) { try await UpdateFeed.data(from: url, client: feedClient) }
        }
        fetchZip = { release, progress in
            try await UpdateDownload.fetch(release, to: UpdateController.zipPath, client: downloads, progress: progress)
        }
        stageRelease = { release, wanted in UpdateController.unpackAndVerify(release, ambient: ambient, wanted: wanted) }
        startWatchdog = { [weak self] install, previous, version in self?.spawnWatchdog(app: install, previous: previous, version: version) }
        handOver = { [weak self] install, _ in self?.handOverForReal(install) }
    }

    package init() {
        let installed = Updater.isInstalled(bundlePath: Bundle.main.bundlePath,
                                            home: Paths.userHome.path)
            ? Bundle.main.bundleURL : nil
        installURL = installed
        records = installed == nil ? nil : ReleaseRecords()
        reachTheWorld()
    }

    package init(installURL: URL?, records: ReleaseRecords?) {
        self.installURL = installURL
        self.records = installURL == nil ? nil : records
        reachTheWorld()
    }

    package func start() {
        guard installURL != nil else { return }
        boot()
        Log.attempt("update: could not make the update folder") {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        }
        records?.abandonInFlight()
        worker.async { Self.clearStaging() }
        firstCheck = onMain(after: .seconds(180), clock: Ambient.current.livenessClock) { [weak self] in
            guard let self else { return }
            handoverSettled()
            check(force: false)
        }
        dailyCheck = onMain(every: .seconds(24 * 3600), label: "update.daily-check") { [weak self] in
            guard let self else { return true }
            check(force: false)
            return false
        }
    }

    private func startApplyPollIfReady() {
        guard case .ready = run.state, applyPoll == nil else { return }
        applyPoll = onMain(every: .seconds(60), label: "update.apply") { [weak self] in
            guard let self else { return true }
            guard case .ready = run.state else {
                applyPoll = nil
                return true
            }
            tryApply(force: false)
            if case .ready = run.state {
                return false
            }
            applyPoll = nil
            return true
        }
    }

    private static let updatedMarker = directory.appendingPathComponent("updated-to")
    private static let rolledBackMarker = directory.appendingPathComponent("rolled-back")

    package func acknowledgeBoot() {
        guard installURL != nil else { return }
        Log.attemptUnlessAbsent("update: could not retire the updated marker") {
            try FileManager.default.removeItem(at: Self.updatedMarker)
        }
        Log.attemptUnlessAbsent("update: could not retire the rolled back marker") {
            try FileManager.default.removeItem(at: Self.rolledBackMarker)
        }
    }

    func boot() {
        let updated = Self.text(of: Self.updatedMarker)
        let rolledBack = Self.text(of: Self.rolledBackMarker)
        let tombstone = refusedTag
        let here = Lodestar.version
        let sameVersion = updated.map { Self.isThisBuild($0) } ?? false
        if let version = updated {
            if sameVersion {
                justUpdated = true
                Log.info("update", ["phase": "completed", "version": version])
            } else {
                Log.attemptUnlessAbsent("update: could not remove the updated marker of a build that did not change the binary") {
                    try FileManager.default.removeItem(at: Self.updatedMarker)
                }
                Self.writeMarker(version, to: Self.refusedFile, what: "the refusal tombstone",
                                 consequence: "this release will be offered, applied and relaunched again at the next check — a relaunch loop")
                Log.error("update to \(version) did not change the binary — still \(here); refusing it until a newer release ships")
            }
        }
        if let version = rolledBack {
            Self.writeMarker(version, to: Self.refusedFile, what: "the refusal tombstone",
                             consequence: "this release will be offered and rolled back again at the next check — a relaunch loop")
            Log.error("update rolled back: \(version) never took the pid file — refusing it until a newer release ships")
        }

        guard let records else { return }
        let input = ReleaseRecords.Boot(version: here, pid: ProcessInfo.processInfo.processIdentifier,
                                        tombstone: tombstone, updated: updated, rolledBack: rolledBack)
        let rolledBackMarker = Self.rolledBackMarker
        let booting = Task { () -> ReleaseRecords.BootResult? in
            let result = await records.boot(input)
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
            Task { [weak self] in
                let result = await booting.value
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

    private func deliverOwed(by records: ReleaseRecords) async -> Bool {
        await records.deliver(deciding: Self.decide) { [weak self] delivery in self?.present(delivery) }
    }

    private static func decide(_ delivery: ReleaseRecords.Delivery) -> DeliveryResult {
        if case .running = delivery.announcement, !isThisBuild(delivery.id) {
            return .discard(reason: "\(delivery.id) is not the release this is")
        }
        return .delivered
    }

    private func sayFromMarkers(updated: String?, rolledBack: String?, recorded: ReleaseRecords.BootResult?,
                                delivered: Bool)
    {
        let rolledBackMarker = Self.rolledBackMarker
        DispatchQueue.main.async {
            if let version = updated, recorded?.updated != .running || !delivered {
                let (sentence, detail) = Voice.updated(version)
                self.voice(sentence, detail, 1, false)
            }
            if let version = rolledBack, recorded?.rolledBack != .rolledBack || !delivered {
                self.flash("⚠ \(version) did not start, so Lodestar went back to \(Lodestar.version)")
                Log.attemptUnlessAbsent("update: could not remove the rolled back marker after announcing it") {
                    try FileManager.default.removeItem(at: rolledBackMarker)
                }
            }
        }
    }

    private func present(_ delivery: ReleaseRecords.Delivery) {
        switch delivery.announcement {
        case .running:
            let (sentence, detail) = Voice.updated(delivery.id)
            voice(sentence, detail, 1, false)
        case .rolledBack:
            flash("⚠ \(delivery.id) did not start, so Lodestar went back to \(Lodestar.version)")
        }
    }

    private static func isThisBuild(_ text: String) -> Bool {
        guard let version = Updater.parseVersion(text), let here = Updater.parseVersion(Lodestar.version) else { return false }
        return Updater.sameVersion(version, here)
    }

    private static func text(of url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    private var refusedTag: String? {
        Self.text(of: Self.refusedFile)
    }

    func mayOffer(_ release: Updater.Release) -> Bool {
        Updater.shouldOffer(release, refusedTag: refusedTag) && records?.refuses(release.tag) != true
    }

    package func check(force: Bool) {
        guard let installURL else {
            if force {
                flash("✕ Updates apply to the installed app only")
            }
            return
        }
        guard enabled || force else { return }
        switch run.state {
        case let .applying(version):
            if force {
                flash("⟲ Already updating to \(version)\nThe new build takes over on its own")
            }
            return
        case .ready:
            if force {
                asking.withLock { $0 = true }
            }
            tryApply(force: force)
            return
        case .checking:
            if force {
                asking.withLock { $0 = true }
            }
            return
        case let .downloading(release, _), let .staging(release, _):
            if force {
                asking.withLock { $0 = true }
                let (sentence, detail) = Voice.found(release.tag)
                voice(sentence, detail, 0, true)
            }
            return
        case .idle, .retryWait:
            break
        }
        guard canSwap(installURL: installURL, force: force) else { return }
        asking.withLock { $0 = force }
        Log.info("update", ["phase": "checking", "force": "\(force)", "channel": channel.rawValue])
        run.send(.check(channel))
    }

    private func makeRun() -> Machine {
        let machine = Machine(UpdateRun.self, initial: .idle, label: UpdateRun.name,
                              clock: Ambient.current.livenessClock)
        { [weak self, worker, records] effect in
            switch effect {
            case .clearStaging:
                worker.async { Self.clearStaging() }
            case let .offer(tag, because):
                records?.offered(tag, because: because)
            case let .record(event, tag, because):
                records?.record(event, of: tag, because: because)
            case let .refuse(tag):
                Self.writeMarker(tag, to: Self.refusedFile, what: "the refusal tombstone",
                                 consequence: "this release will be downloaded and refused again at the next check")
            case let .say(note):
                guard let self, note.always || asking.withLock({ $0 }) else { return }
                DispatchQueue.main.async { self.say(note) }
            case .retrying, .reachedReady, .handOver:
                DispatchQueue.main.async { self?.perform(effect) }
            }
        }
        machine.whileIn(where: {
            if case .checking = $0 {
                true
            } else {
                false
            }
        }, label: "update.feed") { [weak self] sender in
            await self?.readTheFeed(sender)
        }
        machine.whileIn(where: {
            if case .downloading = $0 {
                true
            } else {
                false
            }
        }, label: "update.download") { [weak self] sender in
            await self?.download(sender)
        }
        machine.whileIn(where: {
            if case .staging = $0 {
                true
            } else {
                false
            }
        }, label: "update.stage") { [weak self] sender in
            await self?.stage(sender)
        }
        return machine
    }

    private static func seed() -> UInt64 {
        var generator = RandomSource.system.generator()
        return generator.next()
    }

    private func readTheFeed(_ sender: Machine.Sender) async {
        guard case let .checking(checking) = run.state else { return }
        let channel = checking.channel
        let feed = channel == .stable ? Updater.stableURL : Self.feedURL
        let urgency: Urgency = asking.withLock { $0 } ? .userInitiated : .background
        let data: Data
        do {
            data = try await readFeed(feed, urgency)
        } catch {
            if Task.isCancelled {
                return
            }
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

    private func canSwap(installURL: URL, force: Bool) -> Bool {
        let parent = installURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            Log.error("update: \(parent.path) is not writable — leaving the manual lanes to it")
            if force {
                flash("✕ Lodestar cannot update where it is installed\nMove it to Applications")
            }
            return false
        }
        guard FileManager.default.fileExists(atPath: installURL.path) else {
            Log.error("update: nothing at \(installURL.path) — standing down")
            if force {
                flash("✕ The installed Lodestar is missing\nDownload it again from the site")
            }
            return false
        }
        return true
    }

    static let zipPath = directory.appendingPathComponent("download.zip")

    private func download(_ sender: Machine.Sender) async {
        guard case let .downloading(release, _) = run.state else { return }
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
            if asking.withLock({ $0 }) {
                light.report(share)
            }
        }
        do {
            try await fetchZip(release, progress)
        } catch {
            if Task.isCancelled {
                return
            }
            let problem = UpdateDownload.problem(error, release: release)
            Log.error("update check: download failed (\(problem))")
            sender.send(.downloadFailed(problem: problem, seed: Self.seed()))
            return
        }
        sender.send(.downloaded)
    }

    enum Drain: Sendable { case drained, late, cancelled }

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

    private final class DrainAnswer: Sendable {
        private let state = Mutex<(continuation: CheckedContinuation<Drain, Never>?, given: Drain?)>((nil, nil))

        func wait(_ continuation: CheckedContinuation<Drain, Never>) {
            let early = state.withLock { state -> Drain? in
                if let given = state.given {
                    return given
                }
                state.continuation = continuation
                return nil
            }
            if let early {
                continuation.resume(returning: early)
            }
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

    // stoic:allow(unchecked-sendable): `controller` is weak, set once in `init`, and used only inside `DispatchQueue.main.async`; `shown` is read and written only under `lock`
    private final class MarkLight: @unchecked Sendable {
        private weak var controller: UpdateController?
        private let lock = NSLock()
        private var shown = -1

        init(_ controller: UpdateController) {
            self.controller = controller
        }

        func report(_ share: Double) {
            DispatchQueue.main.async { [self] in
                let faces = LitMark.litCount(share)
                guard lock.withLock({ defer { shown = faces }; return faces != shown }) else { return }
                controller?.lightMark(share)
            }
        }
    }

    private func stage(_ sender: Machine.Sender) async {
        guard case let .staging(release, _) = run.state else { return }
        let stageRelease = stageRelease
        let worker = worker
        let answer = StagingAnswer()
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<StageOutcome?, Never>) in
                answer.wait(continuation)
                worker.async { answer.give(stageRelease(release) { answer.wanted }) }
            }
        } onCancel: {
            answer.give(nil)
        }
        switch outcome {
        case nil:
            return
        case let .staged(version, bundle):
            Log.info("update", ["phase": "staged", "version": version])
            sender.send(.staged(version: version, bundle: bundle))
        case let .failed(message):
            Log.error("update staging: \(message)")
            sender.send(.stageFailed(message))
        case let .incompatible(version, why):
            Log.info("update", ["phase": "refused", "version": version, "reason": why])
            sender.send(.incompatible(version: version, why: why))
        }
    }

    static func unpackAndVerify(_ release: Updater.Release, ambient: Ambient,
                                wanted: @Sendable () -> Bool = { true }) -> StageOutcome
    {
        let zip = zipPath
        let abandoned = StageOutcome.failed("the run stopped before staging finished")
        guard wanted() else { return abandoned }
        let staging = directory.appendingPathComponent("staged", isDirectory: true)
        Log.attemptUnlessAbsent("update: could not clear the staging folder") {
            try FileManager.default.removeItem(at: staging)
        }
        func step(_ what: String, _ launchPath: String, _ arguments: String...) -> String? {
            guard wanted() else { return "the run stopped before \(what)" }
            switch run(launchPath, arguments, ambient: ambient) {
            case .succeeded: return nil
            case .failed: return "\(what) failed"
            case .timedOut: return "\(what) did not finish in \(Int(toolDeadline.components.seconds)) s"
            }
        }
        if let failed = step("unpack", "/usr/bin/ditto", "-x", "-k", zip.path, staging.path) {
            return .failed(failed)
        }
        guard wanted() else { return abandoned }
        Log.attemptUnlessAbsent("update: could not remove the downloaded zip") { try FileManager.default.removeItem(at: zip) }
        let bundle = staging.appendingPathComponent("lodestar.app")

        // We are the gate: a zip this process downloads has no quarantine, so Gatekeeper never assesses it.
        if let failed = step("codesign integrity check",
                             "/usr/bin/codesign", "--verify", "--strict", "--deep", bundle.path)
        {
            return .failed(failed)
        }
        if let failed = step("signature check (this team's Developer ID)",
                             "/usr/bin/codesign", "--verify", "-R=\(requirement)", bundle.path)
        {
            return .failed(failed)
        }
        let plist = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        guard let stagedVersion = plist?["CFBundleShortVersionString"] as? String,
              let staged = Updater.parseVersion(stagedVersion),
              Updater.sameVersion(staged, release.version)
        else {
            return .failed("staged bundle version does not match the release tag")
        }

        if let why = Updater.incompatibility(
            architectures: architectures(of: bundle),
            minimumSystem: plist?["LSMinimumSystemVersion"] as? String,
            appleSilicon: appleSilicon, system: ProcessInfo.processInfo.operatingSystemVersion,
        ) {
            return .incompatible(version: stagedVersion, why: why)
        }
        return .staged(version: stagedVersion, bundle: bundle)
    }

    private final class StagingAnswer: Sendable {
        private let state = Mutex<(continuation: CheckedContinuation<StageOutcome?, Never>?, given: Bool)>((nil, false))

        func wait(_ continuation: CheckedContinuation<StageOutcome?, Never>) {
            let early = state.withLock { state -> Bool in
                if state.given {
                    return true
                }
                state.continuation = continuation
                return false
            }
            if early {
                continuation.resume(returning: nil)
            }
        }

        var wanted: Bool {
            !state.withLock { $0.given }
        }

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

    private func perform(_ effect: UpdateRun.Effect) {
        switch effect {
        case .offer, .record, .refuse, .clearStaging, .say:
            break
        case let .retrying(delay, failures):
            Log.info("update", ["retry-in-minutes": Int(delay.inSeconds / 60), "failures": failures])
            if case .retryWait = run.state {
                asking.withLock { $0 = false }
            }
        case .reachedReady:
            tryApply(force: asking.withLock { $0 })
            startApplyPollIfReady()
        case let .handOver(version):
            guard let installURL else { return }
            handOver(installURL, version)
        }
    }

    private func say(_ note: UpdateRun.Note) {
        switch note {
        case .couldNotCheck: flash("✕ Could not check for updates")
        case .newest:
            let (sentence, detail) = Voice.newest(Lodestar.version)
            voice(sentence, detail, 1, false)
        case let .alreadyFailed(tag): flash("✓ \(tag) already failed to start here\nLodestar waits for a newer release")
        case let .found(tag):
            let (sentence, detail) = Voice.found(tag)
            voice(sentence, detail, 0, true)
        case .notDownloaded: flash("✕ The update did not download")
        case .failedItsCheck: flash("✕ The update failed its check and was not installed")
        case let .incompatible(version, why): flash("⚠ Lodestar \(version) \(why), so this Mac stays on \(Lodestar.version)")
        case let .takingOver(version):
            let (sentence, detail) = Voice.takingOver(version)
            voice(sentence, detail, 1, false)
        case .didNotInstall: flash("✕ The update did not install")
        }
    }

    static func architectures(of bundle: URL) -> Set<String> {
        let types = Bundle(url: bundle)?.executableArchitectures?.map(\.intValue) ?? []
        return Set(types.compactMap { type -> String? in
            switch type {
            case NSBundleExecutableArchitectureARM64: "arm64"
            case NSBundleExecutableArchitectureX86_64: "x86_64"
            default: nil
            }
        })
    }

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

    static let toolDeadline: Duration = .seconds(120)

    enum RunOutcome: Equatable { case succeeded, failed, timedOut }

    static func run(_ launchPath: String, _ arguments: [String],
                    within deadline: Duration = toolDeadline,
                    ambient: Ambient = .current) -> RunOutcome
    {
        let name = URL(fileURLWithPath: launchPath).lastPathComponent
        let ran = withAmbient({ $0 = ambient }) {
            Programs.runBlocking(Programs.quiet(launchPath, arguments), timeout: deadline, label: "update.\(name)")
        }
        switch ran {
        case let .success(result) where result.timedOut:
            return .timedOut
        case let .success(result):
            return result.succeeded ? .succeeded : .failed
        case let .failure(error):
            Log.error("update: \(name) could not be run: \(error)")
            return .failed
        }
    }

    private var handoverOver = false

    func handoverSettled() {
        handoverOver = true
        if case .idle = run.state {
            reapLeftovers()
        }
    }

    private func reapLeftovers() {
        guard let installURL else { return }
        let previous = installURL.deletingLastPathComponent().appendingPathComponent("lodestar.app.previous")
        Log.attemptUnlessAbsent("update: could not remove the previous bundle") {
            try FileManager.default.removeItem(at: previous)
        }
        Log.attemptUnlessAbsent("update: could not remove the failed bundle a rollback set aside") {
            try FileManager.default.removeItem(at: previous.appendingPathExtension("failed"))
        }
    }

    func runTool(_ launchPath: String, _ arguments: [String],
                 within deadline: Duration = toolDeadline) -> RunOutcome
    {
        Self.run(launchPath, arguments, within: deadline, ambient: ambient)
    }

    private func tryApply(force: Bool) {
        guard case let .ready(version, _, bundle) = run.state, let installURL else { return }
        if !force {
            guard enabled, Updater.mayApply(
                engineQuiet: engineQuiet(),
                secondsSinceActivity: Moment.now.date.timeIntervalSince(lastActivity()),
            ) else { return }
        }
        guard canSwap(installURL: installURL, force: force) else {
            run.send(.cannotSwap)
            return
        }
        let parent = installURL.deletingLastPathComponent()

        let previous = parent.appendingPathComponent("lodestar.app.previous")
        if handoverOver {
            reapLeftovers()
        }
        guard !FileManager.default.fileExists(atPath: previous.path) else {
            Log.info("update", ["phase": "deferred", "reason": "an earlier swap is still unresolved"])
            if force {
                flash("⟲ An earlier update is still finishing\nLodestar tries again on its own")
            }
            return
        }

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

        Self.writeMarker(version, to: Self.updatedMarker, what: "the updated-to marker",
                         consequence: "the new build will not announce the update")
        startWatchdog(installURL, previous, version)
        run.send(.swapped(because:
            "swapped in over \(Lodestar.version) by pid \(ProcessInfo.processInfo.processIdentifier); its watchdog follows"))
    }

    private func handOverForReal(_ installURL: URL) {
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
        DetachedProcess.onFailure(of: helper) { [weak self] exit in
            Log.error("update", ["successor": "launchd refused the restart, so a new instance starts", "exit": "\(exit)"])
            self?.openSuccessor(installURL)
        }
    }

    private func openSuccessor(_ installURL: URL) {
        SystemEvents.openApplication(at: installURL, configuration: Self.successorLaunch) { _, _ in }
    }

    static func swapIn(_ bundle: URL, at install: URL, keepingOldAt previous: URL) throws {
        let files = FileManager.default
        do {
            try PosixFileSystem().exchange(bundle.path, install.path)
        } catch {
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
        do {
            try files.moveItem(at: bundle, to: previous)
        } catch {
            Log.attempt("update: could not exchange the bundles back after a failed move") {
                try PosixFileSystem().exchange(bundle.path, install.path)
            }
            throw error
        }
    }

    static var successorLaunch: NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        return configuration
    }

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
