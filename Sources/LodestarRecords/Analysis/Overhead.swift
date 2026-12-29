import Foundation
import Stoic
import StoicTime

public struct Overhead: Equatable {
    public static let homingSeconds = 0.40
    public static let pointSeconds = 1.10
    public static let pressSeconds = 0.20
    public static let floorKeystrokes = 3.0
    public static let pasteFloorKeystrokes = 2.0
    package static let pasteCeiling = 60.0
    static let launcherCeiling = 30.0
    static let selectCeiling = 120.0
    public static let draftFloorWordsPerSecond = 2.5
    static let draftCeiling = 600.0

    public struct Channel: Equatable {
        public let name: String
        public let actsPerDay: Double
        public let actualSecondsPerDay: Double
        public let floorSecondsPerDay: Double
        public let measured: Bool

        public var ratio: Double? {
            floorSecondsPerDay > 0 ? actualSecondsPerDay / floorSecondsPerDay : nil
        }
    }

    public struct PoolEntry: Equatable {
        public let app: String
        public let role: String
        public let clicksPerDay: Double
        public let secondsPerDay: Double
    }

    public let channels: [Channel]

    static func activeDays(_ stamps: [Date], calendar: Calendar) -> Int {
        Set(stamps.map { DayFile.day(of: $0, calendar: calendar) }).count
    }

    public static func compute(events: [ObservationEvent], latency: LatencyModel?,
                               health: Health.Summary?, clicks: Health.Clicks?,
                               days: Int = 28, now: Date = Moment.now.date,
                               calendar: Calendar = .current) -> Overhead
    {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let window = events.filter { $0.t >= cutoff }
        let interKey = health?.interKeyMean
        let keyedFloor = interKey.map { floorKeystrokes * $0 }
        var channels: [Channel] = []

        let triggerFloor = latency?.chainSeconds(["x"]) ?? 0.6
        var navActs = 0
        var navSeconds = 0.0
        var navStamps: [Date] = []
        for event in window {
            switch event.kind {
            case .chain:
                guard let gaps = event.gaps, !gaps.isEmpty else { continue }
                navActs += 1
                navSeconds += gaps.reduce(0) {
                    $0 + min(max(0, $1), Observations.recallCeiling)
                }
                navStamps.append(event.t)
            case .reach where event.route == "searcher":
                guard let commit = event.openToCommit, commit > 0 else { continue }
                navActs += 1
                navSeconds += min(commit, launcherCeiling)
                navStamps.append(event.t)
            default:
                continue
            }
        }
        let navDays = max(1, activeDays(navStamps, calendar: calendar))
        if navActs > 0 {
            channels.append(Channel(
                name: "navigation",
                actsPerDay: Double(navActs) / Double(navDays),
                actualSecondsPerDay: navSeconds / Double(navDays),
                floorSecondsPerDay: Double(navActs) * triggerFloor / Double(navDays),
                measured: true,
            ))
        }

        if let keyedFloor {
            var sessions = 0
            var seconds = 0.0
            var stamps: [Date] = []
            for event in window where event.kind == .select {
                guard let s = event.seconds, s > 0, s < selectCeiling else { continue }
                sessions += 1
                seconds += s
                stamps.append(event.t)
            }
            if sessions > 0 {
                let selectDays = max(1, activeDays(stamps, calendar: calendar))
                channels.append(Channel(
                    name: "select",
                    actsPerDay: Double(sessions) / Double(selectDays),
                    actualSecondsPerDay: seconds / Double(selectDays),
                    floorSecondsPerDay: Double(sessions) * keyedFloor / Double(selectDays),
                    measured: true,
                ))
            }
        }

        if let interKey {
            var pastes = 0
            var seconds = 0.0
            var stamps: [Date] = []
            for event in window where event.kind == .paste && event.action == "pasted" {
                guard let s = event.seconds, s > 0, s < pasteCeiling else { continue }
                pastes += 1
                seconds += s
                stamps.append(event.t)
            }
            if pastes > 0 {
                let pasteDays = max(1, activeDays(stamps, calendar: calendar))
                channels.append(Channel(
                    name: "clipboard",
                    actsPerDay: Double(pastes) / Double(pasteDays),
                    actualSecondsPerDay: seconds / Double(pasteDays),
                    floorSecondsPerDay: Double(pastes) * pasteFloorKeystrokes * interKey
                        / Double(pasteDays),
                    measured: true,
                ))
            }
        }

        var speakDrafts = 0
        var speakSeconds = 0.0
        var landedWords = 0
        var speakStamps: [Date] = []
        for event in window where event.kind == .draft && event.source == "speak" {
            guard let s = event.seconds, s >= 0, s < draftCeiling else { continue }
            speakDrafts += 1
            speakSeconds += s
            speakStamps.append(event.t)
            if event.action == "pasted" || event.action == "replaced" || event.action == "copied" {
                landedWords += event.words ?? 0
            }
        }
        if speakDrafts > 0, landedWords > 0 {
            let draftDays = max(1, activeDays(speakStamps, calendar: calendar))
            channels.append(Channel(
                name: "dictation",
                actsPerDay: Double(speakDrafts) / Double(draftDays),
                actualSecondsPerDay: speakSeconds / Double(draftDays),
                floorSecondsPerDay: Double(landedWords) / draftFloorWordsPerSecond
                    / Double(draftDays),
                measured: true,
            ))
        }

        if let health, let interKey, health.keys > 0, health.days > 0 {
            let healthDays = Double(health.days)
            let useful = max(0, health.keys - 2 * health.backspaces)
            channels.append(Channel(
                name: "typing",
                actsPerDay: Double(health.keys) / healthDays,
                actualSecondsPerDay: Double(health.keys) * interKey / healthDays,
                floorSecondsPerDay: Double(useful) * interKey / healthDays,
                measured: false,
            ))
        }

        if let clicks, let keyedFloor, clicks.clicks > 0, clicks.days > 0 {
            let clickDays = Double(clicks.days)
            let pointer = clicks.pointer
            let timed = pointer.n
            let untimed = max(0, clicks.clicks - timed - pointer.stationary)
            let tripShare = clicks.tripShare ?? 0
            let klmPerClick = tripShare * (homingSeconds + pointSeconds + pressSeconds)
                + (1 - tripShare) * (pointSeconds + pressSeconds)
            let presses = pointer.pressN > 0
                ? pointer.pressSum + Double(max(0, timed + pointer.stationary - pointer.pressN)) * pressSeconds
                : Double(timed + pointer.stationary) * pressSeconds
            let actual = pointer.homingSum + pointer.travelSum + pointer.settleSum + presses
                + Double(untimed) * klmPerClick
            channels.append(Channel(
                name: "pointing",
                actsPerDay: Double(clicks.clicks) / clickDays,
                actualSecondsPerDay: actual / clickDays,
                floorSecondsPerDay: Double(clicks.clicks) * keyedFloor / clickDays,
                measured: timed * 2 >= clicks.clicks,
            ))
        }

        return Overhead(channels: channels)
    }

    public static func pointingBacklog(clicks: Health.Clicks, limit: Int = 6)
        -> [PoolEntry]
    {
        guard clicks.clicks > 0, clicks.days > 0 else { return [] }
        let tripShare = clicks.tripShare ?? 0
        let perClick = tripShare * (homingSeconds + pointSeconds + pressSeconds)
            + (1 - tripShare) * (pointSeconds + pressSeconds)
        let days = Double(clicks.days)
        var entries: [PoolEntry] = []
        for (app, record) in clicks.apps {
            for (role, count) in record.roles where role != ClickPulse.other {
                entries.append(PoolEntry(
                    app: app, role: role,
                    clicksPerDay: Double(count) / days,
                    secondsPerDay: Double(count) * perClick / days,
                ))
            }
        }
        return entries
            .sorted {
                $0.secondsPerDay > $1.secondsPerDay
                    || ($0.secondsPerDay == $1.secondsPerDay
                        && ($0.app, $0.role) < ($1.app, $1.role))
            }
            .prefix(limit)
            .map(\.self)
    }
}
