import AppKit
import ApplicationServices
import LodestarCore
import Stoic
import StoicTime

public protocol WindowAXReader: AnyObject, Sendable {
    func windowID(of element: AXUIElement) -> CGWindowID?
    func reading(of element: AXUIElement) -> WindowModel.Reading?
    func title(of element: AXUIElement) -> String?
    func frame(of element: AXUIElement) -> CGRect?
    func windows(of pid: pid_t) -> [AXUIElement]?
    func focusedWindow(of pid: pid_t) -> AXUIElement?
    func focusedWindowAnswer(of pid: pid_t) -> FocusedWindowAnswer
}

public enum FocusedWindowAnswer: Sendable {
    case window(AXUIElement)
    case none
    case unanswered
}

public extension WindowAXReader {
    func focusedWindowAnswer(of pid: pid_t) -> FocusedWindowAnswer {
        focusedWindow(of: pid).map { .window($0) } ?? .none
    }
}

public final class LiveWindowAXReader: WindowAXReader {
    public init() {}
    public func windowID(of element: AXUIElement) -> CGWindowID? {
        LodestarWindows.windowID(of: element)
    }

    private static let readingAttributes = [
        kAXTitleAttribute,
        kAXPositionAttribute,
        kAXSizeAttribute,
        kAXMinimizedAttribute,
        kAXSubroleAttribute,
    ]
    private static let frameAttributes = [kAXPositionAttribute, kAXSizeAttribute]

    public func reading(of element: AXUIElement) -> WindowModel.Reading? {
        guard LodestarWindows.windowID(of: element) != nil else { return nil }
        let values = AX.copyMultiple(element, Self.readingAttributes)
        let title = values?[0] as? String ?? ""
        let frame: CGRect = if let p = AX.point(from: values?[1]), let s = AX.size(from: values?[2]) {
            CGRect(origin: p, size: s)
        } else {
            .zero
        }
        let isMinimized = values?[3] as? Bool ?? false
        let subrole = values?[4] as? String
        return WindowModel.Reading(title: title, frame: frame, isMinimized: isMinimized, subrole: subrole)
    }

    public func title(of element: AXUIElement) -> String? {
        AX.string(element, kAXTitleAttribute)
    }

    public func frame(of element: AXUIElement) -> CGRect? {
        guard let values = AX.copyMultiple(element, Self.frameAttributes),
              let p = AX.point(from: values[0]),
              let s = AX.size(from: values[1]) else { return nil }
        return CGRect(origin: p, size: s)
    }

    public func windows(of pid: pid_t) -> [AXUIElement]? {
        AX.elements(AXUIElementCreateApplication(pid), kAXWindowsAttribute)
    }

    public func focusedWindow(of pid: pid_t) -> AXUIElement? {
        AX.element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute)
    }

    public func focusedWindowAnswer(of pid: pid_t) -> FocusedWindowAnswer {
        let app = AXUIElementCreateApplication(pid)
        guard !HungApps.shared.skips(app) else { return .unanswered }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value)
        HungApps.shared.heard(error, pid: pid)
        return Self.answer(error, value)
    }

    static func answer(_ error: AXError, _ value: CFTypeRef?) -> FocusedWindowAnswer {
        switch error {
        case .success:
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .none }
            return .window(value as! AXUIElement)
        case .noValue, .attributeUnsupported:
            return .none
        default:
            return .unanswered
        }
    }
}

public final class WindowModel {
    public struct Reading: Sendable {
        public var title: String
        public var frame: CGRect
        public var isMinimized: Bool
        public var subrole: String?
        public init(title: String, frame: CGRect, isMinimized: Bool, subrole: String?) {
            self.title = title
            self.frame = frame
            self.isMinimized = isMinimized
            self.subrole = subrole
        }
    }

    public struct AppInfo: Sendable {
        public let pid: pid_t
        public let name: String
        public let bundleID: String?
        public init(pid: pid_t, name: String, bundleID: String?) {
            self.pid = pid
            self.name = name
            self.bundleID = bundleID
        }

        public init(_ app: NSRunningApplication) {
            self.init(pid: app.processIdentifier, name: app.localizedName ?? "pid \(app.processIdentifier)",
                      bundleID: app.bundleIdentifier)
        }
    }

    public struct Window: Sendable {
        public let id: CGWindowID
        public let element: AXUIElement
        public let pid: pid_t
        public let appName: String
        public let bundleID: String?
        public var title: String
        public var frame: CGRect
        public var isMinimized: Bool
        public var isAlive: Bool
        public var lastFocused: Date?
        public var deadAt: Date?
        public var subrole: String?
    }

    private struct ElementKey: Hashable {
        let element: AXUIElement
        static func == (a: ElementKey, b: ElementKey) -> Bool {
            CFEqual(a.element, b.element)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(CFHash(element))
        }
    }

    public private(set) var windows: [CGWindowID: Window] = [:]
    public private(set) var focus: Focus = .unknown(pid: nil)
    public var focusedID: CGWindowID? {
        focus.id
    }

    public var onCreated: ((CGWindowID) -> Void)?
    public var onDestroyed: ((CGWindowID) -> Void)?
    public var onFocus: ((CGWindowID) -> Void)?
    public var onFocusLost: (() -> Void)?
    public var onTitleChanged: ((CGWindowID) -> Void)?
    public var onFrameChanged: ((CGWindowID) -> Void)?
    public var onTrace: ((String) -> Void)?
    public var frontmostApp: () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    public lazy var frontmostPid: () -> pid_t? = { [unowned self] in frontmostApp()?.processIdentifier }

    private var observers: [pid_t: AppObserver] = [:]

    private static let windowNotifications = [
        kAXUIElementDestroyedNotification,
        kAXTitleChangedNotification,
        kAXMovedNotification,
        kAXResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
    ]
    private var idByElement: [ElementKey: CGWindowID] = [:]
    private var workspaceTokens: [any NSObjectProtocol] = []

    private let reader: WindowAXReader
    private let appLookup: (pid_t) -> AppInfo?
    private var queues: [pid_t: DispatchQueue] = [:]
    private var pendingTracks: [ElementKey: [(CGWindowID) -> Void]] = [:]
    private var destroyedWhilePending: Set<ElementKey> = []
    private var pendingFrames: [CGWindowID: Bool] = [:]
    private var focusSerial = 0
    private var seedsOutstanding = 0
    private var seedStarted = ContinuousClock.now

    public init(reader: WindowAXReader = LiveWindowAXReader(),
                appLookup: @escaping (pid_t) -> AppInfo? = { pid in
                    NSRunningApplication(processIdentifier: pid).map(AppInfo.init)
                },
                watchesApps: Bool = true)
    {
        self.reader = reader
        self.appLookup = appLookup
        self.watchesApps = watchesApps
    }

    private let watchesApps: Bool

    var watchedPids: Set<pid_t> {
        Set(observers.keys)
    }

    private func queue(for pid: pid_t) -> DispatchQueue {
        if let queue = queues[pid] {
            return queue
        }
        let queue = DispatchQueue(label: "lodestar.model.\(pid)", qos: .userInitiated)
        queues[pid] = queue
        return queue
    }

    private func read<Found: Sendable>(on pid: pid_t, _ read: @escaping @Sendable () -> Found,
                                       apply: @escaping (WindowModel, Found) -> Void)
    {
        let model = MainQueueOnly(value: WeakRef(self))
        let applying = MainQueueOnly(value: apply)
        queue(for: pid).async {
            let found = read()
            DispatchQueue.main.async {
                guard let model = model.value.object else { return }
                applying.value(model, found)
            }
        }
    }

    public func start() {
        seedStarted = ContinuousClock.now
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            seedsOutstanding += 1
            attach(AppInfo(app), seeding: true)
        }
        let center = NSWorkspace.shared.notificationCenter
        let model = MainQueueOnly(value: WeakRef(self))
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main,
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.activationPolicy == .regular else { return }
            let info = AppInfo(app)
            onMain(after: .milliseconds(600)) {
                model.value.object?.attach(info, seeding: false)
            }
        })
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main,
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            model.value.object?.detach(app.processIdentifier)
        })
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            model.value.object?.syncFocus(of: AppInfo(app))
        })
        if let frontmost = NSWorkspace.shared.frontmostApplication {
            syncFocus(of: AppInfo(frontmost))
        }
    }

    public func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens {
            center.removeObserver(token)
        }
        workspaceTokens.removeAll()
        for observer in observers.values {
            observer.invalidate()
        }
        observers.removeAll()
    }

    public func window(_ id: CGWindowID) -> Window? {
        windows[id]
    }

    public var focusedWindow: Window? {
        focusedID.flatMap { windows[$0] }
    }

    public func aliveWindows(bundleID: String) -> [Window] {
        aliveWindows { $0.bundleID == bundleID }
    }

    public func aliveWindows(appNamed name: String) -> [Window] {
        let lowered = name.lowercased()
        return aliveWindows { $0.appName.lowercased() == lowered }
    }

    private func aliveWindows(_ matches: (Window) -> Bool) -> [Window] {
        sweepAgainstWindowServer()
        let ids = windows.values.filter { $0.isAlive && matches($0) }.map(\.id)
        return ids.filter { verify($0) }.compactMap { windows[$0] }
    }

    /// Window ids are monotonic within a login session, so the highest id is the youngest window.
    public static func mostCurrent(_ candidates: [Window]) -> Window? {
        candidates.max {
            ($0.lastFocused ?? .distantPast, $0.id) < ($1.lastFocused ?? .distantPast, $1.id)
        }
    }

    /// Chromium never posts kAXUIElementDestroyed; only .invalidUIElement means dead, a hung app's .cannotComplete is alive.
    @discardableResult
    public func verify(_ id: CGWindowID) -> Bool {
        guard let w = windows[id], w.isAlive else { return false }
        guard !HungApps.shared.skips(w.element) else { return true }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(w.element, kAXRoleAttribute as CFString, &value)
        HungApps.shared.heard(error, pid: w.pid)
        guard error == .invalidUIElement else { return true }
        onTrace?("ghost id=\(id) \(w.appName) — element dead")
        bury(id)
        return false
    }

    /// Absence from the window-server list proves death, but dead windows can linger there, so this never resurrects.
    public func sweepAgainstWindowServer() {
        var (extant, recent) = windowServerIDs(fresh: false)
        guard !extant.isEmpty else { return }
        var ghosts = windows.values.filter { $0.isAlive && !extant.contains($0.id) }
        if recent, !ghosts.isEmpty {
            extant = windowServerIDs(fresh: true).ids
            guard !extant.isEmpty else { return }
            ghosts = ghosts.filter { !extant.contains($0.id) }
        }
        for w in ghosts {
            onTrace?("ghost id=\(w.id) \(w.appName) — gone from window server")
            bury(w.id)
        }
    }

    public static let windowServerFreshness: Duration = .milliseconds(250)
    public var listWindowServerIDs: () -> Set<CGWindowID> = { CGWindows.liveIDs(onScreenOnly: false) }
    private var windowServerSeen: (at: AnyClock.Instant, ids: Set<CGWindowID>)?

    private func windowServerIDs(fresh: Bool) -> (ids: Set<CGWindowID>, recent: Bool) {
        let now = Ambient.current.clock.now
        if !fresh, let seen = windowServerSeen, seen.at.duration(to: now) < Self.windowServerFreshness {
            return (seen.ids, true)
        }
        let ids = listWindowServerIDs()
        windowServerSeen = (now, ids)
        return (ids, false)
    }

    public func bestWindow(pid: pid_t) -> Window? {
        if let app = appLookup(pid), let focused = reader.focusedWindow(of: pid),
           let id = trackNow(element: focused, app: app)
        {
            return windows[id]
        }
        return Self.mostCurrent(windows.values.filter { $0.isAlive && $0.pid == pid })
    }

    public func stand(_ window: Window) {
        windows[window.id] = window
        setFocus(window.id, pid: window.pid)
    }

    public func focusedWindowNow() -> Window? {
        if let w = focusedWindow, verify(w.id) {
            return w
        }
        return refocusFrontmost()
    }

    public func refocusFrontmost() -> Window? {
        guard let running = frontmostApp(),
              running.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let app = AppInfo(running)
        let ax = AXApplication(running)
        if let focused = ax.focusedWindow(), let id = trackNow(element: focused.element, app: app), verify(id) {
            onTrace?("refocus id=\(id) \(windows[id]?.appName ?? "?") via=focused")
            setFocus(id, pid: app.pid)
            return windows[id]
        }
        guard let axWindows = ax.windows(), !axWindows.isEmpty else { return nil }
        let pid = app.pid
        let onTop = CGWindows.list(onScreenOnly: true).filter { $0.pid == pid && $0.layer == 0 }.map(\.id)
        let bridged = axWindows.map { ($0.id, $0.element) }
        for id in onTop {
            guard let (_, element) = bridged.first(where: { $0.0 == id }),
                  let tracked = trackNow(element: element, app: app), verify(tracked) else { continue }
            onTrace?("refocus id=\(tracked) \(windows[tracked]?.appName ?? "?") via=top")
            setFocus(tracked, pid: pid)
            return windows[tracked]
        }
        return nil
    }

    public func refreshWindows(bundleID: String, completion: @escaping () -> Void) {
        refreshWindows(pids: NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .map(\.processIdentifier), completion: completion)
    }

    func refreshWindows(pids: [pid_t], completion: @escaping () -> Void) {
        guard !pids.isEmpty else { completion(); return }
        var remaining = pids.count
        let reader = reader
        for pid in pids {
            read(on: pid, { () -> [(CGWindowID, AXUIElement, Reading?)] in
                (reader.windows(of: pid) ?? []).compactMap {
                    guard let id = reader.windowID(of: $0) else { return nil }
                    return (id, $0, reader.reading(of: $0))
                }
            }) { model, found in
                if let app = model.appLookup(pid) {
                    for (id, element, reading) in found {
                        model.adopt(id: id, element: element, app: app, reading: reading)
                    }
                }
                remaining -= 1
                if remaining == 0 {
                    completion()
                }
            }
        }
    }

    private func adopt(id: CGWindowID, element: AXUIElement, app: AppInfo, reading: Reading?) {
        guard let known = windows[id], known.isAlive else {
            _ = record(id: id, element: element, app: app, reading: reading, seeding: false)
            return
        }
        if ElementKey(element: known.element) != ElementKey(element: element) {
            revive(id, element: element, app: app, reading: reading, lastFocused: known.lastFocused)
            return
        }
        if let title = reading?.title, title != known.title {
            var updated = known
            updated.title = title
            windows[id] = updated
        }
    }

    public func refreshFrames(_ ids: [CGWindowID], completion: @escaping () -> Void) {
        let alive = ids.compactMap { windows[$0] }.filter(\.isAlive)
        guard !alive.isEmpty else { completion(); return }
        var remaining = alive.count
        let reader = reader
        for w in alive {
            let id = w.id
            let element = w.element
            read(on: w.pid, { reader.frame(of: element) }) { model, frame in
                if let frame, var current = model.windows[id], current.isAlive,
                   ElementKey(element: current.element) == ElementKey(element: element)
                {
                    current.frame = frame
                    model.windows[id] = current
                }
                remaining -= 1
                if remaining == 0 {
                    completion()
                }
            }
        }
    }

    private func attach(_ app: AppInfo, seeding: Bool) {
        observer(for: app)
        let reader = reader
        read(on: app.pid, {
            reader.windows(of: app.pid) ?? []
        }) { model, elements in
            for element in elements {
                model.track(element: element, app: app, seeding: seeding)
            }
            if seeding {
                model.seedFinished(app)
            }
        }
    }

    private func seedFinished(_: AppInfo) {
        seedsOutstanding -= 1
        guard seedsOutstanding == 0 else { return }
        let tracked = windows.values.filter(\.isAlive).count
        onTrace?("seeded \(tracked) windows, \(pendingTracks.count) reading, ms=\(Int(seedStarted.secondsElapsed * 1000))")
    }

    @discardableResult
    private func observer(for app: AppInfo) -> AppObserver? {
        let pid = app.pid
        if let existing = observers[pid] {
            return existing
        }
        guard watchesApps, let observer = AppObserver(pid: pid, handler: { [weak self] notification, element in
            self?.handle(notification, element: element, pid: pid)
        }) else { return nil }
        observers[pid] = observer
        let appElement = AXUIElementCreateApplication(pid)
        queue(for: pid).async {
            observer.watch(kAXWindowCreatedNotification, on: appElement)
            observer.watch(kAXFocusedWindowChangedNotification, on: appElement)
        }
        return observer
    }

    private func detach(_ pid: pid_t) {
        observers[pid]?.invalidate()
        observers.removeValue(forKey: pid)
        for id in windows.values.filter({ $0.pid == pid && $0.isAlive }).map(\.id) {
            bury(id)
        }
        queues.removeValue(forKey: pid)
    }

    private func bury(_ id: CGWindowID) {
        guard var w = windows[id], w.isAlive else { return }
        w.isAlive = false
        w.deadAt = Moment.now.date
        windows[id] = w
        unwatch(w.element, pid: w.pid)
        idByElement.removeValue(forKey: ElementKey(element: w.element))
        move(.buried(id))
        onDestroyed?(id)
    }

    /// An AXObserver keeps each registration until it is removed, so a dropped element is unwatched.
    private func unwatch(_ element: AXUIElement, pid: pid_t) {
        guard let observer = observers[pid] else { return }
        queue(for: pid).async {
            for notification in Self.windowNotifications {
                observer.unwatch(notification, on: element)
            }
        }
    }

    private func track(element: AXUIElement, app: AppInfo, seeding: Bool = false,
                       then: ((CGWindowID) -> Void)? = nil)
    {
        let key = ElementKey(element: element)
        if let id = idByElement[key], windows[id]?.isAlive == true {
            then?(id)
            return
        }
        if pendingTracks[key] != nil {
            if let then {
                pendingTracks[key]?.append(then)
            }
            return
        }
        pendingTracks[key] = then.map { [$0] } ?? []
        let reader = reader
        read(on: app.pid, { () -> (CGWindowID?, Reading?) in
            let id = reader.windowID(of: element)
            return (id, id == nil ? nil : reader.reading(of: element))
        }) { model, found in
            let (id, reading) = found
            let waiting = model.pendingTracks.removeValue(forKey: key) ?? []
            if model.destroyedWhilePending.remove(key) != nil {
                return
            }
            guard let id, let tracked = model.record(id: id, element: element, app: app,
                                                     reading: reading, seeding: seeding) else { return }
            for callback in waiting {
                callback(tracked)
            }
        }
    }

    @discardableResult
    private func trackNow(element: AXUIElement, app: AppInfo) -> CGWindowID? {
        guard let id = reader.windowID(of: element) else { return nil }
        if let known = windows[id], known.isAlive {
            return id
        }
        return record(id: id, element: element, app: app, reading: reader.reading(of: element), seeding: false)
    }

    private func record(id: CGWindowID, element: AXUIElement, app: AppInfo, reading: Reading?,
                        seeding: Bool) -> CGWindowID?
    {
        if let known = windows[id] {
            if known.isAlive {
                return id
            }
            revive(id, element: element, app: app, reading: reading, lastFocused: known.lastFocused)
            return id
        }
        let window = Window(
            id: id,
            element: element,
            pid: app.pid,
            appName: app.name,
            bundleID: app.bundleID,
            title: reading?.title ?? "",
            frame: reading?.frame ?? .zero,
            isMinimized: reading?.isMinimized ?? false,
            isAlive: true,
            lastFocused: nil,
            subrole: reading?.subrole,
        )
        windows[id] = window
        idByElement[ElementKey(element: element)] = id
        onTrace?("track id=\(id) \(window.appName) '\(window.title.prefix(30))' bundle=\(window.bundleID ?? "nil") subrole=\((reading?.subrole ?? "?").replacingOccurrences(of: "AX", with: ""))")
        watch(element, app: app, id: id)
        if !seeding {
            onCreated?(id)
        }
        return id
    }

    private func watch(_ element: AXUIElement, app: AppInfo, id: CGWindowID) {
        guard let observer = observer(for: app) else {
            onTrace?("track id=\(id) has no observer — frame will not refresh")
            return
        }
        queue(for: app.pid).async {
            for notification in Self.windowNotifications {
                observer.watch(notification, on: element)
            }
        }
    }

    private func revive(_ id: CGWindowID, element: AXUIElement, app: AppInfo, reading: Reading?,
                        lastFocused: Date?)
    {
        if let old = windows[id], ElementKey(element: old.element) != ElementKey(element: element) {
            idByElement.removeValue(forKey: ElementKey(element: old.element))
            if old.isAlive {
                unwatch(old.element, pid: old.pid)
            }
        }
        let window = Window(
            id: id,
            element: element,
            pid: app.pid,
            appName: app.name,
            bundleID: app.bundleID,
            title: reading?.title ?? "",
            frame: reading?.frame ?? .zero,
            isMinimized: reading?.isMinimized ?? false,
            isAlive: true,
            lastFocused: lastFocused,
            subrole: reading?.subrole,
        )
        windows[id] = window
        idByElement[ElementKey(element: element)] = id
        onTrace?("revive id=\(id) \(window.appName) '\(window.title.prefix(30))' — a fresh element for a known window")
        watch(element, app: app, id: id)
    }

    private func pruneDead(olderThan interval: TimeInterval = 300) {
        let cutoff = Moment.now.date.addingTimeInterval(-interval)
        let expired = windows.filter { !$0.value.isAlive && ($0.value.deadAt ?? .distantPast) < cutoff }
        guard !expired.isEmpty else { return }
        for (id, w) in expired {
            windows.removeValue(forKey: id)
            idByElement.removeValue(forKey: ElementKey(element: w.element))
        }
        onTrace?("pruned \(expired.count) dead record\(expired.count == 1 ? "" : "s")")
    }

    private func syncFocus(of info: AppInfo) {
        pruneDead()
        sweepAgainstWindowServer()
        // No .regular filter: accessory apps have real windows. Self is excluded by pid, as a dev binary has no bundle id.
        guard info.pid != ProcessInfo.processInfo.processIdentifier else { return }
        focusSerial += 1
        move(.activated(info.pid))
        askFocus(of: info, serial: focusSerial, again: true)
    }

    var reaskDelay: Duration = .seconds(1)

    private func askFocus(of info: AppInfo, serial: Int, again: Bool) {
        let reader = reader
        read(on: info.pid, { reader.focusedWindowAnswer(of: info.pid) }) { model, answer in
            switch answer {
            case let .window(focused):
                model.track(element: focused, app: info) { [weak model] id in
                    guard let model, serial == model.focusSerial else { return }
                    model.hear(.focused(id, pid: info.pid))
                }
            case .none:
                guard serial == model.focusSerial else { return }
                model.hear(.namesNone(info.pid))
            case .unanswered:
                model.onTrace?("focus pid=\(info.pid) did not answer")
                guard again else { return }
                let box = MainQueueOnly(value: WeakRef(model))
                onMain(after: model.reaskDelay) {
                    guard let model = box.value.object, serial == model.focusSerial,
                          model.frontmostPid() == info.pid else { return }
                    model.askFocus(of: info, serial: serial, again: false)
                }
            }
        }
    }

    private func setFocus(_ id: CGWindowID, pid: pid_t) {
        if var w = windows[id] {
            w.lastFocused = Moment.now.date
            windows[id] = w
        }
        move(.focused(id, pid: pid))
    }

    private func hear(_ event: Focus.Event) {
        guard Focus.admits(event, front: frontmostPid()) else { return }
        if case let .focused(id, pid) = event {
            setFocus(id, pid: pid)
        } else {
            move(event)
        }
    }

    private func move(_ event: Focus.Event) {
        guard case let .to(next, _) = Focus.transition(from: focus, on: event) else { return }
        let was = focus
        focus = next
        if let id = next.id {
            onFocus?(id)
        } else if was.id != nil {
            onFocusLost?()
        }
    }

    private func handle(_ notification: String, element: AXUIElement, pid: pid_t) {
        switch notification {
        case kAXWindowCreatedNotification:
            guard let app = appLookup(pid) else { return }
            track(element: element, app: app)
        case kAXFocusedWindowChangedNotification:
            guard let app = appLookup(pid) else { return }
            if frontmostPid().map({ $0 == pid }) ?? true {
                focusSerial += 1
            }
            let serial = focusSerial
            track(element: element, app: app) { [weak self] id in
                guard let self, serial == focusSerial else { return }
                hear(.focused(id, pid: pid))
            }
        case kAXUIElementDestroyedNotification:
            let key = ElementKey(element: element)
            if let id = idByElement[key] {
                onTrace?("destroyed id=\(id) \(windows[id]?.appName ?? "?")")
                bury(id)
            } else if pendingTracks[key] != nil {
                destroyedWhilePending.insert(key)
            }
        case kAXTitleChangedNotification:
            guard let id = idByElement[ElementKey(element: element)] else { return }
            let reader = reader
            read(on: pid, { reader.title(of: element) }) { model, title in
                guard var w = model.windows[id], w.isAlive else { return }
                if let title {
                    w.title = title
                }
                model.windows[id] = w
                model.onTitleChanged?(id)
            }
        case kAXMovedNotification, kAXResizedNotification:
            guard let id = idByElement[ElementKey(element: element)] else { return }
            if pendingFrames[id] != nil {
                pendingFrames[id] = true
                return
            }
            readFrame(id, element: element, pid: pid)
        case kAXWindowMiniaturizedNotification:
            mutate(element) { $0.isMinimized = true }
        case kAXWindowDeminiaturizedNotification:
            mutate(element) { $0.isMinimized = false }
        default:
            break
        }
    }

    private func readFrame(_ id: CGWindowID, element: AXUIElement, pid: pid_t) {
        pendingFrames[id] = false
        let reader = reader
        read(on: pid, { reader.frame(of: element) }) { model, frame in
            let dirty = model.pendingFrames.removeValue(forKey: id) ?? false
            if let frame, var w = model.windows[id], w.isAlive, w.frame != frame {
                w.frame = frame
                model.windows[id] = w
                model.onFrameChanged?(id)
            }
            if dirty, model.windows[id]?.isAlive == true {
                model.readFrame(id, element: element, pid: pid)
            }
        }
    }

    public func activatedForTesting(_ app: AppInfo) {
        syncFocus(of: app)
    }

    public func receiveForTesting(_ notification: String, element: AXUIElement, pid: pid_t) {
        handle(notification, element: element, pid: pid)
    }

    private func mutate(_ element: AXUIElement, _ change: (inout Window) -> Void) {
        guard let id = idByElement[ElementKey(element: element)], var w = windows[id] else { return }
        change(&w)
        windows[id] = w
        onFrameChanged?(id)
    }
}
