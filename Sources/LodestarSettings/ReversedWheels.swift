import AppKit
import LodestarConfig
import LodestarCore
import LodestarShell

package final class ReversedWheels {
    let tap: MouseScrollTap
    private lazy var listener = WheelListener(
        report: { [weak self] id, stamp in self?.tap.hear(device: id, stamp: stamp) },
        described: { [weak self] id, name in self?.described(device: id, name: name) },
    )

    package var changed: () -> Void = {}
    var canListen: () -> Bool = TestRun.active ? { false } : { Permissions.canListenToKeyboards }
    var requestListening: () -> Void = TestRun.active ? {} : { Permissions.requestKeyboardListening() }
    var trusted: () -> Bool = { Permissions.isTrusted }
    var attached: () -> [String]

    package private(set) var listenGranted: Bool?
    private(set) var applied = WheelPlan(listens: false, tap: .off)

    private var ticked: [String: String] = [:]
    private var discovering = false
    private var asked = false
    private var running: [pid_t: String] = [:]
    private var observers: [NSObjectProtocol] = []

    private let heardLock = NSLock()
    private var names: [String: String] = [:]
    private var attributedDevices: Set<String> = []
    private var heardApps: [String: String] = [:]
    private var pidSources: [Int64: String] = [:]
    private var burst = WheelBurst()
    private var showing = false
    private var settling = false
    private static let settleEvery: TimeInterval = 0.2
    private var hasAppSource = false

    private let queue = DispatchQueue(label: "lodestar.mice.resolve", qos: .utility)
    private let news: DispatchSourceUserDataAdd

    package init() {
        let roster = PointerRoster()
        attached = TestRun.active ? { [] } : { roster.refresh().map(\.id) }
        let news = DispatchSource.makeUserDataAddSource(queue: queue)
        self.news = news
        tap = MouseScrollTap(noticed: { news.add(data: 1) })
        news.setEventHandler { [weak self] in self?.resolveNoticed() }
        news.resume()
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
                self?.launched(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                self?.terminated(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            },
        ]
    }

    deinit {
        news.cancel()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    package func configure(_ reversed: [String: String]) {
        let changed = reversed != ticked
        ticked = reversed
        hasAppSource = reversed.keys.contains { WheelSource.bundleID(of: $0) != nil }
        if changed {
            rescan()
        }
        publish()
        refreshPermission()
    }

    package func setDiscovering(_ on: Bool) {
        guard on != discovering else { return }
        discovering = on
        let wasLit = heardLock.withLock { () -> Bool in
            showing = on
            return burst.reset()
        }
        tap.rearm()
        refreshPermission()
        apply()
        if wasLit {
            changed()
        }
    }

    package var lit: Set<String> {
        heardLock.withLock { burst.lit }
    }

    package func reconcile() {
        refreshPermission()
    }

    package func sources() -> [SettingsModel.Wheel] {
        if listenGranted != true {
            refreshPermission()
        }
        let here = Set(attached())
        let live = Set(running.values)
        let (devices, apps) = heardLock.withLock {
            (Dictionary(uniqueKeysWithValues: attributedDevices.compactMap { id in names[id].map { (id, $0) } }), heardApps)
        }
        var listed = ticked
        listed.merge(devices) { _, heard in heard }
        listed.merge(apps) { _, heard in heard }
        return listed.map { id, name in
            let present = WheelSource.bundleID(of: id).map(live.contains) ?? here.contains(id)
            return SettingsModel.Wheel(id: id, name: name, present: present)
        }
    }

    private func apply() {
        let plan = WheelPlan(ticked: !ticked.isEmpty, discovering: discovering,
                             inputMonitoring: listenGranted == true, accessibility: trusted())
        if plan.listens {
            _ = listener.start()
        } else {
            listener.stop()
        }
        tap.run(plan.tap)
        if plan != applied {
            Log.info("mice: reversed wheels", ["ticked": ticked.count, "listening": listener.isListening,
                                               "tap": tap.isRunning ? (plan.tap == .turn ? "turning" : "listening") : "none"])
        }
        applied = plan
    }

    private func refreshPermission() {
        let canListen = canListen
        queue.async { [weak self] in
            let granted = canListen()
            DispatchQueue.main.async { self?.applyPermission(granted) }
        }
    }

    func applyPermission(_ granted: Bool) {
        let before = listenGranted
        listenGranted = granted
        if !granted, discovering, !asked {
            asked = true
            let request = requestListening
            queue.async { request() }
        }
        apply()
        if before != granted {
            changed()
        }
    }

    func drainForTesting() {
        queue.sync {}
    }

    private func publish() {
        let apps = Set(ticked.keys.compactMap { WheelSource.bundleID(of: $0) })
        tap.set(devices: Set(ticked.keys.filter { WheelSource.bundleID(of: $0) == nil }),
                pids: Set(running.filter { apps.contains($0.value) }.keys.map(Int64.init)))
    }

    private func rescan() {
        let apps = Set(ticked.keys.compactMap { WheelSource.bundleID(of: $0) })
        guard !apps.isEmpty else { return }
        queue.async { [weak self] in
            var found: [pid_t: String] = [:]
            for app in NSWorkspace.shared.runningApplications {
                if let bundle = app.bundleIdentifier, apps.contains(bundle) {
                    found[app.processIdentifier] = bundle
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.running.merge(found) { _, scanned in scanned }
                self.publish()
                self.changed()
            }
        }
    }

    private func interesting(_ bundle: String) -> Bool {
        let id = WheelSource.app(bundleID: bundle)
        return ticked[id] != nil || heardLock.withLock { heardApps[id] != nil }
    }

    private func launched(_ app: NSRunningApplication?) {
        guard hasAppSource || discovering, let app, let bundle = app.bundleIdentifier, interesting(bundle) else { return }
        running[app.processIdentifier] = bundle
        publish()
        changed()
    }

    private func terminated(_ app: NSRunningApplication?) {
        guard !running.isEmpty, let app, running.removeValue(forKey: app.processIdentifier) != nil else { return }
        _ = heardLock.withLock { pidSources.removeValue(forKey: Int64(app.processIdentifier)) }
        publish()
        changed()
    }

    func described(device id: String, name: String) {
        heardLock.withLock { names[id] = name }
    }

    func resolveNoticed() {
        let (pids, devices) = tap.takeNoticed()
        var began = devices
        let isNew = heardLock.withLock { devices.map { attributedDevices.insert($0).inserted }.contains(true) }
        for pid in pids {
            if let known = heardLock.withLock({ pidSources[pid] }) {
                began.append(known)
                continue
            }
            guard let app = NSRunningApplication(processIdentifier: pid_t(pid)),
                  let bundle = app.bundleIdentifier else { continue }
            let id = WheelSource.app(bundleID: bundle)
            heardLock.withLock { pidSources[pid] = id }
            began.append(id)
            let found = (app.processIdentifier, bundle, app.localizedName ?? bundle)
            DispatchQueue.main.async { [weak self] in self?.heard(app: found.0, bundleID: found.1, name: found.2) }
        }
        let lit = heardLock.withLock { showing && began.map { burst.began($0) }.contains(true) }
        if isNew || lit {
            DispatchQueue.main.async { [weak self] in self?.changed() }
        }
        scheduleSettle()
    }

    private func scheduleSettle() {
        let needed = heardLock.withLock { () -> Bool in
            guard showing, !burst.lit.isEmpty, !settling else { return false }
            settling = true
            return true
        }
        guard needed else { return }
        after(.seconds(Self.settleEvery), on: queue) { [weak self] in
            self?.settle(now: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
        }
    }

    func settle(now: UInt64) {
        let seen = tap.activity()
        let (ended, pids, again) = heardLock.withLock { () -> ([String], Set<Int64>, Bool) in
            var last = seen.devices
            for (pid, at) in seen.pids {
                if let id = pidSources[pid] {
                    last[id] = max(last[id] ?? 0, at)
                }
            }
            let ended = burst.settle(lastScroll: last, now: now)
            settling = false
            let pids = Set(pidSources.filter { ended.contains($0.value) }.keys)
            return (ended, pids, showing && !burst.lit.isEmpty)
        }
        if !ended.isEmpty {
            tap.rearm(pids: pids, devices: Set(ended))
            DispatchQueue.main.async { [weak self] in self?.changed() }
        }
        if again {
            scheduleSettle()
        }
    }

    func pidSourceForTesting(_ pid: Int64, _ id: String) {
        heardLock.withLock { pidSources[pid] = id }
    }

    func heard(app pid: pid_t, bundleID: String, name: String) {
        let isNew = heardLock.withLock { heardApps.updateValue(name, forKey: WheelSource.app(bundleID: bundleID)) == nil }
        running[pid] = bundleID
        publish()
        if isNew {
            changed()
        }
    }
}
