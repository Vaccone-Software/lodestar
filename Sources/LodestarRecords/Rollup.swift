import Foundation
import LodestarCore
import Stoic
import StoicStore
import StoicTime

public struct Rollup: Codable, Equatable {
    public static let currentVersion = 2
    public static let defaultFile = Paths.data.appendingPathComponent(RecordFiles.rollupsFile)

    public var version = Rollup.currentVersion
    public var months: [String: Month] = [:]

    public init() {}

    public struct Stat: Codable, Equatable {
        public var n = 0
        public var sum = 0.0
        public var sumSquares = 0.0

        public init() {}

        public mutating func merge(n: Int, sum: Double, sumSquares: Double) {
            self.n += n
            self.sum += sum
            self.sumSquares += sumSquares
        }

        public mutating func add(_ value: Double) {
            n += 1
            sum += value
            sumSquares += value * value
        }

        public func adding(_ value: Double) -> Stat {
            var copy = self
            copy.add(value)
            return copy
        }

        public var mean: Double? {
            n > 0 ? sum / Double(n) : nil
        }

        public var sd: Double? {
            guard n > 1, let mean else { return nil }
            return max(0, (sumSquares - Double(n) * mean * mean) / Double(n - 1)).squareRoot()
        }
    }

    public struct AddressMonth: Codable, Equatable {
        public var completions = 0
        public var peeked = 0
        public var trigger = Stat()
        public var inner = Stat()
        public var abandons = 0
        public var hoverSum = 0.0
        public var wrongKeys = 0
        public var confusion: [String: Int] = [:]
        public init() {}
    }

    public struct AppMonth: Codable, Equatable {
        public var reaches: [String: Int] = [:]
        public var focuses = 0
        public var launcherCommit = Stat()
        public init() {}
    }

    public struct WebMonth: Codable, Equatable {
        public var opens = 0
        public var hostProfiles: [String: [String: Int]] = [:]
        public var sources: [String: Int] = [:]
        public var rows: [String: Int] = [:]
        public init() {}
    }

    public struct MeetingMonth: Codable, Equatable {
        public var actions: [String: Int] = [:]
        public var joinedLead = Stat()
        public init() {}
    }

    public struct HealthMonth: Codable, Equatable {
        public var keys = 0
        public var backspaces = 0
        public var clicks = 0
        public var scrolls = 0
        public var scrollSeconds = 0.0
        public var activeMinutes = 0
        public var interKey = Stat()
        public var activeHours = [Int](repeating: 0, count: 24)
        public var weekdays = [Int](repeating: 0, count: 7)
        public var stretchMinutes = Stat()
        public var breakMinutes = Stat()
        public var clicksByApp: [String: ClickMonth] = [:]
        public var backspaceRuns = [Int](repeating: 0, count: 3)
        public var backspaceRunKeys = [Int](repeating: 0, count: 3)
        public var hold: Stat?
        public var holdShape: Histogram?
        public var interKeyShape: Histogram?
        public var pauses: Stat?
        public var boutMinutes: Stat?
        public var windows: WindowRollup?
        public var fix: Stat?
        public var scrollPrecise: Int?
        public var scrollMomentum: Int?
        public var clicksPosted: Int?

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            keys = try c.decodeIfPresent(Int.self, forKey: .keys) ?? 0
            backspaces = try c.decodeIfPresent(Int.self, forKey: .backspaces) ?? 0
            clicks = try c.decodeIfPresent(Int.self, forKey: .clicks) ?? 0
            scrolls = try c.decodeIfPresent(Int.self, forKey: .scrolls) ?? 0
            scrollSeconds = try c.decodeIfPresent(Double.self, forKey: .scrollSeconds) ?? 0
            activeMinutes = try c.decodeIfPresent(Int.self, forKey: .activeMinutes) ?? 0
            interKey = try c.decodeIfPresent(Stat.self, forKey: .interKey) ?? Stat()
            activeHours = try c.decodeIfPresent([Int].self, forKey: .activeHours)
                ?? [Int](repeating: 0, count: 24)
            weekdays = try c.decodeIfPresent([Int].self, forKey: .weekdays)
                ?? [Int](repeating: 0, count: 7)
            stretchMinutes = try c.decodeIfPresent(Stat.self, forKey: .stretchMinutes) ?? Stat()
            breakMinutes = try c.decodeIfPresent(Stat.self, forKey: .breakMinutes) ?? Stat()
            clicksByApp = try c.decodeIfPresent([String: ClickMonth].self, forKey: .clicksByApp) ?? [:]
            backspaceRuns = try c.decodeIfPresent([Int].self, forKey: .backspaceRuns)
                ?? [Int](repeating: 0, count: 3)
            backspaceRunKeys = try c.decodeIfPresent([Int].self, forKey: .backspaceRunKeys)
                ?? [Int](repeating: 0, count: 3)
            hold = try c.decodeIfPresent(Stat.self, forKey: .hold)
            holdShape = try c.decodeIfPresent(Histogram.self, forKey: .holdShape)
            interKeyShape = try c.decodeIfPresent(Histogram.self, forKey: .interKeyShape)
            pauses = try c.decodeIfPresent(Stat.self, forKey: .pauses)
            boutMinutes = try c.decodeIfPresent(Stat.self, forKey: .boutMinutes)
            windows = try c.decodeIfPresent(WindowRollup.self, forKey: .windows)
            fix = try c.decodeIfPresent(Stat.self, forKey: .fix)
            scrollPrecise = try c.decodeIfPresent(Int.self, forKey: .scrollPrecise)
            scrollMomentum = try c.decodeIfPresent(Int.self, forKey: .scrollMomentum)
            clicksPosted = try c.decodeIfPresent(Int.self, forKey: .clicksPosted)
        }

        var isEmpty: Bool {
            self == HealthMonth()
        }
    }

    public struct ClickMonth: Codable, Equatable {
        public var clicks = 0
        public var trips = 0
        public var roles: [String: Int] = [:]
        public var pointer: PointerMoments?
        public var scrolls: Int?
        public var scrollSeconds: Double?
        public init() {}
    }

    public struct WeekHealth: Codable, Equatable {
        public var keys = 0
        public var backspaces = 0
        public var clicks = 0
        public var scrolls = 0
        public var activeMinutes = 0
        public var switches = 0
        public var checkingLoops = 0
        public var interKey = Stat()
        public var dwell = Stat()
        public var hold: Stat?
        public var pauses: Stat?
        public var backspaceRuns: [Int]?
        public var backspaceRunKeys: [Int]?
        public var scrollSeconds: Double?
        public var windows: WindowRollup?
        public var fix: Stat?

        public init() {}
    }

    public struct WindowRollup: Codable, Equatable {
        public var windows = 0
        public var valid = 0
        public var holdSD = Stat()
        public var fluctSD = Stat()
        public var vIQR = Stat()
        public var vOut = Stat()
        public var overlap = Stat()
        public var asymmetry = Stat()
        public var holdMedian = Stat()

        public init() {}

        public mutating func add(_ window: WindowStats) {
            windows += 1
            guard window.valid else { return }
            valid += 1
            if let sd = window.hold.sd {
                holdSD.add(sd)
            }
            if let sd = window.fluct.sd {
                fluctSD.add(sd)
            }
            if let v = window.vIQR {
                vIQR.add(v)
            }
            if let v = window.vOut {
                vOut.add(v)
            }
            if let mean = window.overlap.mean {
                overlap.add(mean)
            }
            if let a = window.asymmetry {
                asymmetry.add(a)
            }
            if window.holdQ.count == 7 {
                holdMedian.add(window.holdQ[3])
            }
        }
    }

    public struct CoachMonth: Codable, Equatable {
        public var offered = 0
        public var accepted = 0
        public var never = 0
        public var ignored = 0
        public var seconds: Double?
        public var address: String?
        public init() {}

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            offered = try container.decodeIfPresent(Int.self, forKey: .offered) ?? 0
            accepted = try container.decodeIfPresent(Int.self, forKey: .accepted) ?? 0
            never = try container.decodeIfPresent(Int.self, forKey: .never) ?? 0
            ignored = try container.decodeIfPresent(Int.self, forKey: .ignored) ?? 0
            seconds = try container.decodeIfPresent(Double.self, forKey: .seconds)
            address = try container.decodeIfPresent(String.self, forKey: .address)
        }
    }

    public struct Month: Codable, Equatable {
        public var events = 0
        public var days = 0
        public var firstEvent: Date
        public var lastEvent: Date
        public var apps: [String: AppMonth] = [:]
        public var addresses: [String: AddressMonth] = [:]
        public var verbs: [String: Int] = [:]
        public var launcherAbandons = 0
        public var web = WebMonth()
        public var meetings = MeetingMonth()
        public var coach: [String: CoachMonth] = [:]
        public var epochs: [String: Int] = [:]
        public var selectActions: [String: Int] = [:]
        public var scrollExits: [String: Int] = [:]
        public var scrollAimsLanded = 0
        public var scrollAimsAway = 0
        public var selectSources: [String: Int] = [:]
        public var selectRows: [String: Int] = [:]
        public var draftActions: [String: Int] = [:]
        public var draftDoors: [String: Int] = [:]
        public var draftWords = 0
        public var draftSeconds: Double = 0
        public var pasteActions: [String: Int] = [:]
        public var pasteSources: [String: Int] = [:]
        public var pasteSeconds: Double = 0
        public var health = HealthMonth()
        public var hours = [Int](repeating: 0, count: 24)
        public var transitions: [String: [String: Int]] = [:]
        public var dwell = Stat()
        public var checkingLoops = 0
        public var latency: [String: Stat] = [:]
        public var weeks: [String: WeekHealth] = [:]
        public var versions: [String] = []
        public var blindSpans: [String: Int] = [:]
        public var blindSeconds: [String: Double] = [:]

        public init(firstEvent: Date, lastEvent: Date) {
            self.firstEvent = firstEvent
            self.lastEvent = lastEvent
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            events = try container.decodeIfPresent(Int.self, forKey: .events) ?? 0
            days = try container.decodeIfPresent(Int.self, forKey: .days) ?? 0
            firstEvent = try container.decode(Date.self, forKey: .firstEvent)
            lastEvent = try container.decode(Date.self, forKey: .lastEvent)
            apps = try container.decodeIfPresent([String: AppMonth].self, forKey: .apps) ?? [:]
            addresses = try container.decodeIfPresent([String: AddressMonth].self,
                                                      forKey: .addresses) ?? [:]
            verbs = try container.decodeIfPresent([String: Int].self, forKey: .verbs) ?? [:]
            launcherAbandons = try container.decodeIfPresent(Int.self,
                                                             forKey: .launcherAbandons) ?? 0
            web = try container.decodeIfPresent(WebMonth.self, forKey: .web) ?? WebMonth()
            meetings = try container.decodeIfPresent(MeetingMonth.self,
                                                     forKey: .meetings) ?? MeetingMonth()
            coach = try container.decodeIfPresent([String: CoachMonth].self,
                                                  forKey: .coach) ?? [:]
            epochs = try container.decodeIfPresent([String: Int].self, forKey: .epochs) ?? [:]
            selectActions = try container.decodeIfPresent([String: Int].self,
                                                          forKey: .selectActions) ?? [:]
            selectSources = try container.decodeIfPresent([String: Int].self,
                                                          forKey: .selectSources) ?? [:]
            selectRows = try container.decodeIfPresent([String: Int].self,
                                                       forKey: .selectRows) ?? [:]
            draftActions = try container.decodeIfPresent([String: Int].self,
                                                         forKey: .draftActions) ?? [:]
            draftDoors = try container.decodeIfPresent([String: Int].self,
                                                       forKey: .draftDoors) ?? [:]
            draftWords = try container.decodeIfPresent(Int.self, forKey: .draftWords) ?? 0
            draftSeconds = try container.decodeIfPresent(Double.self, forKey: .draftSeconds) ?? 0
            pasteActions = try container.decodeIfPresent([String: Int].self,
                                                         forKey: .pasteActions) ?? [:]
            pasteSources = try container.decodeIfPresent([String: Int].self,
                                                         forKey: .pasteSources) ?? [:]
            pasteSeconds = try container.decodeIfPresent(Double.self, forKey: .pasteSeconds) ?? 0
            health = try container.decodeIfPresent(HealthMonth.self,
                                                   forKey: .health) ?? HealthMonth()
            hours = try container.decodeIfPresent([Int].self, forKey: .hours)
                ?? [Int](repeating: 0, count: 24)
            transitions = try container.decodeIfPresent([String: [String: Int]].self,
                                                        forKey: .transitions) ?? [:]
            dwell = try container.decodeIfPresent(Stat.self, forKey: .dwell) ?? Stat()
            checkingLoops = try container.decodeIfPresent(Int.self, forKey: .checkingLoops) ?? 0
            latency = try container.decodeIfPresent([String: Stat].self, forKey: .latency) ?? [:]
            weeks = try container.decodeIfPresent([String: WeekHealth].self,
                                                  forKey: .weeks) ?? [:]
            versions = try container.decodeIfPresent([String].self, forKey: .versions) ?? []
            blindSpans = try container.decodeIfPresent([String: Int].self, forKey: .blindSpans) ?? [:]
            blindSeconds = try container.decodeIfPresent([String: Double].self, forKey: .blindSeconds) ?? [:]
        }
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    public static func monthKey(_ date: Date) -> String {
        let parts = utc.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    private static func dayOrdinal(_ date: Date) -> Int {
        Int(date.timeIntervalSince1970 / 86400)
    }

    private struct Fold {
        var lastFocusApp: String?
        var lastFocusAt: Date?
        var appBeforeLast: String?
        var stretchMinutes = 0
        var stretchMonth: String?
        var lastPulseEnd: Date?
        var boutMinutes = 0.0
        var boutMonth: String?
    }

    static let dwellFloor: TimeInterval = 1
    static let dwellCeiling: TimeInterval = 2 * 3600
    static let checkingLoopSeconds: TimeInterval = 15
    static let stretchGap: TimeInterval = 20 * 60
    static let breakCeiling: TimeInterval = 4 * 3600
    static let transitionAppCap = 24

    public static func build(events: [ObservationEvent], now: Date) -> [String: Month] {
        var builder = Builder(open: monthKey(now))
        for event in events.sorted(by: { $0.t < $1.t }) {
            builder.add(event)
        }
        return builder.finish()
    }

    struct Builder {
        let open: String
        private var months: [String: Month] = [:]
        private var daySets: [String: Set<Int>] = [:]
        private var fold = Fold()
        private let calendar = Calendar.device

        init(open: String) {
            self.open = open
        }

        mutating func add(_ event: ObservationEvent, keep: Bool = true) {
            let key = monthKey(event.t)
            structure(event, into: &months, fold: &fold, open: open)
            guard keep, key != open else { return }
            var month = months[key] ?? Month(firstEvent: event.t, lastEvent: event.t)
            month.events += 1
            month.firstEvent = min(month.firstEvent, event.t)
            month.lastEvent = max(month.lastEvent, event.t)
            daySets[key, default: []].insert(dayOrdinal(event.t))
            Rollup.apply(event, to: &month, calendar: calendar)
            months[key] = month
        }

        mutating func forget(_ key: String) {
            months[key] = nil
            daySets[key] = nil
        }

        mutating func finish() -> [String: Month] {
            if let month = fold.stretchMonth, month != open, fold.stretchMinutes > 0 {
                months[month]?.health.stretchMinutes.add(Double(fold.stretchMinutes))
            }
            for (key, set) in daySets {
                months[key]?.days = set.count
            }
            return months
        }
    }

    private static func structure(_ event: ObservationEvent, into months: inout [String: Month],
                                  fold: inout Fold, open: String)
    {
        let key = monthKey(event.t)
        let week = "\(Observations.week(event.t))"

        func withMonth(_ mutate: (inout Month) -> Void) {
            guard key != open else { return }
            var month = months[key] ?? Month(firstEvent: event.t, lastEvent: event.t)
            mutate(&month)
            months[key] = month
        }

        switch event.kind {
        case .focus:
            guard let app = event.app else { return }
            defer {
                if fold.lastFocusApp != app {
                    fold.appBeforeLast = fold.lastFocusApp
                    fold.lastFocusApp = app
                    fold.lastFocusAt = event.t
                }
            }
            guard let previous = fold.lastFocusApp, previous != app,
                  let since = fold.lastFocusAt else { return }
            let dwell = event.t.timeIntervalSince(since)
            withMonth { month in
                if dwell >= dwellFloor, dwell <= dwellCeiling {
                    month.dwell.add(log(dwell))
                    month.weeks[week, default: WeekHealth()].dwell.add(log(dwell))
                }
                month.weeks[week, default: WeekHealth()].switches += 1
                if fold.appBeforeLast == app, dwell < checkingLoopSeconds {
                    month.checkingLoops += 1
                    month.weeks[week, default: WeekHealth()].checkingLoops += 1
                }
                if month.transitions[previous]?[app] == nil {
                    let known = Set(month.transitions.keys)
                        .union(month.transitions.values.flatMap(\.keys))
                    let need = (known.contains(app) ? 0 : 1)
                        + (known.contains(previous) ? 0 : 1)
                    if need > 0, known.count + need > transitionAppCap {
                        return
                    }
                }
                month.transitions[previous, default: [:]][app, default: 0] += 1
            }

        case .pulse:
            let active = event.activeMinutes ?? 0
            if let end = fold.lastPulseEnd {
                let gap = event.t.timeIntervalSince(end)
                if gap <= stretchGap {
                    fold.stretchMinutes += active
                } else {
                    if let month = fold.stretchMonth, month != open, fold.stretchMinutes > 0 {
                        months[month]?.health.stretchMinutes
                            .add(Double(fold.stretchMinutes))
                    }
                    if gap <= breakCeiling {
                        withMonth { $0.health.breakMinutes.add(gap / 60) }
                    }
                    fold.stretchMinutes = active
                }
            } else {
                fold.stretchMinutes = active
            }
            fold.stretchMonth = key
            fold.lastPulseEnd = event.t.addingTimeInterval(HealthPulse.windowSeconds)

            if let index = event.boutIndex {
                if index == 0, fold.boutMinutes > 0, let month = fold.boutMonth {
                    let existing = months[month]?.health.boutMinutes ?? Stat()
                    months[month]?.health.boutMinutes = existing.adding(fold.boutMinutes)
                    fold.boutMinutes = 0
                }
                fold.boutMinutes = max(fold.boutMinutes,
                                       (event.boutSeconds ?? 0) / 60 + Double(active))
                fold.boutMonth = key
            }

        default:
            return
        }
    }

    private static func apply(_ event: ObservationEvent, to month: inout Month, calendar: Calendar) {
        switch event.kind {
        case .chain:
            let key = event.chain.map(Observations.key) ?? ""
            var record = month.addresses[key] ?? AddressMonth()
            record.completions += 1
            if event.peeked == true {
                record.peeked += 1
            }
            for (position, gap) in (event.gaps ?? []).enumerated() where gap > 0 {
                if position == 0 {
                    record.trigger.add(log(gap))
                } else {
                    record.inner.add(log(gap))
                }
            }
            month.addresses[key] = record

        case .abandon:
            let key = event.chain.map(Observations.key) ?? ""
            var record = month.addresses[key] ?? AddressMonth()
            record.abandons += 1
            record.hoverSum += event.hover ?? 0
            month.addresses[key] = record

        case .wrongKey:
            let key = event.chain.map(Observations.key) ?? ""
            var record = month.addresses[key] ?? AddressMonth()
            record.wrongKeys += 1
            if let pressed = event.pressed, !pressed.isEmpty {
                record.confusion[pressed, default: 0] += 1
            }
            month.addresses[key] = record

        case .reach:
            guard let app = event.app else { return }
            var record = month.apps[app] ?? AppMonth()
            record.reaches[event.route ?? "unknown", default: 0] += 1
            if let commit = event.openToCommit, commit > 0 {
                record.launcherCommit.add(log(commit))
            }
            month.apps[app] = record

        case .launcherAbandon:
            month.launcherAbandons += 1

        case .verb:
            guard let verb = event.verb else { return }
            month.verbs[verb, default: 0] += 1

        case .web:
            month.web.opens += 1
            if let host = event.host, let profile = event.profile {
                month.web.hostProfiles[host, default: [:]][profile, default: 0] += 1
            }
            if let source = event.source {
                month.web.sources[source, default: 0] += 1
            }
            if let row = event.row {
                month.web.rows[row, default: 0] += 1
            }

        case .focus:
            guard let app = event.app else { return }
            var record = month.apps[app] ?? AppMonth()
            record.focuses += 1
            month.apps[app] = record
            let hour = calendar.component(.hour, from: event.t)
            month.hours[min(23, max(0, hour))] += 1

        case .window:
            guard let stats = event.window else { return }
            var folded = month.health.windows ?? WindowRollup()
            folded.add(stats)
            month.health.windows = folded
            let week = "\(Observations.week(event.t))"
            var weekly = month.weeks[week] ?? WeekHealth()
            var weekFolded = weekly.windows ?? WindowRollup()
            weekFolded.add(stats)
            weekly.windows = weekFolded
            month.weeks[week] = weekly

        case .pulse:
            let week = "\(Observations.week(event.t))"
            let active = event.activeMinutes ?? 0
            month.health.keys += event.keys ?? 0
            month.health.backspaces += event.backspaces ?? 0
            month.health.clicks += event.clicks ?? 0
            month.health.scrolls += event.scrolls ?? 0
            month.health.scrollSeconds += event.scrollSeconds ?? 0
            month.health.activeMinutes += active
            month.health.interKey.merge(n: event.ikN ?? 0, sum: event.ikSum ?? 0,
                                        sumSquares: event.ikSumSq ?? 0)
            let hour = calendar.component(.hour, from: event.t)
            month.health.activeHours[min(23, max(0, hour))] += active
            let weekday = calendar.component(.weekday, from: event.t) - 1
            month.health.weekdays[min(6, max(0, weekday))] += active
            if let runs = event.bsRuns, runs.count == 3 {
                for i in 0 ..< 3 {
                    month.health.backspaceRuns[i] += runs[i]
                }
            }
            if let runKeys = event.bsRunKeys, runKeys.count == 3 {
                for i in 0 ..< 3 {
                    month.health.backspaceRunKeys[i] += runKeys[i]
                }
            }
            if let n = event.holdN, n > 0 {
                var hold = month.health.hold ?? Stat()
                hold.merge(n: n, sum: event.holdSum ?? 0, sumSquares: event.holdSumSq ?? 0)
                month.health.hold = hold
            }
            if let shape = event.holdHist {
                var merged = month.health.holdShape ?? Histogram()
                merged.merge(shape)
                month.health.holdShape = merged
            }
            if let shape = event.ikHist {
                var merged = month.health.interKeyShape ?? Histogram()
                merged.merge(shape)
                month.health.interKeyShape = merged
            }
            if let n = event.ikTailN, n > 0 {
                var pauses = month.health.pauses ?? Stat()
                pauses.merge(n: n, sum: event.ikTailSum ?? 0, sumSquares: 0)
                month.health.pauses = pauses
            }
            if let n = event.fixN, n > 0 {
                var fix = month.health.fix ?? Stat()
                fix.merge(n: n, sum: event.fixSum ?? 0, sumSquares: event.fixSumSq ?? 0)
                month.health.fix = fix
            }
            if let n = event.scrollPrecise, n > 0 {
                month.health.scrollPrecise = (month.health.scrollPrecise ?? 0) + n
            }
            if let n = event.scrollMomentum, n > 0 {
                month.health.scrollMomentum = (month.health.scrollMomentum ?? 0) + n
            }
            if let n = event.clicksPosted, n > 0 {
                month.health.clicksPosted = (month.health.clicksPosted ?? 0) + n
            }
            var weekly = month.weeks[week] ?? WeekHealth()
            if let n = event.fixN, n > 0 {
                var fix = weekly.fix ?? Stat()
                fix.merge(n: n, sum: event.fixSum ?? 0, sumSquares: event.fixSumSq ?? 0)
                weekly.fix = fix
            }
            if let n = event.holdN, n > 0 {
                var hold = weekly.hold ?? Stat()
                hold.merge(n: n, sum: event.holdSum ?? 0, sumSquares: event.holdSumSq ?? 0)
                weekly.hold = hold
            }
            if let n = event.ikTailN, n > 0 {
                var pauses = weekly.pauses ?? Stat()
                pauses.merge(n: n, sum: event.ikTailSum ?? 0, sumSquares: 0)
                weekly.pauses = pauses
            }
            weekly.keys += event.keys ?? 0
            weekly.backspaces += event.backspaces ?? 0
            if let runs = event.bsRuns, runs.count == 3 {
                weekly.backspaceRuns = zip(weekly.backspaceRuns ?? [0, 0, 0], runs).map(+)
            }
            if let runKeys = event.bsRunKeys, runKeys.count == 3 {
                weekly.backspaceRunKeys = zip(weekly.backspaceRunKeys ?? [0, 0, 0], runKeys).map(+)
            }
            weekly.clicks += event.clicks ?? 0
            weekly.scrolls += event.scrolls ?? 0
            if let seconds = event.scrollSeconds {
                weekly.scrollSeconds = (weekly.scrollSeconds ?? 0) + seconds
            }
            weekly.activeMinutes += active
            weekly.interKey.merge(n: event.ikN ?? 0, sum: event.ikSum ?? 0,
                                  sumSquares: event.ikSumSq ?? 0)
            month.weeks[week] = weekly

        case .latency:
            guard let surface = event.verb, let seconds = event.seconds, seconds > 0
            else { return }
            month.latency[surface, default: Stat()].add(log(seconds))

        case .blind:
            guard let span = event.blind else { return }
            month.blindSpans[span.kind, default: 0] += 1
            month.blindSeconds[span.kind, default: 0] += max(0, span.end.timeIntervalSince(event.t))

        case .era:
            guard let era = event.era, !month.versions.contains(era.appVersion) else { return }
            month.versions.append(era.appVersion)
            month.versions.sort()

        case .compose, .editor:
            return

        case .voice:
            return

        case .clicks:
            guard let app = event.app else { return }
            var record = month.health.clicksByApp[app] ?? ClickMonth()
            record.clicks += event.clicks ?? 0
            record.trips += event.trips ?? 0
            for (role, count) in event.roles ?? [:] {
                record.roles[role, default: 0] += count
            }
            if let pointer = event.pointer {
                var folded = record.pointer ?? PointerMoments()
                folded.merge(pointer)
                record.pointer = folded
            }
            if let scrolls = event.scrolls, scrolls > 0 {
                record.scrolls = (record.scrolls ?? 0) + scrolls
                record.scrollSeconds = (record.scrollSeconds ?? 0) + (event.scrollSeconds ?? 0)
            }
            month.health.clicksByApp[app] = record

        case .epoch:
            guard let change = event.change else { return }
            month.epochs[change, default: 0] += 1

        case .meeting:
            guard let action = event.action else { return }
            month.meetings.actions[action, default: 0] += 1
            if action == "joined", let lead = event.lead {
                month.meetings.joinedLead.add(lead)
            }

        case .coach:
            guard let action = event.action else { return }
            let key = "\(event.rec ?? "?"):\(event.app ?? "?")"
            var record = month.coach[key] ?? CoachMonth()
            switch action {
            case "offered":
                record.offered += 1
                if let seconds = event.seconds {
                    record.seconds = seconds
                }
                if let address = event.address {
                    record.address = address
                }
            case "accepted": record.accepted += 1
            case "never": record.never += 1
            case "ignored": record.ignored += 1
            default: break
            }
            month.coach[key] = record

        case .select:
            if let action = event.action {
                month.selectActions[action, default: 0] += 1
            }
            if let source = event.source {
                month.selectSources[source, default: 0] += 1
            }
            if let row = event.row {
                month.selectRows[row, default: 0] += 1
            }

        case .draft:
            if let action = event.action {
                month.draftActions[action, default: 0] += 1
            }
            if let door = event.source {
                month.draftDoors[door, default: 0] += 1
            }
            month.draftWords += event.words ?? 0
            month.draftSeconds += event.seconds ?? 0

        case .scroll:
            if let exit = event.action {
                month.scrollExits[exit, default: 0] += 1
            }
            month.scrollAimsLanded += event.aimsLanded ?? 0
            month.scrollAimsAway += event.aimsAway ?? 0

        case .paste:
            if let action = event.action {
                month.pasteActions[action, default: 0] += 1
            }
            if let source = event.source {
                month.pasteSources[source, default: 0] += 1
            }
            month.pasteSeconds += event.seconds ?? 0
        }
    }

    public mutating func adopt(_ built: [String: Month]) -> [String] {
        var added: [String] = []
        for (key, month) in built where months[key] == nil {
            months[key] = month
            added.append(key)
        }
        return added.sorted()
    }

    private struct VersionProbe: Codable { let version: Int }

    public struct Outcome: Equatable {
        public var added: [String] = []
        public var held = false
    }

    @discardableResult
    public static func roll(events: [ObservationEvent], file: URL, ring: Vault.Ring,
                            fileSystem: any FileSystem = OwnerOnly.fileSystem,
                            now: Date = Moment.now.date) -> Outcome
    {
        var outcome = Outcome()
        let stored = SealedValueFile(url: file, ring: ring, fileSystem: fileSystem)
        guard var archive = openArchive(stored, file: file, outcome: &outcome) else { return outcome }
        outcome.added = archive.adopt(build(events: events, now: now))
        return write(archive, to: stored, file: file, outcome: outcome)
    }

    @discardableResult
    static func roll(stream: MonthStream, file: URL, ring: Vault.Ring,
                     fileSystem: any FileSystem = OwnerOnly.fileSystem,
                     now: Date = Moment.now.date) throws -> Outcome
    {
        var outcome = Outcome()
        let stored = SealedValueFile(url: file, ring: ring, fileSystem: fileSystem)
        guard var archive = openArchive(stored, file: file, outcome: &outcome) else { return outcome }
        let open = monthKey(now)
        let months = try stream.months()
        guard months.contains(where: { $0 != open && archive.months[$0] == nil }) else {
            return outcome
        }
        var builder = Builder(open: open)
        for month in months {
            let built = archive.months[month] == nil && month != open
            try stream.visit(month, kinds: built ? nil : foldKinds) { event in
                builder.add(event, keep: built)
            }
            if !built {
                builder.forget(month)
            }
        }
        outcome.added = archive.adopt(builder.finish())
        return write(archive, to: stored, file: file, outcome: outcome)
    }

    static let foldKinds: Set<ObservationEvent.Kind> = [.focus, .pulse]

    private static func openArchive(_ stored: SealedValueFile, file: URL, outcome: inout Outcome) -> Rollup? {
        switch stored.read() {
        case .absent:
            return Rollup()
        case let .value(data, _):
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let probe = try? decoder.decode(VersionProbe.self, from: Data(data)),
                  probe.version <= currentVersion,
                  let decoded = try? decoder.decode(Rollup.self, from: Data(data))
            else {
                Log.error("rollup: \(file.lastPathComponent) is not this schema — left untouched")
                outcome.held = true
                return nil
            }
            return decoded
        case .unavailable:
            outcome.held = true
            return nil
        case let .unreadable(why):
            Log.error("rollup: \(file.lastPathComponent) did not open (\(why)) — left untouched")
            outcome.held = true
            return nil
        }
    }

    private static func write(_ archive: Rollup, to stored: SealedValueFile, file: URL, outcome: Outcome) -> Outcome {
        var outcome = outcome
        guard !outcome.added.isEmpty, let data = encoded(archive) else { return outcome }
        if stored.write([UInt8](data)) == .written {
            Paths.excludeFromBackup(file)
        } else {
            Log.error("rollup: could not write \(file.lastPathComponent)")
            outcome.added = []
        }
        return outcome
    }

    private static func encoded(_ archive: Rollup) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try? encoder.encode(archive)
    }

    public static func load(file: URL, ring: Vault.Ring?, fileSystem: any FileSystem = PosixFileSystem())
        -> (archive: Rollup?, unavailable: Bool)
    {
        guard let ring else { return (nil, false) }
        switch SealedValueFile(url: file, ring: ring, fileSystem: fileSystem).read() {
        case let .value(data, _):
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return (try? decoder.decode(Rollup.self, from: Data(data)), false)
        case .absent:
            return (nil, false)
        case .unavailable, .unreadable:
            return (nil, true)
        }
    }

    @discardableResult
    public static func clearHealth(file: URL, ring: Vault.Ring, fileSystem: any FileSystem = OwnerOnly.fileSystem) -> Bool {
        let stored = SealedValueFile(url: file, ring: ring, fileSystem: fileSystem)
        switch stored.read() {
        case .absent:
            return true
        case .unavailable, .unreadable:
            return false
        case let .value(data, _):
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard var archive = try? decoder.decode(Rollup.self, from: Data(data)) else { return false }
            archive.months = archive.months.mapValues { $0.removingHealth() }
            guard let rewritten = encoded(archive) else { return false }
            let written = stored.write([UInt8](rewritten)) == .written
            if written {
                Paths.excludeFromBackup(file)
            }
            return written
        }
    }
}

extension Rollup.Month {
    func removingHealth() -> Rollup.Month {
        var month = self
        month.health = Rollup.HealthMonth()
        month.versions = []
        month.blindSpans = [:]
        month.blindSeconds = [:]
        for (key, week) in month.weeks {
            var kept = Rollup.WeekHealth()
            kept.switches = week.switches
            kept.checkingLoops = week.checkingLoops
            kept.dwell = week.dwell
            month.weeks[key] = kept
        }
        return month
    }
}
