import Foundation
import LodestarCore
import Stoic
import StoicTime

public struct ClickPulse: Equatable {
    public static let windowSeconds = HealthPulse.windowSeconds
    public static let appCap = 24
    public static let roleCap = 12
    public static let other = "other"

    struct Cell: Equatable {
        var clicks = 0
        var trips = 0
        var roles: [String: Int] = [:]
        var pointer = PointerMoments()
        var scrolls = 0
        var scrollSeconds = 0.0
        var category: AppCategory?
    }

    var windowStart: Date?
    var cells: [String: Cell] = [:]

    public init() {}

    public mutating func click(app: String, category: AppCategory? = nil, role: String?, trip: Bool,
                               act: PointerTracker.Click? = nil,
                               at now: Date) -> [ObservationEvent]
    {
        let flushed = rollIfDue(now: now)
        let name = cellName(for: app, at: now)
        var cell = cells[name] ?? Cell()
        if name != Self.other {
            cell.category = cell.category ?? category
        }
        cell.clicks += 1
        if trip {
            cell.trips += 1
        }
        var roleName = Self.roleName(role)
        if cell.roles[roleName] == nil, cell.roles.count >= Self.roleCap {
            roleName = Self.other
        }
        cell.roles[roleName, default: 0] += 1
        if let act {
            cell.pointer.add(act)
        }
        cells[name] = cell
        return flushed
    }

    public mutating func released(app: String, _ release: PointerTracker.Release,
                                  at now: Date) -> [ObservationEvent]
    {
        let flushed = rollIfDue(now: now)
        let name = cellName(for: app, at: now)
        var cell = cells[name] ?? Cell()
        cell.pointer.add(release)
        cells[name] = cell
        return flushed
    }

    public mutating func returned(app: String, seconds: Double,
                                  at now: Date) -> [ObservationEvent]
    {
        let flushed = rollIfDue(now: now)
        let name = cellName(for: app, at: now)
        var cell = cells[name] ?? Cell()
        cell.pointer.addReturn(seconds)
        cells[name] = cell
        return flushed
    }

    public mutating func scroll(app: String, category: AppCategory? = nil, seconds: Double,
                                at now: Date) -> [ObservationEvent]
    {
        let flushed = rollIfDue(now: now)
        let name = cellName(for: app, at: now)
        var cell = cells[name] ?? Cell()
        if name != Self.other {
            cell.category = cell.category ?? category
        }
        cell.scrolls += 1
        cell.scrollSeconds += max(0, seconds)
        cells[name] = cell
        return flushed
    }

    private mutating func cellName(for app: String, at now: Date) -> String {
        if windowStart == nil {
            windowStart = now
        }
        let name = app.lowercased()
        if cells[name] == nil, cells.count >= Self.appCap {
            return Self.other
        }
        return name
    }

    public mutating func flush(now _: Date = Moment.now.date) -> [ObservationEvent] {
        let events = build()
        windowStart = nil
        cells = [:]
        return events
    }

    public static func roleName(_ role: String?) -> String {
        guard let role, !role.isEmpty else { return "unknown" }
        let stripped = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        return stripped.lowercased()
    }

    private mutating func rollIfDue(now: Date) -> [ObservationEvent] {
        guard let start = windowStart,
              now.timeIntervalSince(start) >= Self.windowSeconds else { return [] }
        let events = build()
        windowStart = now
        cells = [:]
        return events
    }

    private func build() -> [ObservationEvent] {
        guard let start = windowStart else { return [] }
        return cells.sorted { $0.key < $1.key }.map { app, cell in
            var event = ObservationEvent(t: start, kind: .clicks)
            event.app = app
            event.category = cell.category?.kind
            event.declaredCategory = cell.category?.declared
            event.clicks = cell.clicks
            event.trips = cell.trips
            event.roles = cell.roles
            if !cell.pointer.isEmpty {
                event.pointer = cell.pointer
            }
            if cell.scrolls > 0 {
                event.scrolls = cell.scrolls
                event.scrollSeconds = cell.scrollSeconds
            }
            return event
        }
    }
}

public extension Health {
    struct ClickApp: Equatable {
        public var clicks = 0
        public var trips = 0
        public var roles: [String: Int] = [:]
        public var pointer = PointerMoments()
        public var scrolls = 0
        public var scrollSeconds = 0.0
        public init() {}
    }

    struct Clicks: Equatable {
        public var days = 0
        public var clicks = 0
        public var trips = 0
        public var apps: [String: ClickApp] = [:]
        public var pointer = PointerMoments()
        public var scrolls = 0
        public var scrollSeconds = 0.0

        public var scrollRanked: [(app: String, seconds: Double)] {
            apps.filter { $0.value.scrolls > 0 }
                .sorted { $0.value.scrollSeconds > $1.value.scrollSeconds
                    || ($0.value.scrollSeconds == $1.value.scrollSeconds && $0.key < $1.key)
                }
                .map { (app: $0.key, seconds: $0.value.scrollSeconds) }
        }

        public var tripShare: Double? {
            clicks > 0 ? Double(trips) / Double(clicks) : nil
        }

        public var fromKeysShare: Double? {
            pointer.n > 0 ? Double(pointer.homingN) / Double(pointer.n) : nil
        }

        public var ranked: [(app: String, record: ClickApp)] {
            apps.sorted { $0.value.clicks > $1.value.clicks || ($0.value.clicks == $1.value.clicks && $0.key < $1.key) }
                .map { (app: $0.key, record: $0.value) }
        }
    }

    static func clicks(events: [ObservationEvent], days: Int,
                       now: Date = Moment.now.date, calendar: Calendar = .current) -> Clicks?
    {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let pulses = events.filter { $0.kind == .clicks && $0.t >= cutoff }
        guard !pulses.isEmpty else { return nil }
        var out = Clicks()
        var dayOrdinals: Set<String> = []
        for pulse in pulses {
            guard let app = pulse.app else { continue }
            var record = out.apps[app] ?? ClickApp()
            record.clicks += pulse.clicks ?? 0
            record.trips += pulse.trips ?? 0
            for (role, count) in pulse.roles ?? [:] {
                record.roles[role, default: 0] += count
            }
            if let pointer = pulse.pointer {
                record.pointer.merge(pointer)
                out.pointer.merge(pointer)
            }
            record.scrolls += pulse.scrolls ?? 0
            record.scrollSeconds += pulse.scrollSeconds ?? 0
            out.scrolls += pulse.scrolls ?? 0
            out.scrollSeconds += pulse.scrollSeconds ?? 0
            out.apps[app] = record
            out.clicks += pulse.clicks ?? 0
            out.trips += pulse.trips ?? 0
            dayOrdinals.insert(DayFile.day(of: pulse.t, calendar: calendar))
        }
        out.days = dayOrdinals.count
        return out
    }
}
