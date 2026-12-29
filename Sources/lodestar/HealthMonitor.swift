import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import IOKit.ps
import LodestarCore
import LodestarNavigator
import LodestarRecords
import LodestarShell
import LodestarWindows
import Stoic
import StoicTime

final class HealthMonitor {
    var observations: ObservationStore?

    struct WindowContext {
        var app: String?
        var category: AppCategory?
        var dictation: Bool
    }

    var context: (() -> WindowContext)?
    var roads: RoadTracker?
    var listensToTheMouse = true

    private let queue = DispatchQueue(label: "lodestar.health", qos: .utility)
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
    private var ledger = BlindLedger()
    private let ledgerFile: BlindLedgerFile
    private var ledgerRead = false
    private var pausedSince: Date?
    let ring: Vault.Ring
    private var matcher = KeyReportMatcher()
    private var exactOnQueue = false
    private var reporters: [UnsafeMutableRawPointer: (device: IOHIDDevice, id: String, virtual: Bool)] = [:]

    private let keys: KeyStore
    private let pointerStore: PointerStore
    private let roster = KeyboardRoster()
    private let pointers = PointerRoster()
    private let eras: EraTracker
    private var declaredFingers = FingerMap()
    private var fingerMap = FingerMap()
    private var forcedKeyboard: String?
    private let ownPID = Int64(ProcessInfo.processInfo.processIdentifier)

    init(directory: URL = Paths.data, vault: Vault) {
        ring = vault.ring(.health)
        keys = KeyStore(directory: directory.appendingPathComponent(KeyStore.subdirectory, isDirectory: true),
                        installID: Install.id(in: directory), ring: ring)
        pointerStore = PointerStore(directory: directory.appendingPathComponent(PointerStore.subdirectory, isDirectory: true),
                                    installID: Install.id(in: directory), ring: ring)
        eras = EraTracker(file: directory.appendingPathComponent(RecordFiles.eraFile), ring: ring)
        ledgerFile = BlindLedgerFile(url: directory.appendingPathComponent(RecordFiles.blindFile), ring: ring)
    }

    @discardableResult
    func migrateLegacy() -> RecordMigration {
        var total = keys.migrateLegacy() + pointerStore.migrateLegacy()
        total += eras.migrateLegacy()
        total += queue.sync { () -> RecordMigration in
            var outcome = RecordMigration()
            switch ledgerFile.file.migrate() {
            case .nothing: break
            case let .sealed(bytes):
                outcome.files += 1
                outcome.bytes += Int64(bytes)
            case .paused:
                outcome.paused = true
                outcome.remaining += 1
            case let .failed(why):
                outcome.remaining += 1
                outcome.failed.append(RecordFiles.blindFile)
                Log.error("health: could not seal blind.json (\(why)) — the plaintext was kept")
            }
            return outcome
        }
        return total
    }

    func resume() {
        queue.async { [self] in resumeLedgerLocked(now: Moment.now.date) }
    }

    private var enabled = false
    private let tapLock = NSLock()
    private var tap: CFMachPort?
    private var tapLoop: CFRunLoop?
    private var tapStopped = false
    private var tapThread: Thread?
    private var flushTimer: Timer?
    private var pressureMonitor: Any?
    private var secureTimer: Timer?
    private var secureOn = false
    private var secureSeenOffAt: Date?
    private var sleepObservers: [NSObjectProtocol] = []
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }
    static let secureInputInterval: TimeInterval = 2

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

    private struct PendingScroll {
        let start: Date
        var last: Date
        var pid: pid_t?
        var precise: Bool
        var momentum: Bool
        let device: PointerStore.DeviceKind
        let index: Int
        let roster: [String]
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
        var wheelX: Double
        var wheelY: Double
        var touch: Bool

        init(type: CGEventType, event: CGEvent, now: Date? = nil) {
            self.type = type
            at = EventTime.date(of: event) ?? now ?? Moment.now.date
            location = event.location
            postingPID = event.getIntegerValueField(.eventSourceUnixProcessID)
            human = Coach.isHumanOrigin(sourceStateID: event.getIntegerValueField(.eventSourceStateID),
                                        postingPID: postingPID)
            switch type {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                button = 0
                dx = Double(event.getIntegerValueField(.mouseEventDeltaX))
                dy = Double(event.getIntegerValueField(.mouseEventDeltaY))
                precise = false
                momentum = false
                wheelX = 0
                wheelY = 0
                touch = event.getIntegerValueField(.mouseEventSubtype) == 3
            case .scrollWheel:
                button = 0
                dx = 0
                dy = 0
                precise = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
                momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
                wheelX = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
                wheelY = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
                touch = momentum || event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
            default:
                button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
                dx = 0
                dy = 0
                precise = false
                momentum = false
                wheelX = 0
                wheelY = 0
                touch = event.getIntegerValueField(.mouseEventSubtype) == 3
            }
        }
    }

    private let lookup = DispatchQueue(label: "lodestar.health.lookup", qos: .utility)
    private let eraReads = DispatchQueue(label: "lodestar.health.era", qos: .utility)
    private var eraInFlight = false
    private var eraOwed = false
    var readSettings: () -> InputSettings = Environment.inputSettings

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            startMouseTapOnceTrusted()
            if listensToTheMouse {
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

    func startOver() {
        forgetCounts()
        eraOwed = eraInFlight
        if !eraOwed {
            startEraOver()
        }
    }

    private func forgetCounts() {
        queue.sync {
            pulse = HealthPulse()
            clickPulse = ClickPulse()
            window = HoldWindow()
            tracker = PointerTracker()
            pendingClicks = []
            pendingPosted = []
            pendingReleases = []
            pendingReturns = []
            pendingScrolls = []
            lastKeyAt = nil
            lastMouseAt = nil
            lastDownAt = nil
            lastPressure = nil
            sampledRole = nil
            pressureSamples = 0
            minutes = 0
        }
    }

    func forgetBuffered() {
        forgetCounts()
        keys.discardBuffered()
        pointerStore.discardBuffered()
        keys.close()
        pointerStore.close()
    }

    func setFingerMap(_ map: FingerMap) {
        guard map != declaredFingers else { return }
        declaredFingers = map
        queue.async { [self] in fingerMap = map }
        if enabled {
            checkEra()
        }
    }

    func attachedKeyboards() -> [DeviceRoster.Device] {
        roster.refresh()
    }

    func forceKeyboardForTesting(_ id: String?) {
        queue.async { [self] in forcedKeyboard = id }
    }

    func flush() {
        var events: [ObservationEvent] = []
        var windows: [WindowStats] = []
        queue.sync {
            events.append(contentsOf: drainPendingLocked(all: true))
            if let final = pulse.flush() {
                events.append(dressedLocked(final))
            }
            events.append(contentsOf: clickPulse.flush())
            if let closed = window.close() {
                windows.append(dressedLocked(closed))
            }
            keys.flushSync()
            pointerStore.flushSync()
        }
        for event in events {
            deliver(event)
        }
        for stats in windows {
            deliverWindow(stats)
        }
    }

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

    func notePress(_ press: KeyPress, match: (keycode: Int64, stamp: Double?)? = nil) {
        guard enabled else { return }
        queue.async { [self] in
            var press = press
            let lid = lidClosedLocked(now: press.down)
            press.lid = lid ?? false
            let devices = roster.current(now: press.down)
            let exact = exactOnQueue ? match.map { matcher.match(keycode: $0.keycode, stamp: $0.stamp) } : nil
            press.keyboard = DeviceRoster.charge(devices, exact: exact, lidClosed: lid,
                                                 keyboardType: press.keyboardType)
            let ids = devices.map(\.id)
            let attributed = press.keyboard > 0 && press.keyboard <= ids.count ? ids[press.keyboard - 1] : nil
            if let id = forcedKeyboard ?? attributed {
                press = fingerMap.apply(to: press, keyboard: id)
            }
            keys.append(press, roster: ids)
            if let closed = window.add(press) {
                emitWindow(closed)
            }
            if window.count == 1 {
                sampleRole()
            }
        }
    }

    func noteHold(_ seconds: Double, at now: Date = Moment.now.date) {
        guard enabled else { return }
        queue.async { [self] in
            if let flushed = pulse.hold(seconds, at: now) {
                emitPulse(flushed)
            }
        }
    }

    func noteJitter(_ seconds: Double, at now: Date = Moment.now.date) {
        guard enabled else { return }
        queue.async { [self] in
            if let flushed = pulse.jitter(seconds, at: now) {
                emitPulse(flushed)
            }
        }
    }

    func noteTapReset(at now: Date = Moment.now.date) {
        guard enabled else { return }
        queue.async { [self] in
            if let flushed = pulse.tapReset(at: now) {
                emitPulse(flushed)
            }
        }
    }

    private func startSeeing() {
        let now = Moment.now.date
        queue.async { [self] in beginSeeingLocked(at: now) }
        secureOn = false
        secureSeenOffAt = nil
        sampleSecureInput()
        let timer = Timer(timeInterval: Self.secureInputInterval, repeats: true) { [weak self] _ in
            guard let self, !SessionActivity.shared.isQuiet else { return }
            sampleSecureInput()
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

    private func beginSeeingLocked(at now: Date) {
        switch ledgerFile.load() {
        case var .ledger(stored):
            ledgerRead = true
            pausedSince = nil
            let events = stored.start(at: now)
            ledger = stored
            for event in events {
                recordBlindLocked(event)
            }
            saveLedgerLocked()
        case .unavailable:
            ledgerRead = false
            pausedSince = now
            ledger = BlindLedger()
            _ = ledger.begin(.keyUnavailable, at: now)
            pulse.blindBegan()
        }
    }

    private func resumeLedgerLocked(now: Date) {
        guard !ledgerRead, let since = pausedSince, ledger.stopped == nil, case var .ledger(stored) = ledgerFile.load() else { return }
        let waiting = ledger
        var events = stored.start(at: since)
        for (raw, span) in waiting.open.sorted(by: { $0.key < $1.key }) {
            guard let kind = BlindKind(rawValue: raw), kind != .keyUnavailable else { continue }
            stored.begin(kind, at: span.start, startBound: span.startBound, resolution: span.resolution)
        }
        if let span = ledger.end(.keyUnavailable, at: now) {
            events.append(span)
        }
        ledger = stored
        ledgerRead = true
        pausedSince = nil
        for event in events {
            recordBlindLocked(event)
        }
        saveLedgerLocked()
    }

    func stopSeeing(_ why: BlindKind) {
        secureTimer?.invalidate()
        secureTimer = nil
        for observer in sleepObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        sleepObservers = []
        let now = Moment.now.date
        queue.sync {
            ledger.stop(why, at: now)
            saveLedgerLocked()
        }
    }

    func quitting() {
        guard enabled else { return }
        stopSeeing(.notRunning)
    }

    func sampleSecureInput(now: Date = Moment.now.date) {
        let on = secureInput()
        if on, !secureOn {
            noteBlindBegan(.secureInput, at: secureSeenOffAt ?? now, resolution: Self.secureInputInterval)
        } else if !on, secureOn {
            noteBlindEnded(.secureInput, at: now)
        }
        secureOn = on
        if !on {
            secureSeenOffAt = now
        }
    }

    func noteBlindBegan(_ kind: BlindKind, at start: Date = Moment.now.date, startBound: Bool = false,
                        resolution: Double? = nil)
    {
        guard enabled else { return }
        queue.async { [self] in
            guard ledger.begin(kind, at: start, startBound: startBound, resolution: resolution) else { return }
            pulse.blindBegan()
            if let closed = window.close() {
                emitWindow(closed)
            }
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

    func noteBlind(_ kind: BlindKind, from start: Date, to end: Date, startBound: Bool = false) {
        guard enabled else { return }
        queue.async { [self] in
            recordBlindLocked(BlindSpan.event(kind, from: start, to: end, startBound: startBound))
        }
    }

    private func recordBlindLocked(_ event: ObservationEvent) {
        guard let span = event.blind else { return }
        if let closed = window.close() {
            emitWindow(closed)
        }
        if let flushed = pulse.blindEnded(from: event.t, to: span.end) {
            emitPulse(flushed)
        }
        deliverAsync(event)
    }

    private func saveLedgerLocked() {
        guard ledgerRead else { return }
        ledgerFile.save(ledger)
    }

    func ledgerForTesting() -> BlindLedger {
        queue.sync { ledger }
    }

    private var askedToListen = false
    private lazy var listener = KeyboardListener { [weak self] usage, stamp, device in
        self?.queue.async { self?.reportLocked(usage: usage, stamp: stamp, device: device) }
    }

    private(set) var exactActive = false
    var canListen: () -> Bool = TestRun.active ? { false } : { Permissions.canListenToKeyboards }
    private(set) var listenGranted: Bool?
    private let permissionReads = DispatchQueue(label: "lodestar.health.permission", qos: .utility)
    var requestListening: () -> Void = TestRun.active ? {} : { Permissions.requestKeyboardListening() }

    private func reconcileExact() {
        if !enabled {
            applyExact(granted: nil)
        }
        let canListen = canListen
        permissionReads.async { [weak self] in
            let granted = canListen()
            DispatchQueue.main.async { self?.applyExact(granted: granted) }
        }
    }

    func drainPermissionForTesting() {
        permissionReads.sync {}
    }

    private func applyExact(granted reading: Bool?) {
        if let reading {
            listenGranted = reading
        }
        let granted = reading ?? listenGranted ?? false
        if reading != nil, enabled, !askedToListen, !granted, trusted() {
            askedToListen = true
            let request = requestListening
            permissionReads.async { request() }
        }
        let was = exactActive
        let want = enabled && granted
        defer {
            if enabled, was != exactActive {
                checkEra()
            }
        }
        if want, !exactActive {
            exactActive = listener.start()
        } else if !want, exactActive {
            listener.stop()
            exactActive = false
        }
        let active = exactActive
        queue.async { [self] in
            if exactOnQueue != active {
                matcher = KeyReportMatcher()
                if !active {
                    reporters.removeAll()
                }
            }
            exactOnQueue = active
        }
    }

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

    func reportForTesting(usage: UInt32, stamp: Double, device: String, virtual: Bool = false) {
        queue.async { [self] in
            matcher.report(usage: usage, device: device, virtual: virtual, stamp: stamp)
        }
    }

    func activateExactForTesting() {
        queue.sync { exactOnQueue = true }
        exactActive = true
    }

    func sawMouse(type: CGEventType, event: CGEvent) {
        let report = MouseReport(type: type, event: event)
        queue.async { [self] in process(report) }
    }

    func sawMouseBatch(_ batch: [MouseReport]) {
        guard !batch.isEmpty else { return }
        queue.async { [self] in
            for report in batch {
                process(report)
            }
        }
    }

    func tapRevived(timedOut: Bool) {
        queue.async { Log.info("health: mouse tap re-enabled", ["cause": timedOut ? "timeout" : "user input"]) }
    }

    func saw(_ report: MouseReport) {
        queue.async { [self] in process(report) }
    }

    func drainForTesting() {
        queue.sync {}
    }

    private static let downTypes: Set<CGEventType> = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    private func process(_ r: MouseReport) {
        guard r.human else {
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
            if let open = pendingScrolls.last,
               r.at.timeIntervalSince(open.last) <= HealthPulse.scrollBurstGap
            {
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
                    let pid = pid(at: location)
                    queue.async {
                        if let index = self.pendingScrolls.firstIndex(where: { $0.start == start }) {
                            self.pendingScrolls[index].pid = pid
                        }
                    }
                }
            }
        default:
            let trip: Bool = if let key = lastKeyAt {
                key > (lastMouseAt ?? .distantPast)
            } else {
                false
            }
            lastMouseAt = r.at
            lastDownAt = r.at
            lastDownButton = r.button
            let act = tracker.down(at: r.location, at: r.at)
            writeEndedRunsLocked()
            roads?.clicked(at: r.at)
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
                if let system = AX.systemWide(),
                   AXUIElementCopyElementAtPosition(system, Float(location.x),
                                                    Float(location.y), &element) == .success,
                   let element
                {
                    if AXUIElementGetPid(element, &pid) != .success {
                        pid = 0
                    }
                    role = AX.string(element, kAXRoleAttribute)
                }
                queue.async {
                    self.pendingClicks.append(PendingClick(at: at, trip: trip,
                                                           pid: pid > 0 ? pid : nil, role: role,
                                                           act: act))
                }
            }
        }
    }

    private func deviceLocked(touch: Bool, pressureAt: Date?, now: Date)
        -> (kind: PointerStore.DeviceKind, index: Int, roster: [String])
    {
        let devices = pointers.current(now: now)
        let pressed = pressureAt.map { now.timeIntervalSince($0) <= 0.5 } ?? false
        let on = Self.pointerDevice(touch: touch || pressed, devices: devices)
        return (on.kind, on.index, devices.map(\.id))
    }

    static func pointerDevice(touch: Bool, devices: [DeviceRoster.Device])
        -> (kind: PointerStore.DeviceKind, index: Int)
    {
        let kind: PointerStore.DeviceKind = touch ? .trackpad : .mouse
        let candidates = devices.enumerated().filter { isTrackpad($0.element) == touch }
        return (kind, candidates.count == 1 ? candidates[0].offset + 1 : 0)
    }

    static func isTrackpad(_ device: DeviceRoster.Device) -> Bool {
        device.builtIn || device.name.localizedCaseInsensitiveContains("trackpad")
    }

    private func lidClosedLocked(now: Date) -> Bool? {
        if now.timeIntervalSince(lidAt) < DeviceRoster.cacheSeconds {
            return lidCached
        }
        lidCached = Lid.isClosed()
        lidAt = now
        return lidCached
    }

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
            if let flushed = pulse.postedClick(at: at) {
                out.append(dressedLocked(flushed))
            }
        }
        for click in clicks {
            if let flushed = pulse.click(at: click.at) {
                out.append(dressedLocked(flushed))
            }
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
                                          precise: burst.precise, momentum: burst.momentum)
            {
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

    private func writeEndedRunsLocked() {
        for run in tracker.takeEnded() {
            guard let start = run.motion.origin else { continue }
            pointerStore.append(.motion(start: start, screen: Environment.screenIndex(of: run.last),
                                        samples: run.motion.samples,
                                        end: start.addingTimeInterval(run.motion.t.last ?? 0), held: run.held),
                                roster: pointers.ids)
        }
    }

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

    private func deliver(_ event: ObservationEvent) {
        switch event.kind {
        case .pulse: observations?.healthPulse(event)
        case .clicks: observations?.clickPulse(event)
        case .window: observations?.healthWindow(event)
        case .blind: observations?.blind(event)
        default: break
        }
    }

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

    private func startEraOver() {
        eras.forget()
        if enabled {
            checkEra()
        }
    }

    private func checkEra() {
        guard !eraInFlight else { return }
        eraInFlight = true
        let layout = Environment.layoutID()
        let displays = Environment.displays()
        let fingerprint = declaredFingers.fingerprint
        let readSettings = readSettings
        let exact = exactActive
        let roster = roster, pointers = pointers, eras = eras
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
                eraInFlight = false
                if eraOwed {
                    eraOwed = false
                    startEraOver()
                    return
                }
                guard let event else { return }
                Log.info("health: era", ["reason": event.era?.reason ?? "?", "version": info.appVersion])
                observations?.era(event)
            }
        }
    }

    func drainErasForTesting() {
        eraReads.sync {}
    }

    private func sampleRole() {
        lookup.async { [weak self] in
            guard let system = AX.systemWide() else { return }
            var focused: CFTypeRef?
            guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
                  let element = focused else { return }
            let axElement = element as! AXUIElement
            AXUIElementSetMessagingTimeout(axElement, 0.1)
            var role: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axElement, kAXRoleAttribute as CFString, &role) == .success,
                  let name = role as? String,
                  let self else { return }
            queue.async { self.sampledRole = name }
        }
    }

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

    private func pid(at location: CGPoint) -> pid_t? {
        var element: AXUIElement?
        var pid: pid_t = 0
        guard let system = AX.systemWide(),
              AXUIElementCopyElementAtPosition(system, Float(location.x),
                                               Float(location.y), &element) == .success,
              let element, AXUIElementGetPid(element, &pid) == .success, pid > 0
        else { return nil }
        return pid
    }

    private func startFlushTimer() {
        flushTimer?.invalidate()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            guard let self, !SessionActivity.shared.isQuiet else { return }
            tick()
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        flushTimer = timer
    }

    func tick(now: Date = Moment.now.date) {
        var minuteIndex = 0
        queue.async { [self] in
            let events = drainPendingLocked(now: now)
            for event in events {
                deliverAsync(event)
            }
            if let closed = window.closeIfStale(now: now) {
                emitWindow(closed)
            }
            keys.flush()
            pointerStore.flush()
            resumeLedgerLocked(now: now)
            ledger.heartbeat(at: now)
            if minutes % 5 == 0 {
                saveLedgerLocked()
            }
            minutes += 1
            if exactOnQueue, minutes % 60 == 0, !matcher.outcomes.isEmpty {
                Log.info("health: keyboard matches \(matcher.outcomes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
                matcher.resetOutcomes()
            }
        }
        minuteIndex = tickCount
        tickCount += 1
        if !exactActive || minuteIndex % 10 == 0 {
            reconcileExact()
        }
        if minuteIndex % 10 == 0 {
            checkEra()
        }
        startMouseTapOnceTrusted()
    }

    private var tickCount = 0

    var trusted: () -> Bool = TestRun.active ? { true } : { Permissions.isTrusted }

    func accessibilityGranted() {
        guard enabled else { return }
        startMouseTapOnceTrusted()
        reconcileExact()
    }

    private func startMouseTapOnceTrusted() {
        let hasTap = tapLock.withLock { tap != nil }
        guard enabled, listensToTheMouse, !hasTap, trusted() else { return }
        tapThread = nil
        startMouseTap()
    }

    private func startMouseTap() {
        guard tapThread == nil else { return }
        tapLock.withLock { tapStopped = false }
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
                let listener = Unmanaged<MouseTapListener>.fromOpaque(refcon).takeUnretainedValue()
                listener.heard(type, event)
                return Unmanaged.passUnretained(event)
            }
            let listener = MouseTapListener(monitor: self)
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: CGEventMask(mask),
                callback: callback,
                userInfo: Unmanaged.passUnretained(listener).toOpaque(),
            ) else {
                Log.error("health: could not create the mouse tap")
                return
            }
            let loop = CFRunLoopGetCurrent()
            let stoppedEarly = tapLock.withLock { () -> Bool in
                if self.tapStopped {
                    return true
                }
                self.tap = tap
                self.tapLoop = loop
                return false
            }
            if stoppedEarly {
                CFMachPortInvalidate(tap)
                return
            }
            listener.port = tap
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
            listener.flushMoves()
            withExtendedLifetime(listener) {}
        }
        thread.name = "lodestar.health.tap"
        thread.qualityOfService = .userInitiated
        thread.start()
        tapThread = thread
    }

    private func stopMouseTap() {
        let (port, loop) = tapLock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            tapStopped = true
            let pair = (tap, tapLoop)
            tap = nil
            tapLoop = nil
            return pair
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop {
            CFRunLoopStop(loop)
        }
        tapThread = nil
    }

    private func startPressureMonitor() {
        guard pressureMonitor == nil else { return }
        pressureMonitor = NSEvent.addGlobalMonitorForEvents(matching: .pressure) { [weak self] event in
            guard let self else { return }
            let sample = (Int(event.stage), Double(event.pressure),
                          event.cgEvent.flatMap(EventTime.date(of:)) ?? Moment.now.date)
            queue.async {
                self.lastPressure = sample
                self.pressureSamples += 1
                if self.pressureSamples == 1 {
                    Log.info("health: force touch samples arriving")
                }
            }
        }
    }

    private func stopPressureMonitor() {
        if let pressureMonitor {
            NSEvent.removeMonitor(pressureMonitor)
        }
        pressureMonitor = nil
    }
}

private final class MouseTapListener {
    let monitor: HealthMonitor
    var port: CFMachPort?
    private var moves: [HealthMonitor.MouseReport] = []
    private var lastFlush = ContinuousClock.now
    private static let moveBatchLimit = 24
    private static let moveBatchWindow: TimeInterval = 0.025

    init(monitor: HealthMonitor) {
        self.monitor = monitor
        moves.reserveCapacity(Self.moveBatchLimit)
    }

    func flushMoves() {
        guard !moves.isEmpty else { return }
        let batch = moves
        moves.removeAll(keepingCapacity: true)
        lastFlush = ContinuousClock.now
        monitor.sawMouseBatch(batch)
    }

    func heard(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            monitor.tapRevived(timedOut: type == .tapDisabledByTimeout)
            return
        }
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let report = HealthMonitor.MouseReport(type: type, event: event)
            guard report.human else { return }
            moves.append(report)
            if moves.count >= Self.moveBatchLimit || lastFlush.secondsElapsed >= Self.moveBatchWindow {
                flushMoves()
            }
        default:
            flushMoves()
            monitor.sawMouse(type: type, event: event)
        }
    }
}

enum AppCategories {
    private static let cache = NSCache<NSString, Box>()

    private final class Box {
        let category: AppCategory
        init(_ category: AppCategory) {
            self.category = category
        }
    }

    static func of(_ app: NSRunningApplication) -> AppCategory {
        let id = app.bundleIdentifier ?? ""
        if let known = cache.object(forKey: id as NSString) {
            return known.category
        }
        let declared = app.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String }
        let category = AppCategory.of(bundleID: app.bundleIdentifier, declared: declared)
        if !id.isEmpty {
            cache.setObject(Box(category), forKey: id as NSString)
        }
        return category
    }

    static func of(_ app: FrontmostApp.App) -> AppCategory {
        if let known = cache.object(forKey: (app.bundleID ?? "") as NSString) {
            return known.category
        }
        return NSRunningApplication(processIdentifier: app.pid).map(of)
            ?? AppCategory.of(bundleID: app.bundleID, declared: nil)
    }
}
