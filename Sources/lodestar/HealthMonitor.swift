import AppKit
import ApplicationServices
import CoreGraphics
import Carbon.HIToolbox
import IOKit.ps
import LodestarCore
import Stoic
import StoicTime

/// The hands' pulse, gathered: keystroke counts arrive from the main event
/// tap (which already sees every key), clicks, motion and scroll bursts
/// from a listen-only tap of its own. All accumulation happens in
/// `HealthPulse`, `ClickPulse` and `PointerTracker` (core, tested); this
/// class is the plumbing and the gate.
///
/// **No tap callback ever takes a lock.** Every entry point — the key
/// tap's on main, the mouse tap's on its own thread — copies the few
/// fields it needs off the event and hands them to one serial queue,
/// which owns every piece of mutable state here. There is nothing to
/// deadlock on because there is nothing to lock: the first click after
/// boot once took the monitor's lock and then asked the lid under the
/// same lock, and the tap thread waited on itself, the main thread on
/// the tap, and the system switched the key tap off for not answering.
/// A callback that only enqueues cannot do that, whatever is added to
/// the work behind it later. Events leave for the observation store on
/// the main thread, which is where that store lives.
///
/// Provenance discipline matches the coach's: only hardware-origin events
/// count as the hand's. Posted clicks — the click door's own pointer walk
/// first among them — are counted apart, as what the tool did.
final class HealthMonitor {
    /// Where pulses land. Set once at boot. Touched on main only.
    var observations: ObservationStore?

    /// What the shell knows at a window's close that the presses do not.
    struct WindowContext {
        var app: String?
        var category: AppCategory?
        var dictation: Bool
    }
    var context: (() -> WindowContext)?
    /// A click is a road a focus change can take; the tracker hears
    /// about it here, from the same tap that prices it.
    var roads: RoadTracker?
    /// The harness turns the real mouse tap off: a test process listening
    /// to the person's actual mouse is not a test.
    var listensToTheMouse = true

    /// Owns the state below. Serial, utility: a keystroke never waits on
    /// it, and nothing on it ever waits on a tap.
    private let queue = DispatchQueue(label: "lodestar.health", qos: .utility)
    // MARK: Queue-owned state
    private var pulse = HealthPulse()
    private var clickPulse = ClickPulse()
    private var window = HoldWindow()
    private var tracker = PointerTracker()
    private var pendingClicks: [PendingClick] = []
    private var pendingPosted: [Date] = []
    private var pendingReleases: [PendingRelease] = []
    private var pendingReturns: [PendingReturn] = []
    private var pendingScrolls: [PendingScroll] = []
    private var lastKeyAt: Date?
    private var lastMouseAt: Date?
    private var lastDownAt: Date?
    private var lastDownButton = 0
    private var lastPressure: (stage: Int, pressure: Double, at: Date)?
    private var sampledRole: String?
    private var lidCached: Bool?
    private var lidAt = Date.distantPast
    private var pressureSamples = 0
    private var minutes = 0
    /// The spans the instrument cannot see right now, and the last run's
    /// stop or heartbeat, kept in `blind.json` so a span left open by a
    /// quit or a crash is closed at the next start (`BlindLedger`).
    private var ledger = BlindLedger()
    private let ledgerFile: BlindLedgerFile
    /// Queue. The stored ledger has been read (or there was none). Until it
    /// is, nothing is saved: a fresh in-memory ledger must not replace a
    /// sealed one the key could not open.
    private var ledgerRead = false
    /// Queue. Since when the health key has been unavailable, while it is.
    private var pausedSince: Date?
    /// The health record's key ring. Everything the monitor keeps is sealed
    /// under it, and with it unavailable nothing is read or written.
    let ring: Vault.Ring
    /// Exact attribution (`KeyReportMatcher`): the keyboards' own reports,
    /// waiting for the presses they produced, and each reporting device's
    /// roster id and whether it is virtual, resolved once per device.
    private var matcher = KeyReportMatcher()
    private var exactOnQueue = false
    private var reporters: [UnsafeMutableRawPointer: (device: IOHIDDevice, id: String, virtual: Bool)] = [:]

    /// The raw records beneath every summary, and the era file, beside
    /// the directory the monitor is given — the real one in the app, a
    /// scratch one in a test — never at a global default.
    private let keys: KeyStore
    private let pointerStore: PointerStore
    private let roster = KeyboardRoster()
    private let pointers = PointerRoster()
    private let eras: EraTracker
    /// Where the keys sit on each keyboard, as declared. Two copies of
    /// one value: the main thread's, read by the era check, and the
    /// queue's, read by every press — so neither ever waits on the other.
    private var declaredFingers = FingerMap()
    private var fingerMap = FingerMap()
    /// The roster charges a press to a keyboard by built-in against
    /// external, which a test machine cannot arrange. This names the
    /// board every press came from instead. Queue-confined; tests only.
    private var forcedKeyboard: String?
    private let ownPID = Int64(ProcessInfo.processInfo.processIdentifier)

    init(directory: URL = Paths.data, vault: Vault) {
        ring = vault.ring(.health)
        // Resolved only when a day journal opens: with health off the
        // install-id file is never written.
        keys = KeyStore(directory: directory.appendingPathComponent(KeyStore.subdirectory, isDirectory: true),
                        installID: Install.id(in: directory), ring: ring)
        pointerStore = PointerStore(directory: directory.appendingPathComponent(PointerStore.subdirectory, isDirectory: true),
                                    installID: Install.id(in: directory), ring: ring)
        eras = EraTracker(file: directory.appendingPathComponent("era.json"), ring: ring)
        ledgerFile = BlindLedgerFile(url: directory.appendingPathComponent("blind.json"), ring: ring)
    }

    /// Seal what an earlier build left in the clear beneath the raw record:
    /// the day files, the era fingerprint and the span ledger. Off the main
    /// thread; resumable. The files are sealed whatever the health switch
    /// says, because sealing adds nothing to the record and only protects it.
    @discardableResult
    func migrateLegacy() -> RecordMigration {
        var total = keys.migrateLegacy() + pointerStore.migrateLegacy()
        total += eras.migrateLegacy()
        total += queue.sync { () -> RecordMigration in
            var outcome = RecordMigration()
            switch ledgerFile.file.migrate() {
            case .nothing: break
            case .sealed(let bytes):
                outcome.files += 1
                outcome.bytes += Int64(bytes)
            case .paused:
                outcome.paused = true
                outcome.remaining += 1
            case .failed(let why):
                outcome.remaining += 1
                outcome.failed.append("blind.json")
                Log.error("health: could not seal blind.json (\(why)) — the plaintext was kept")
            }
            return outcome
        }
        return total
    }

    /// The key came back (the keychain unlocked): settle what the pause held.
    /// Main thread.
    func resume() {
        queue.async { [self] in resumeLedgerLocked(now: Moment.now.date) }
    }

    // Main-thread state.
    private var enabled = false
    private var tap: CFMachPort?
    private var tapThread: Thread?
    private var flushTimer: Timer?
    private var pressureMonitor: Any?
    private var secureTimer: Timer?
    private var secureOn = false
    private var secureSeenOffAt: Date?
    private var sleepObservers: [NSObjectProtocol] = []
    /// Whether secure event input is on. Replaced by the tests.
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }
    /// Secure input has no notification and while it is on no key reaches
    /// the tap, so it is sampled: every two seconds, one call that reads a
    /// flag. A span runs from the last sample that saw it off to the first
    /// that sees it off again, so it covers the true span to within two
    /// seconds at each end, erring wide.
    static let secureInputInterval: TimeInterval = 2

    /// A click with its target's class resolved: the pid the element
    /// belongs to and its accessibility role. Nothing else about the
    /// target is ever read. The act is the reach that ended in it.
    private struct PendingClick {
        let at: Date
        let trip: Bool
        let pid: pid_t?
        let role: String?
        let act: PointerTracker.Click
    }

    private struct PendingRelease {
        let downAt: Date
        let release: PointerTracker.Release
    }

    private struct PendingReturn {
        let downAt: Date
        let seconds: Double
    }

    /// One wheel burst: opened by its first event, extended by each one
    /// inside the gap, closed by the drain once the gap has passed.
    private struct PendingScroll {
        let start: Date
        var last: Date
        var pid: pid_t?
        var precise: Bool
        var momentum: Bool
        let device: PointerStore.DeviceKind
        let index: Int
        /// The list `index` points into, as it stood when it was chosen.
        let roster: [String]
        /// Each event's deltas in points: the hand's own, and the momentum
        /// the system carried on after the fingers left.
        var hand = ReachMotion()
        var coasting = ReachMotion()

        mutating func add(_ r: MouseReport) {
            if r.momentum {
                coasting.add(dx: r.wheelX, dy: r.wheelY, at: r.at)
            } else {
                hand.add(dx: r.wheelX, dy: r.wheelY, at: r.at)
            }
        }
    }

    /// What a tap callback copies off the event before it returns.
    struct MouseReport {
        var type: CGEventType
        var at: Date
        var location: CGPoint
        var human: Bool
        var postingPID: Int64
        var button: Int
        var dx: Double
        var dy: Double
        var precise: Bool
        var momentum: Bool
        /// A wheel event's deltas in points, horizontal and vertical.
        var wheelX: Double
        var wheelY: Double
        /// The device's kind, read off the event: a touch surface marks
        /// its pointer events subtype 3 and gives its scrolls phases; a
        /// mouse does neither (measured 2026-09-28, trackpad then ProtoArc:
        /// 157 moves, 2 clicks subtype 3 against 651 moves, 6 clicks
        /// subtype 0; 823 phased scrolls against 177 unphased, both
        /// continuous — so continuity names no device, the phase does).
        var touch: Bool

        init(type: CGEventType, event: CGEvent, now: Date = Moment.now.date) {
            self.type = type
            at = EventTime.date(of: event) ?? now
            location = event.location
            postingPID = event.getIntegerValueField(.eventSourceUnixProcessID)
            human = Coach.isHumanOrigin(sourceStateID: event.getIntegerValueField(.eventSourceStateID),
                                        postingPID: postingPID)
            button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            dx = Double(event.getIntegerValueField(.mouseEventDeltaX))
            dy = Double(event.getIntegerValueField(.mouseEventDeltaY))
            precise = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
            if type == .scrollWheel {
                wheelX = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
                wheelY = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
            } else {
                wheelX = 0
                wheelY = 0
            }
            if type == .scrollWheel {
                touch = momentum || event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
            } else {
                touch = event.getIntegerValueField(.mouseEventSubtype) == 3
            }
        }
    }

    /// Where a click's target is asked for. Off every tap: the
    /// accessibility call blocks on the clicked app's event loop.
    private let lookup = DispatchQueue(label: "lodestar.health.lookup", qos: .utility)
    /// Where the era's system reads run, and the only place `eras` is
    /// touched after init. Its own queue: a read that hangs here must not
    /// hold up the role and pid lookups either.
    private let eraReads = DispatchQueue(label: "lodestar.health.era", qos: .utility)
    /// Main. A check still out on `eraReads`; the next one is skipped, not
    /// queued behind it, so a hung read costs one check and not a backlog.
    private var eraInFlight = false
    /// The system's input settings. Replaced by the tests, to hang.
    var readSettings: () -> InputSettings = Environment.inputSettings
    private let systemWide = AX.systemWide()

    // MARK: - Switch

    /// Config's word: `observations.health`, joined with the master
    /// switch by the caller. Main thread.
    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            if listensToTheMouse {
                startMouseTap()
                startPressureMonitor()
            }
            startFlushTimer()
            startSeeing()
            reconcileExact()
            checkEra()
        } else {
            stopMouseTap()
            stopPressureMonitor()
            flushTimer?.invalidate()
            flushTimer = nil
            stopSeeing(.healthOff)
            reconcileExact()
            flush()
        }
    }

    /// The health record was cleared under a running instance: whatever
    /// is buffered belongs to the history that is gone.
    func forgetBuffered() {
        keys.discardBuffered()
        pointerStore.discardBuffered()
        // The journals held open belong to the record that is gone.
        keys.close()
        pointerStore.close()
    }

    /// Config's `health.keyboards`, at boot and on every reload. Main
    /// thread. A changed map is a new era: what the finger column means
    /// moved, and the ring should say when.
    func setFingerMap(_ map: FingerMap) {
        guard map != declaredFingers else { return }
        declaredFingers = map
        queue.async { [self] in fingerMap = map }
        if enabled { checkEra() }
    }

    /// The keyboards attached right now, for the Keyboards page. Asked
    /// fresh rather than from the tap path's half-minute cache, because
    /// this one is read by a person looking for the board in their hands.
    /// Main thread; enumeration only, nothing is opened.
    func attachedKeyboards() -> [DeviceRoster.Device] { roster.refresh() }

    /// Name the keyboard every press is charged to, for a test that has
    /// no way to attach one. Nil returns to the roster's word.
    func forceKeyboardForTesting(_ id: String?) {
        queue.async { [self] in forcedKeyboard = id }
    }

    /// Shutdown, and the switch going off: everything in flight lands
    /// before this returns. Main thread. The queue is asked once,
    /// synchronously; nothing on it ever waits on main, so this cannot
    /// deadlock either.
    func flush() {
        var events: [ObservationEvent] = []
        var windows: [WindowStats] = []
        queue.sync {
            events.append(contentsOf: drainPendingLocked(all: true))
            if let final = pulse.flush() { events.append(dressedLocked(final)) }
            events.append(contentsOf: clickPulse.flush())
            if let closed = window.close() { windows.append(dressedLocked(closed)) }
            keys.flushSync()
            pointerStore.flushSync()
        }
        for event in events { deliver(event) }
        for stats in windows { deliverWindow(stats) }
    }

    // MARK: - The key side (entry points on main, work on the queue)

    /// A hardware keystroke, from the main tap. An autorepeat keydown
    /// counts as the hand being present and nothing more.
    func noteKey(backspace: Bool, autorepeat: Bool = false, at now: Date = Moment.now.date) {
        guard enabled else { return }
        queue.async { [self] in
            if !autorepeat {
                lastKeyAt = now
                if let seconds = tracker.keyed(at: now), let down = lastDownAt {
                    pendingReturns.append(PendingReturn(downAt: down, seconds: seconds))
                }
            }
            if let flushed = pulse.key(at: now, backspace: backspace, autorepeat: autorepeat) {
                emitPulse(flushed)
            }
        }
    }

    /// A hardware press, complete: the raw store keeps it, the window
    /// describes it. The shell adds which keyboard, by the press's own
    /// keyboard type and then the lid, before either sees it.
    ///
    /// `match` is the press's keycode and keydown stamp, for exact
    /// attribution only: compared against the keyboards' reports in memory
    /// and dropped, never stored.
    func notePress(_ press: KeyPress, match: (keycode: Int64, stamp: Double?)? = nil) {
        guard enabled else { return }
        queue.async { [self] in
            var press = press
            let lid = lidClosedLocked(now: press.down)
            press.lid = lid ?? false
            // One read: the index and the list it points into must agree.
            let devices = roster.current(now: press.down)
            // The keyboard whose own report produced the press, when one
            // physical keyboard did; otherwise the roster's attribution,
            // which writes zero when it cannot tell either. Never a guess.
            let exact = exactOnQueue ? match.map { matcher.match(keycode: $0.keycode, stamp: $0.stamp) } : nil
            press.keyboard = DeviceRoster.charge(devices, exact: exact, lidClosed: lid,
                                                 keyboardType: press.keyboardType)
            // The finger the tap named is the convention's; the board
            // this press came from may put the key under another digit.
            let ids = devices.map(\.id)
            let attributed = press.keyboard > 0 && press.keyboard <= ids.count ? ids[press.keyboard - 1] : nil
            if let id = forcedKeyboard ?? attributed {
                press = fingerMap.apply(to: press, keyboard: id)
            }
            keys.append(press, roster: ids)
            if let closed = window.add(press) { emitWindow(closed) }
            if window.count == 1 { sampleRole() }
        }
    }

    /// A press released, and how long it was held.
    func noteHold(_ seconds: Double, at now: Date = Moment.now.date) {
        guard enabled else { return }
        queue.async { [self] in
            if let flushed = pulse.hold(seconds, at: now) { emitPulse(flushed) }
        }
    }

    /// How late the tap ran after the event's stamp.
    func noteJitter(_ seconds: Double, at now: Date = Moment.now.date) {
        guard enabled else { return }
        queue.async { [self] in
            if let flushed = pulse.jitter(seconds, at: now) { emitPulse(flushed) }
        }
    }

    func noteTapReset(at now: Date = Moment.now.date) {
        guard enabled else { return }
        queue.async { [self] in
            if let flushed = pulse.tapReset(at: now) { emitPulse(flushed) }
        }
    }

    // MARK: - Blindness (entry points on main, work on the queue)

    /// Main. Seeing begins: whatever the last run or the switch left behind
    /// is written down (`BlindLedger.start`), then secure input is sampled
    /// and sleep is listened for.
    private func startSeeing() {
        let now = Moment.now.date
        queue.async { [self] in beginSeeingLocked(at: now) }
        secureOn = false
        secureSeenOffAt = nil
        sampleSecureInput()
        let timer = Timer(timeInterval: Self.secureInputInterval, repeats: true) { [weak self] _ in
            self?.sampleSecureInput()
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        secureTimer = timer
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.noteBlindBegan(.asleep)
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.noteBlindEnded(.asleep)
            },
        ]
    }

    /// Queue. The stored ledger is read and whatever it left open is
    /// closed. With the key unavailable it cannot be read: a span of
    /// `keyUnavailable` begins in memory (to be written when the key comes
    /// back, by `resumeLedgerLocked`), and nothing is saved.
    private func beginSeeingLocked(at now: Date) {
        switch ledgerFile.load() {
        case .ledger(var stored):
            ledgerRead = true
            pausedSince = nil
            let events = stored.start(at: now)
            ledger = stored
            for event in events { recordBlindLocked(event) }
            saveLedgerLocked()
        case .unavailable:
            ledgerRead = false
            pausedSince = now
            ledger = BlindLedger()
            _ = ledger.begin(.keyUnavailable, at: now)
            pulse.blindBegan()
        }
    }

    /// Queue. If the key can now be asked for: the stored ledger is read, the
    /// run it belonged to is closed at the moment this one began, spans that
    /// began meanwhile are carried over, and the span the pause made is
    /// written, so the record says why it has a gap.
    ///
    /// Not once seeing has stopped (health switched off, the app quitting):
    /// the stored ledger, read now, would be saved running, and the time
    /// away would read later as a crash. It stays as it is on disk, and the
    /// next start reads it and closes it.
    private func resumeLedgerLocked(now: Date) {
        guard !ledgerRead, let since = pausedSince, ledger.stopped == nil else { return }
        guard case .ledger(var stored) = ledgerFile.load() else { return }
        let waiting = ledger
        var events = stored.start(at: since)
        for (raw, span) in waiting.open.sorted(by: { $0.key < $1.key }) {
            guard let kind = BlindKind(rawValue: raw), kind != .keyUnavailable else { continue }
            stored.begin(kind, at: span.start, startBound: span.startBound, resolution: span.resolution)
        }
        if let span = ledger.end(.keyUnavailable, at: now) { events.append(span) }
        ledger = stored
        ledgerRead = true
        pausedSince = nil
        for event in events { recordBlindLocked(event) }
        saveLedgerLocked()
    }

    /// Main. Seeing stops, for a quit or the switch: the moment is noted
    /// at once, on disk, and what it closes is written at the next start.
    func stopSeeing(_ why: BlindKind) {
        secureTimer?.invalidate()
        secureTimer = nil
        for observer in sleepObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        sleepObservers = []
        let now = Moment.now.date
        queue.sync {
            ledger.stop(why, at: now)
            saveLedgerLocked()
        }
    }

    /// Main. The app is quitting: the time away begins now. With health
    /// off the switch's own stop stands, so a quit never rewrites it.
    func quitting() {
        guard enabled else { return }
        stopSeeing(.notRunning)
    }

    /// Main. One sample of secure input; the harness calls it directly.
    func sampleSecureInput(now: Date = Moment.now.date) {
        let on = secureInput()
        if on, !secureOn {
            noteBlindBegan(.secureInput, at: secureSeenOffAt ?? now, resolution: Self.secureInputInterval)
        } else if !on, secureOn {
            noteBlindEnded(.secureInput, at: now)
        }
        secureOn = on
        if !on { secureSeenOffAt = now }
    }

    /// A span begins and is open until `noteBlindEnded`.
    func noteBlindBegan(_ kind: BlindKind, at start: Date = Moment.now.date, startBound: Bool = false,
                        resolution: Double? = nil) {
        guard enabled else { return }
        queue.async { [self] in
            guard ledger.begin(kind, at: start, startBound: startBound, resolution: resolution) else { return }
            pulse.blindBegan()
            if let closed = window.close() { emitWindow(closed) }
            saveLedgerLocked()
        }
    }

    func noteBlindEnded(_ kind: BlindKind, at end: Date = Moment.now.date) {
        guard enabled else { return }
        queue.async { [self] in
            guard let event = ledger.end(kind, at: end) else { return }
            recordBlindLocked(event)
            saveLedgerLocked()
        }
    }

    /// A span learned of after it ended: the tap was off and is on again.
    func noteBlind(_ kind: BlindKind, from start: Date, to end: Date, startBound: Bool = false) {
        guard enabled else { return }
        queue.async { [self] in
            recordBlindLocked(BlindSpan.event(kind, from: start, to: end, startBound: startBound))
        }
    }

    /// Queue. The pulse and the window learn the span, and it is sent.
    private func recordBlindLocked(_ event: ObservationEvent) {
        guard let span = event.blind else { return }
        if let closed = window.close() { emitWindow(closed) }
        if let flushed = pulse.blindEnded(from: event.t, to: span.end) { emitPulse(flushed) }
        deliverAsync(event)
    }

    /// Queue.
    private func saveLedgerLocked() {
        guard ledgerRead else { return }
        ledgerFile.save(ledger)
    }

    /// Tests: the ledger as the queue holds it.
    func ledgerForTesting() -> BlindLedger { queue.sync { ledger } }

    // MARK: - Exact keyboards (entry point on the listener's thread, work on the queue)

    /// Input Monitoring was asked for this launch: macOS shows its prompt
    /// only while the question is unanswered, and Lodestar asks once.
    private var askedToListen = false
    private lazy var listener = KeyboardListener { [weak self] usage, stamp, device in
        // The listener's thread: hand the four fields on and return.
        self?.queue.async { self?.reportLocked(usage: usage, stamp: stamp, device: device) }
    }
    /// Main. Whether presses are being matched to reports right now: health
    /// is on, Input Monitoring is granted, and the manager opened. The era
    /// says so. There is no switch for it: when health watches the keys,
    /// each press is charged to the keyboard that sent it wherever macOS
    /// allows, and to the roster's best answer where it does not.
    private(set) var exactActive = false
    /// Whether Input Monitoring is granted: a question to the privacy
    /// service, asked off the main thread (`reconcileExact`). Replaced by the
    /// tests, and never asked from a test run.
    var canListen: () -> Bool = TestRun.active ? { false } : { Permissions.canListenToKeyboards }
    /// Main. Input Monitoring as it was last read, off the main thread; nil
    /// before the first read. Settings shows this rather than asking.
    private(set) var listenGranted: Bool?
    /// Where the permission is asked: the privacy service can be slow to
    /// answer, and the main thread never waits on it.
    private let permissionReads = DispatchQueue(label: "lodestar.health.permission", qos: .utility)
    /// Asks macOS for Input Monitoring. Replaced by the tests, and never
    /// asked from a test run: a monitor that turns health on under the
    /// suite must not put the system's prompt on the desk or the runner.
    var requestListening: () -> Void = TestRun.active ? {} : { Permissions.requestKeyboardListening() }

    /// Main. Start or stop the listener to match the switch and the
    /// permission; run again each minute, so a grant made while Lodestar
    /// runs takes effect without a relaunch. The permission is read off the
    /// main thread and the answer applied back on it (`applyExact`). Health
    /// turned off stops the listener at once.
    private func reconcileExact() {
        if !enabled { applyExact(granted: nil) }
        let canListen = canListen
        permissionReads.async { [weak self] in
            let granted = canListen()
            DispatchQueue.main.async { self?.applyExact(granted: granted) }
        }
    }

    /// Tests: every permission read sent out has been answered, and the
    /// answer applied on main.
    func drainPermissionForTesting() {
        permissionReads.sync {}
    }

    /// Main. The first time health is on without the permission, macOS is
    /// asked, once a launch (off the main thread too); until it is granted
    /// nothing is opened and attribution is the roster's.
    private func applyExact(granted reading: Bool?) {
        if let reading { listenGranted = reading }
        let granted = reading ?? listenGranted ?? false
        if reading != nil, enabled, !askedToListen, !granted {
            askedToListen = true
            let request = requestListening
            permissionReads.async { request() }
        }
        let was = exactActive
        let want = enabled && granted
        defer { if enabled, was != exactActive { checkEra() } }
        if want, !exactActive {
            exactActive = listener.start()
        } else if !want, exactActive {
            listener.stop()
            exactActive = false
        }
        let active = exactActive
        queue.async { [self] in
            if exactOnQueue != active { matcher = KeyReportMatcher() }
            exactOnQueue = active
        }
    }

    /// Queue. A keyboard's keydown report, waiting for its press.
    private func reportLocked(usage: UInt32, stamp: Double, device: IOHIDDevice) {
        guard exactOnQueue else { return }
        let key = Unmanaged.passUnretained(device).toOpaque()
        if reporters[key] == nil {
            let described = DeviceRoster.describe(device)
            reporters[key] = (device, described.id, DeviceRoster.isVirtual(device))
        }
        guard let reporter = reporters[key] else { return }
        matcher.report(usage: usage, device: reporter.id, virtual: reporter.virtual, stamp: stamp)
    }

    /// Tests: a keyboard report, as the listener would hand it on, by
    /// roster id.
    func reportForTesting(usage: UInt32, stamp: Double, device: String, virtual: Bool = false) {
        queue.async { [self] in
            matcher.report(usage: usage, device: device, virtual: virtual, stamp: stamp)
        }
    }

    /// Tests: the matcher on, as a granted permission would turn it.
    func activateExactForTesting() {
        queue.sync { exactOnQueue = true }
        exactActive = true
    }

    // MARK: - The mouse side (entry point on the tap thread, work on the queue)

    /// Tap thread. Copies the fields and returns; nothing here can block.
    /// Internal so the harness can drive it.
    func sawMouse(type: CGEventType, event: CGEvent) {
        let report = MouseReport(type: type, event: event)
        queue.async { [self] in process(report) }
    }

    /// The harness's door: the same report a tap would have made.
    func saw(_ report: MouseReport) {
        queue.async { [self] in process(report) }
    }

    /// Wait for everything queued so far — tests only.
    func drainForTesting() {
        queue.sync {}
    }

    private static let downTypes: Set<CGEventType> = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    /// Queue.
    private func process(_ r: MouseReport) {
        guard r.human else {
            // Not the hand's. A posted press is still counted — as the
            // tool's, apart from the hand's — and written down with who
            // posted it, so the pointer load can be read either way.
            guard Self.downTypes.contains(r.type) else { return }
            pendingPosted.append(r.at)
            pointerStore.append(.click(at: r.at, button: r.button,
                                       source: r.postingPID == ownPID ? .lodestar : .posted,
                                       device: .unknown, index: 0, stage: 0, pressure: 0),
                                roster: pointers.ids)
            return
        }
        switch r.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            // The event's own movement fields. Whether the system's
            // acceleration is already in them has not been measured.
            tracker.moved(to: r.location, dx: r.dx, dy: r.dy, at: r.at)
            writeEndedRunsLocked()
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let release = tracker.up(at: r.location, at: r.at)
            writeEndedRunsLocked()
            if let release, let down = lastDownAt {
                pendingReleases.append(PendingRelease(downAt: down, release: release))
                pointerStore.append(.release(at: r.at, button: lastDownButton, press: release.press),
                                    roster: pointers.ids)
            }
        case .scrollWheel:
            lastMouseAt = r.at
            // Coalesced here: hundreds of wheel events per flick, one
            // burst is all the pulse counts; its length is what it times.
            if let open = pendingScrolls.last,
               r.at.timeIntervalSince(open.last) <= HealthPulse.scrollBurstGap {
                let index = pendingScrolls.count - 1
                pendingScrolls[index].last = r.at
                pendingScrolls[index].precise = pendingScrolls[index].precise || r.precise
                pendingScrolls[index].momentum = pendingScrolls[index].momentum || r.momentum
                pendingScrolls[index].add(r)
            } else {
                let on = deviceLocked(touch: r.touch, pressureAt: nil, now: r.at)
                var burst = PendingScroll(start: r.at, last: r.at, pid: nil,
                                          precise: r.precise, momentum: r.momentum,
                                          device: on.kind, index: on.index, roster: on.roster)
                burst.add(r)
                pendingScrolls.append(burst)
                let start = r.at
                let location = r.location
                lookup.async { [weak self] in
                    guard let self else { return }
                    let pid = self.pid(at: location)
                    self.queue.async {
                        if let index = self.pendingScrolls.firstIndex(where: { $0.start == start }) {
                            self.pendingScrolls[index].pid = pid
                        }
                    }
                }
            }
        default:
            let trip: Bool
            if let key = lastKeyAt { trip = key > (lastMouseAt ?? .distantPast) } else { trip = false }
            lastMouseAt = r.at
            lastDownAt = r.at
            lastDownButton = r.button
            let act = tracker.down(at: r.location, at: r.at)
            // Stale motion the press could not claim lands before it.
            writeEndedRunsLocked()
            roads?.clicked(at: r.at)
            // The raw record: the reach that ended here, then the press.
            if let motion = act.motion, let start = motion.origin, motion.count > 0 {
                pointerStore.append(.reach(start: start, screen: Environment.screenIndex(of: r.location),
                                           samples: motion.samples, end: r.at),
                                    roster: pointers.ids)
            }
            let pressure = lastPressure
            let on = deviceLocked(touch: r.touch, pressureAt: pressure?.at, now: r.at)
            let staged = pressure.map { r.at.timeIntervalSince($0.at) <= 0.5 } ?? false
            pointerStore.append(.click(at: r.at, button: r.button, source: .human,
                                       device: on.kind, index: on.index,
                                       stage: staged ? (pressure?.stage ?? 0) : 0,
                                       pressure: staged ? (pressure?.pressure ?? 0) : 0),
                                roster: on.roster)
            let location = r.location
            let at = r.at
            lookup.async { [weak self] in
                guard let self else { return }
                var element: AXUIElement?
                var pid: pid_t = 0
                var role: String?
                if AXUIElementCopyElementAtPosition(self.systemWide, Float(location.x),
                                                    Float(location.y), &element) == .success,
                   let element {
                    if AXUIElementGetPid(element, &pid) != .success { pid = 0 }
                    role = AX.string(element, kAXRoleAttribute)
                }
                self.queue.async {
                    self.pendingClicks.append(PendingClick(at: at, trip: trip,
                                                           pid: pid > 0 ? pid : nil, role: role,
                                                           act: act))
                }
            }
        }
    }

    /// Queue. The pointing device an act was on, and which roster entry.
    private func deviceLocked(touch: Bool, pressureAt: Date?, now: Date)
        -> (kind: PointerStore.DeviceKind, index: Int, roster: [String]) {
        // One read: the index and the list it points into must agree.
        let devices = pointers.current(now: now)
        let pressed = pressureAt.map { now.timeIntervalSince($0) <= 0.5 } ?? false
        let on = Self.pointerDevice(touch: touch || pressed, devices: devices)
        return (on.kind, on.index, devices.map(\.id))
    }

    /// The kind the event names, and the one device of that kind charged
    /// with it — or no index when two of the kind could have made it, or
    /// none is listed. It used to be guessed from what was attached: with
    /// a mouse and the trackpad both there, every reach was the mouse's,
    /// and every continuous scroll the trackpad's — the ProtoArc's too.
    static func pointerDevice(touch: Bool, devices: [DeviceRoster.Device])
        -> (kind: PointerStore.DeviceKind, index: Int) {
        let kind: PointerStore.DeviceKind = touch ? .trackpad : .mouse
        let candidates = devices.enumerated().filter { isTrackpad($0.element) == touch }
        return (kind, candidates.count == 1 ? candidates[0].offset + 1 : 0)
    }

    /// A touch surface on the list: the built-in one, or a Magic Trackpad.
    static func isTrackpad(_ device: DeviceRoster.Device) -> Bool {
        device.builtIn || device.name.localizedCaseInsensitiveContains("trackpad")
    }

    /// Queue. The lid, cached for half a minute.
    private func lidClosedLocked(now: Date) -> Bool? {
        if now.timeIntervalSince(lidAt) < DeviceRoster.cacheSeconds { return lidCached }
        lidCached = Lid.isClosed()
        lidAt = now
        return lidCached
    }

    /// Queue. Ferry the pending mouse acts into the pulses; a click
    /// younger than the return ceiling stays pending so the key that
    /// follows it can still join; a wheel burst stays open until its gap
    /// has passed. Returns the events to deliver.
    private func drainPendingLocked(all: Bool = false, now: Date = Moment.now.date) -> [ObservationEvent] {
        var out: [ObservationEvent] = []
        let holdClicks = all ? Date.distantFuture : now.addingTimeInterval(-PointerTracker.returnCeiling)
        let clicks = pendingClicks.filter { $0.at < holdClicks }
        pendingClicks.removeAll { $0.at < holdClicks }
        let releases = pendingReleases.filter { $0.downAt < holdClicks }
        pendingReleases.removeAll { $0.downAt < holdClicks }
        let returns = pendingReturns.filter { $0.downAt < holdClicks }
        pendingReturns.removeAll { $0.downAt < holdClicks }
        let posted = pendingPosted
        pendingPosted.removeAll()
        let scrollClose = all ? Date.distantFuture : now.addingTimeInterval(-HealthPulse.scrollBurstGap)
        let scrolls = pendingScrolls.filter { $0.last < scrollClose }
        pendingScrolls.removeAll { $0.last < scrollClose }
        let releaseByStamp = Dictionary(releases.map { ($0.downAt, $0.release) }, uniquingKeysWith: { a, _ in a })
        let returnByStamp = Dictionary(returns.map { ($0.downAt, $0.seconds) }, uniquingKeysWith: { a, _ in a })
        for at in posted {
            if let flushed = pulse.postedClick(at: at) { out.append(dressedLocked(flushed)) }
        }
        for click in clicks {
            if let flushed = pulse.click(at: click.at) { out.append(dressedLocked(flushed)) }
            let app = Self.appName(click.pid)
            out.append(contentsOf: clickPulse.click(app: app, category: Self.appCategory(click.pid),
                                                    role: click.role, trip: click.trip,
                                                    act: click.act, at: click.at))
            if let release = releaseByStamp[click.at] {
                out.append(contentsOf: clickPulse.released(app: app, release, at: click.at))
            }
            if let seconds = returnByStamp[click.at] {
                out.append(contentsOf: clickPulse.returned(app: app, seconds: seconds, at: click.at))
            }
        }
        for burst in scrolls {
            if let flushed = pulse.scroll(from: burst.start, to: burst.last,
                                          precise: burst.precise, momentum: burst.momentum) {
                out.append(dressedLocked(flushed))
            }
            out.append(contentsOf: clickPulse.scroll(app: Self.appName(burst.pid),
                                                     category: Self.appCategory(burst.pid),
                                                     seconds: burst.last.timeIntervalSince(burst.start),
                                                     at: burst.start))
            pointerStore.append(.scroll(start: burst.start,
                                        seconds: burst.last.timeIntervalSince(burst.start),
                                        precise: burst.precise, momentum: burst.momentum,
                                        device: burst.device, index: burst.index),
                                roster: burst.roster)
            for (run, momentum) in [(burst.hand, false), (burst.coasting, true)] {
                guard let start = run.origin, run.count > 0 else { continue }
                pointerStore.append(.wheel(start: start, samples: run.samples,
                                           end: start.addingTimeInterval(run.t.last ?? 0),
                                           precise: burst.precise, momentum: momentum,
                                           device: burst.device, index: burst.index),
                                    roster: burst.roster)
            }
        }
        tracker.closeRested(now: now, all: all)
        writeEndedRunsLocked()
        return out
    }

    /// Queue. The motion the tracker closed without a press (it rested,
    /// or a button was held through it), into the raw record.
    private func writeEndedRunsLocked() {
        for run in tracker.takeEnded() {
            guard let start = run.motion.origin else { continue }
            pointerStore.append(.motion(start: start, screen: Environment.screenIndex(of: run.last),
                                        samples: run.motion.samples,
                                        end: start.addingTimeInterval(run.motion.t.last ?? 0), held: run.held),
                                roster: pointers.ids)
        }
    }

    // MARK: - Leaving the queue

    /// Queue. A pulse closed: it leaves wearing the devices that were
    /// attached and whether the lid was down.
    private func dressedLocked(_ event: ObservationEvent) -> ObservationEvent {
        var event = event
        event.keyboards = roster.ids
        event.pointers = pointers.ids
        event.lid = lidClosedLocked(now: event.t)
        return event
    }

    private func emitPulse(_ event: ObservationEvent) {
        deliverAsync(dressedLocked(event))
    }

    private func emitWindow(_ stats: WindowStats) {
        let stats = dressedLocked(stats)
        DispatchQueue.main.async { [weak self] in self?.deliverWindow(stats) }
    }

    /// Queue. A window closed: it leaves with the lid, the role sampled
    /// when it opened, and the devices attached — on every path out,
    /// shutdown's included, or the last window before a quit carries none.
    private func dressedLocked(_ stats: WindowStats) -> WindowStats {
        var stats = stats
        stats.lid = lidClosedLocked(now: stats.start)
        stats.role = sampledRole
        sampledRole = nil
        stats.keyboards = roster.ids
        stats.pointers = pointers.ids
        return stats
    }

    private func deliverAsync(_ event: ObservationEvent) {
        DispatchQueue.main.async { [weak self] in self?.deliver(event) }
    }

    /// Main. The store lives here.
    private func deliver(_ event: ObservationEvent) {
        switch event.kind {
        case .pulse: observations?.healthPulse(event)
        case .clicks: observations?.clickPulse(event)
        case .window: observations?.healthWindow(event)
        case .blind: observations?.blind(event)
        default: break
        }
    }

    /// Main. A window closed: the shell adds what only main can know —
    /// the app in front, the screens, the layout — and the store keeps
    /// it. The presses are already in the raw store; only their
    /// description travels.
    private func deliverWindow(_ stats: WindowStats) {
        var stats = stats
        let context = context?()
        stats.app = context?.app
        stats.category = context?.category?.kind
        stats.declaredCategory = context?.category?.declared
        stats.dictation = context?.dictation
        stats.power = Self.powerSource()
        stats.screens = NSScreen.screens.count
        stats.displays = Environment.displays()
        stats.layout = Environment.layoutID()
        stats.tz = TimeZone.device.secondsFromGMT(for: stats.start)
        var event = ObservationEvent(t: stats.start, kind: .window)
        event.window = stats
        observations?.healthWindow(event)
    }

    /// Main. The instrument's own state, written down when it differs
    /// from the last time it was: at enable and once a minute.
    ///
    /// Only the layout (Text Input Sources) and the screens (AppKit) are
    /// read here, because they belong to the main thread. The rest waits
    /// on other processes — preferences on cfprefsd, the devices and the
    /// lid on the IO registry — and a minute after launch, with Bluetooth
    /// just restarted, a preferences read on main never came back: the
    /// watchdog ended the app (0.39.1, 2026-09-28 08:30:51). Those reads
    /// run on `eraReads`; the event comes back to main to be recorded.
    private func checkEra() {
        guard !eraInFlight else { return }
        eraInFlight = true
        let layout = Environment.layoutID()
        let displays = Environment.displays()
        let fingerprint = declaredFingers.fingerprint
        let readSettings = readSettings
        let exact = exactActive
        // What the read needs, taken now, so the read does not hold the
        // monitor: the reads can take a while (preferences, the lid), and a
        // monitor let go meanwhile (a stage that ended) stays gone, its event
        // dropped, where the read kept it and its store alive until it was
        // done.
        let roster = self.roster, pointers = self.pointers, eras = self.eras
        eraReads.async { [weak self] in
            guard self != nil else { return }
            let info = EraInfo(appVersion: Lodestar.version, keySchema: Int(KeyStore.version),
                               pointerSchema: Int(PointerStore.version), layout: layout,
                               keyboards: roster.ids, pointers: pointers.ids,
                               displays: displays, settings: readSettings(),
                               lid: Lid.isClosed(), fingerMap: fingerprint,
                               reportIntervals: roster.reportIntervals,
                               exactKeyboards: exact ? true : nil)
            let event = eras.check(info)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.eraInFlight = false
                guard let event else { return }
                Log.info("health: era", ["reason": event.era?.reason ?? "?", "version": info.appVersion])
                self.observations?.era(event)
            }
        }
    }

    /// Tests: every era read sent out has finished; its event is then on
    /// its way back to main.
    func drainErasForTesting() {
        eraReads.sync {}
    }

    /// The focused element's role class, asked with a short leash on the
    /// lookup queue. A role, never a title or a value.
    private func sampleRole() {
        lookup.async { [weak self] in
            let system = AX.systemWide()
            var focused: CFTypeRef?
            guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
                  let element = focused else { return }
            let axElement = element as! AXUIElement
            AXUIElementSetMessagingTimeout(axElement, 0.1)
            var role: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axElement, kAXRoleAttribute as CFString, &role) == .success,
                  let name = role as? String else { return }
            guard let self else { return }
            self.queue.async { self.sampledRole = name }
        }
    }

    /// Mains, battery or a UPS: a laptop on the couch is a different
    /// posture, and often a different keyboard, from the desk.
    private static func powerSource() -> String? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() as String? else { return nil }
        switch type {
        case kIOPMACPowerKey: return "ac"
        case kIOPMBatteryPowerKey: return "battery"
        case kIOPMUPSPowerKey: return "ups"
        default: return type.lowercased()
        }
    }

    private static func appName(_ pid: pid_t?) -> String {
        pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "unknown"
    }

    private static func appCategory(_ pid: pid_t?) -> AppCategory? {
        pid.flatMap { NSRunningApplication(processIdentifier: $0) }.map(AppCategories.of)
    }

    /// Lookup queue. The app under a point, and nothing else about it.
    private func pid(at location: CGPoint) -> pid_t? {
        var element: AXUIElement?
        var pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(systemWide, Float(location.x),
                                               Float(location.y), &element) == .success,
              let element, AXUIElementGetPid(element, &pid) == .success, pid > 0
        else { return nil }
        return pid
    }

    // MARK: - Timers and taps (main)

    private func startFlushTimer() {
        flushTimer?.invalidate()
        // A minute's cadence: pulses close on their own quarter-hour; this
        // ferries the mouse side over, closes idle windows, and is the
        // self-heal for a mouse tap the first boot could not create.
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.tick()
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        flushTimer = timer
    }

    /// Main. One minute's housekeeping; the harness calls it directly.
    func tick(now: Date = Moment.now.date) {
        queue.async { [self] in
            let events = drainPendingLocked(now: now)
            for event in events { deliverAsync(event) }
            if let closed = window.closeIfStale(now: now) { emitWindow(closed) }
            keys.flush()
            pointerStore.flush()
            resumeLedgerLocked(now: now)
            ledger.heartbeat(at: now)
            saveLedgerLocked()
            minutes += 1
            // Once an hour, how the exact matches went: counts by outcome,
            // never a key, so the field can say whether it works here.
            if exactOnQueue, minutes % 60 == 0, !matcher.outcomes.isEmpty {
                Log.info("health: keyboard matches \(matcher.outcomes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
                matcher.resetOutcomes()
            }
        }
        reconcileExact()
        checkEra()
        if enabled, listensToTheMouse, tap == nil, Permissions.isTrusted {
            tapThread = nil
            startMouseTap()
        }
    }

    private func startMouseTap() {
        guard tapThread == nil else { return }
        let thread = Thread { [weak self] in
            guard let self else { return }
            let mask = (1 << CGEventType.leftMouseDown.rawValue)
                | (1 << CGEventType.rightMouseDown.rawValue)
                | (1 << CGEventType.otherMouseDown.rawValue)
                | (1 << CGEventType.leftMouseUp.rawValue)
                | (1 << CGEventType.rightMouseUp.rawValue)
                | (1 << CGEventType.otherMouseUp.rawValue)
                | (1 << CGEventType.mouseMoved.rawValue)
                | (1 << CGEventType.leftMouseDragged.rawValue)
                | (1 << CGEventType.rightMouseDragged.rawValue)
                | (1 << CGEventType.otherMouseDragged.rawValue)
                | (1 << CGEventType.scrollWheel.rawValue)
            let callback: CGEventTapCallBack = { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<HealthMonitor>.fromOpaque(refcon).takeUnretainedValue()
                monitor.sawMouse(type: type, event: event)
                return Unmanaged.passUnretained(event)
            }
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: CGEventMask(mask),
                callback: callback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ) else {
                Log.error("health: could not create the mouse tap")
                return
            }
            self.tap = tap
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        thread.name = "lodestar.health.tap"
        thread.qualityOfService = .utility
        thread.start()
        tapThread = thread
    }

    private func stopMouseTap() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
        tapThread = nil
    }

    /// Main. Whether a global monitor hears pressure events at all is
    /// not documented; the first one that arrives says so in the log.
    private func startPressureMonitor() {
        guard pressureMonitor == nil else { return }
        pressureMonitor = NSEvent.addGlobalMonitorForEvents(matching: .pressure) { [weak self] event in
            guard let self else { return }
            let sample = (Int(event.stage), Double(event.pressure),
                          event.cgEvent.flatMap(EventTime.date(of:)) ?? Moment.now.date)
            self.queue.async {
                self.lastPressure = sample
                self.pressureSamples += 1
                if self.pressureSamples == 1 { Log.info("health: force touch samples arriving") }
            }
        }
    }

    private func stopPressureMonitor() {
        if let pressureMonitor { NSEvent.removeMonitor(pressureMonitor) }
        pressureMonitor = nil
    }
}

/// Each running app's `AppCategory`, read once per bundle: the declared
/// category is in its Info.plist, which does not change while it runs.
/// Any thread.
enum AppCategories {
    private static let cache = NSCache<NSString, Box>()

    private final class Box {
        let category: AppCategory
        init(_ category: AppCategory) { self.category = category }
    }

    static func of(_ app: NSRunningApplication) -> AppCategory {
        let id = app.bundleIdentifier ?? ""
        if let known = cache.object(forKey: id as NSString) { return known.category }
        let declared = app.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String }
        let category = AppCategory.of(bundleID: app.bundleIdentifier, declared: declared)
        if !id.isEmpty { cache.setObject(Box(category), forKey: id as NSString) }
        return category
    }
}
