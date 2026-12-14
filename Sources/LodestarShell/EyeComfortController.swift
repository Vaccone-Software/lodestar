import AppKit
import LodestarCore
import Stoic
import StoicTime
import Synchronization

extension Notification.Name {
    static let eyeComfortDidChange = Notification.Name("LodestarEyeComfortDidChange")
}

final class EyeComfortState: Sendable {
    package static let shared = EyeComfortState()

    private struct InForce {
        var isEnabled = false
        var current = EyeComfort.full
        var clay = Palette.clay
        var night = Palette.night
    }

    private let inForce = Mutex(InForce())

    var enabled: Bool {
        inForce.withLock { $0.isEnabled }
    }

    var level: Double {
        inForce.withLock { $0.current }
    }

    @discardableResult
    func set(enabled: Bool, level: Double) -> Bool {
        let effective = enabled ? min(EyeComfort.full, max(EyeComfort.bedtime, level)) : EyeComfort.full
        return inForce.withLock {
            let changed = $0.isEnabled != enabled || $0.current != effective
            guard changed else { return false }
            $0.isEnabled = enabled
            $0.current = effective
            $0.clay = EyeComfort.steps(Palette.clay, level: effective)
            $0.night = EyeComfort.steps(Palette.night, level: effective)
            return true
        }
    }

    func steps(dark: Bool) -> Palette.Steps {
        inForce.withLock { dark ? $0.night : $0.clay }
    }

    func recededInks(dark: Bool) -> (ink: Readability.RGB, quietInk: Readability.RGB) {
        Receding.inks(of: steps(dark: dark))
    }
}

package final class EyeComfortController {
    package static let shared = EyeComfortController()

    var now: () -> Date = Date.init
    var zone: () -> TimeZone = { .current }
    var place: (TimeZone) -> Coordinate = EyeComfortController.estimatedPlace

    var every: (_ seconds: TimeInterval, _ work: @escaping () -> Void) -> () -> Void = EyeComfortController.timer

    static func timer(_ seconds: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
        let tick = Timer(timeInterval: seconds, repeats: true) { _ in work() }
        tick.tolerance = 30
        RunLoop.main.add(tick, forMode: .common)
        return { tick.invalidate() }
    }

    private(set) var enabled = false
    private var stopTimer: (() -> Void)?
    private(set) var watchingEvery: TimeInterval?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    package func configure(enabled: Bool) {
        self.enabled = enabled
        if enabled {
            startWatching()
        } else {
            stopWatching()
        }
        reevaluate()
    }

    func reevaluate() {
        let level = enabled ? EyeComfort.level(at: now(), place: place(zone()), zone: zone()) : EyeComfort.full
        guard EyeComfortState.shared.set(enabled: enabled, level: level) else { return }
        refreshSurfaces()
    }

    func refreshSurfaces() {
        for window in NSApplication.shared.windows {
            SurfacePaint.again(window.contentView)
        }
        NotificationCenter.default.post(name: .eyeComfortDidChange, object: nil)
    }

    private func startWatching() {
        guard stopTimer == nil else { return }
        stopTimer = every(EyeComfort.beat) { [weak self] in self?.reevaluate() }
        watchingEvery = EyeComfort.beat
        let own = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        func watch(_ center: NotificationCenter, _ name: Notification.Name, _ before: @escaping () -> Void = {}) {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                before()
                self?.reevaluate()
            }))
        }
        watch(workspace, NSWorkspace.didWakeNotification)
        watch(own, .NSSystemClockDidChange)
        watch(own, .NSSystemTimeZoneDidChange) {
            NSTimeZone.resetSystemTimeZone()
            EyeComfortController.placeCache = nil
        }
    }

    private func stopWatching() {
        stopTimer?()
        stopTimer = nil
        watchingEvery = nil
        for (center, token) in observers {
            center.removeObserver(token)
        }
        observers = []
    }

    private static var placeCache: (identifier: String, place: Coordinate)?

    static func estimatedPlace(for zone: TimeZone) -> Coordinate {
        if let cached = placeCache, cached.identifier == zone.identifier {
            return cached.place
        }
        let tables = ["/usr/share/zoneinfo/zone1970.tab", "/usr/share/zoneinfo/zone.tab"]
            .compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }
        let now = Moment.now.date
        let standard = TimeInterval(zone.secondsFromGMT(for: now)) - zone.daylightSavingTimeOffset(for: now)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let year = calendar.component(.year, from: now)
        let january = calendar.date(from: DateComponents(year: year, month: 1, day: 15, hour: 12)) ?? now
        let july = calendar.date(from: DateComponents(year: year, month: 7, day: 15, hour: 12)) ?? now
        let southern = zone.isDaylightSavingTime(for: january) && !zone.isDaylightSavingTime(for: july)
        let place = ZoneCoordinates.estimate(identifier: zone.identifier, tables: tables,
                                             standardOffset: standard, southern: southern)
        placeCache = (zone.identifier, place)
        return place
    }
}

enum SurfacePaint {
    static func again(_ view: NSView?) {
        guard let view else { return }
        view.viewDidChangeEffectiveAppearance()
        view.needsDisplay = true
        for sub in view.subviews {
            again(sub)
        }
    }
}
