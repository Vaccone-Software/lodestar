import Foundation
import Stoic
import StoicTime

public struct Observations: Codable, Equatable, Sendable {
    public static let currentVersion = 2

    public static let recallCeiling: TimeInterval = 10.0
    static let recentCap = 64
    static let firstCap = 30
    static let weekCap = 12
    static let transitionAppCap = 24
    static let hostCap = 120
    static let confusionCap = 12
    static let prefixCap = 12
    static let ledgerCap = 100

    public struct Moments: Codable, Equatable, Sendable {
        public var n = 0
        public var sum = 0.0
        public var sumSq = 0.0

        public init() {}

        public mutating func add(_ x: Double) {
            n += 1
            sum += x
            sumSq += x * x
        }

        public var mean: Double? {
            n > 0 ? sum / Double(n) : nil
        }

        public var variance: Double? {
            guard n > 1, let mean else { return nil }
            return max(0, (sumSq - Double(n) * mean * mean) / Double(n - 1))
        }

        public var sd: Double? {
            variance.map(sqrt)
        }

        public var se: Double? {
            guard let sd, n > 0 else { return nil }
            return sd / sqrt(Double(n))
        }
    }

    public struct MultiScale: Codable, Equatable, Sendable {
        public static let halfLives: [TimeInterval] = [86400, 604_800, 6 * 604_800]
        public var values: [Double] = [0, 0, 0]
        public var at = Date.distantPast

        public init() {}

        public mutating func bump(at now: Date) {
            decay(to: now)
            for i in values.indices {
                values[i] += 1
            }
        }

        public mutating func decay(to now: Date) {
            guard at != .distantPast, now > at else { at = max(at, now); return }
            let dt = now.timeIntervalSince(at)
            for (i, halfLife) in Self.halfLives.enumerated() {
                values[i] *= pow(0.5, dt / halfLife)
            }
            at = now
        }

        public func value(scale: Int, at now: Date) -> Double {
            guard values.indices.contains(scale) else { return 0 }
            guard at != .distantPast, now > at else { return values[scale] }
            return values[scale] * pow(0.5, now.timeIntervalSince(at) / Self.halfLives[scale])
        }
    }

    public struct GapSample: Codable, Equatable, Sendable {
        public var log: Double
        public var pos: Int
        public var peeked: Bool
        public var week: Int
        public var epoch: Int
        public var ordinal: Int

        public init(log: Double, pos: Int, peeked: Bool, week: Int, epoch: Int, ordinal: Int) {
            self.log = log
            self.pos = pos
            self.peeked = peeked
            self.week = week
            self.epoch = epoch
            self.ordinal = ordinal
        }
    }

    public struct AddressRecord: Codable, Equatable, Sendable {
        public var completions = 0
        public var abandons = 0
        public var wrongKeys = 0
        public var confusion: [String: Int] = [:]
        public var hover = Moments()
        public var trigger = Moments()
        public var inner = Moments()
        public var first: [GapSample] = []
        public var recent: [GapSample] = []
        public var peeked = 0
        public var weeks: [Int: Int] = [:]
        public var firstWeek: Int?
        public var usage = MultiScale()
        public var epoch = 0
        public var lastUsed = Date.distantPast

        public init() {}
    }

    public enum Route: String, Codable, Equatable {
        case graph, searcher, breath, chooser, other
    }

    public struct LauncherCost: Codable, Equatable {
        public var typed: Int
        public var prefix: String
        public var rank: Int
        public var listLength: Int
        public var openToFirstKey: Double?
        public var openToCommit: Double?

        public init(typed: Int, prefix: String, rank: Int, listLength: Int,
                    openToFirstKey: Double? = nil, openToCommit: Double? = nil)
        {
            self.typed = typed
            self.prefix = prefix
            self.rank = rank
            self.listLength = listLength
            self.openToFirstKey = openToFirstKey
            self.openToCommit = openToCommit
        }
    }

    public struct AppRecord: Codable, Equatable, Sendable {
        public var graph = 0
        public var searcher = 0
        public var breath = 0
        public var chooser = 0
        public var other = 0
        public var typed = Moments()
        public var rank = Moments()
        public var listLength = Moments()
        public var commit = Moments()
        public var firstKey = Moments()
        public var prefixes: [String: Int] = [:]
        public var weeks: [Int: Int] = [:]
        public var firstWeek: Int?
        public var dayparts: [Int] = Array(repeating: 0, count: 8)
        public var usage = MultiScale()
        public var lastUsed = Date.distantPast

        public init() {}

        public var reaches: Int {
            graph + searcher + breath + chooser + other
        }
    }

    public struct SelectRecord: Codable, Equatable, Sendable {
        public var completed = 0
        public var abandoned = 0
        public var ocr = 0
        public var ax = 0
        public var native = 0
        public var held = 0
        public var pointerOff: Int?
        public var pointerOffAbandoned: Int?
        public var typed = Moments()
        public var seconds = Moments()
        public var matches = Moments()
        public var weeks: [Int: Int] = [:]
        public var usage = MultiScale()
        public var lastUsed = Date.distantPast

        public init() {}
    }

    public struct HostRecord: Codable, Equatable, Sendable {
        public var count = 0
        public var profiles: [String: Int] = [:]
        public var sources: [String: Int] = [:]
        public var weeks: [Int: Int] = [:]
        public var firstWeek: Int?
        public var lastUsed = Date.distantPast

        public init() {}

        public var chosenProfiles: [String: Int] {
            profiles.filter { $0.key != "pass" }
        }
    }

    public struct LedgerEntry: Codable, Equatable, Sendable {
        public var id: String
        public var kind: String
        public var target: String
        public var chain: String?
        public var predictedSecondsPerWeek: Double
        public var firstOfferedWeek: Int
        public var lastOfferedWeek: Int
        public var lastOfferedAt = Date.distantPast
        public var offers: Int
        public var status: Status
        public var acceptedWeek: Int?
        public var adoptedWeek: Int?
        public var neverWeek: Int?
        public var lastAnsweredAt: Date?
        public var lastShowingStood: Bool?
        public var ignores: Int?

        public init(id: String, kind: String, target: String, chain: String? = nil,
                    predictedSecondsPerWeek: Double, firstOfferedWeek: Int,
                    lastOfferedWeek: Int, offers: Int, status: Status,
                    acceptedWeek: Int? = nil, adoptedWeek: Int? = nil,
                    neverWeek: Int? = nil, lastAnsweredAt: Date? = nil,
                    lastShowingStood: Bool? = nil, ignores: Int? = nil)
        {
            self.id = id
            self.kind = kind
            self.target = target
            self.chain = chain
            self.predictedSecondsPerWeek = predictedSecondsPerWeek
            self.firstOfferedWeek = firstOfferedWeek
            self.lastOfferedWeek = lastOfferedWeek
            self.offers = offers
            self.status = status
            self.acceptedWeek = acceptedWeek
            self.adoptedWeek = adoptedWeek
            self.neverWeek = neverWeek
            self.lastAnsweredAt = lastAnsweredAt
            self.lastShowingStood = lastShowingStood
            self.ignores = ignores
        }

        public enum Status: Hashable, Sendable, Codable {
            case offered, accepted, never
            case other(String)

            public static let known: [Status] = [.offered, .accepted, .never]

            public init(word: String) {
                self = Self.known.first { $0.word == word } ?? .other(word)
            }

            public var word: String {
                switch self {
                case .offered: "offered"
                case .accepted: "accepted"
                case .never: "never"
                case let .other(word): word
                }
            }

            public init(from decoder: any Decoder) throws {
                try self.init(word: decoder.singleValueContainer().decode(String.self))
            }

            public func encode(to encoder: any Encoder) throws {
                var container = encoder.singleValueContainer()
                try container.encode(word)
            }
        }

        public enum Answer: String, Sendable, Hashable, CaseIterable {
            case offered
            case ignored
            case accepted
            case never
        }

        public static func transition(from status: Status?, on answer: Answer)
            -> Transition<Status?, Answer>
        {
            switch answer {
            case .offered: status == .offered ? .stay : .to(.offered)
            case .ignored: status == nil ? .ignore : .stay
            case .accepted: status == .accepted ? .stay : .to(.accepted)
            case .never: status == .never ? .stay : .to(.never)
            }
        }
    }

    public struct Redirect: Codable, Equatable, Sendable {
        public var chain: String
        public var week: Int

        public init(chain: String, week: Int) {
            self.chain = chain
            self.week = week
        }
    }

    public var version = Observations.currentVersion
    public var focusRoads: [String: Int]?
    public var redirects: [String: Redirect]?
    public var verbsLastUsed: [String: Date]?
    public var addresses: [String: AddressRecord] = [:]
    public var apps: [String: AppRecord] = [:]
    public var verbs: [String: Int] = [:]
    public var hosts: [String: HostRecord] = [:]
    public var selects: [String: SelectRecord] = [:]
    public var transitions: [String: [String: Double]] = [:]
    public var transitionPulls: [String: [String: Double]]?
    public var compositions: [String: [String: Double]]?
    public var breathRecalls: [String: [Int: Int]]?
    var transitionsDecayedAt = Date.distantPast
    var lastApp: String?
    public var launcherAbandons = 0
    public var launcherAbandonTyped = Moments()
    public var epoch = 0
    public var ledger: [LedgerEntry] = []
    public var since = Date.distantPast
    public var updated = Date.distantPast

    public init() {}

    public static func key(_ letters: [String]) -> String {
        letters.map { $0.lowercased() }.joined(separator: " ")
    }

    public static func week(_ date: Date) -> Int {
        Int(date.timeIntervalSince1970 / 604_800)
    }

    public static func daypart(_ date: Date, calendar: Calendar = .current) -> Int {
        let hour = calendar.component(.hour, from: date)
        let weekday = calendar.component(.weekday, from: date)
        let weekend = weekday == 1 || weekday == 7
        return (weekend ? 4 : 0) + min(3, max(0, hour / 6))
    }

    public mutating func apply(_ event: ObservationEvent) {
        let now = event.t
        switch event.kind {
        case .chain:
            guard let letters = event.chain, !letters.isEmpty else { return }
            touch(now)
            let key = Self.key(letters)
            var record = addresses[key] ?? AddressRecord()
            record.firstWeek = record.firstWeek ?? Self.week(now)
            record.completions += 1
            record.lastUsed = now
            record.weeks[Self.week(now), default: 0] += 1
            Self.prune(&record.weeks)
            record.usage.bump(at: now)
            let peeked = event.peeked ?? false
            if peeked {
                record.peeked += 1
            }
            for (pos, gap) in (event.gaps ?? []).enumerated()
                where gap > 0 && gap <= Self.recallCeiling
            {
                let sample = GapSample(log: Foundation.log(gap), pos: pos,
                                       peeked: peeked && pos == 0,
                                       week: Self.week(now), epoch: record.epoch,
                                       ordinal: record.completions)
                if pos == 0 {
                    record.trigger.add(sample.log)
                } else {
                    record.inner.add(sample.log)
                }
                if record.first.count < Self.firstCap {
                    record.first.append(sample)
                }
                record.recent.append(sample)
                if record.recent.count > Self.recentCap {
                    record.recent.removeFirst()
                }
            }
            addresses[key] = record

        case .abandon:
            guard let letters = event.chain, !letters.isEmpty else { return }
            touch(now)
            let key = Self.key(letters)
            var record = addresses[key] ?? AddressRecord()
            record.firstWeek = record.firstWeek ?? Self.week(now)
            record.abandons += 1
            if let hover = event.hover, hover > 0 {
                record.hover.add(Foundation.log(min(hover, Self.recallCeiling)))
            }
            addresses[key] = record

        case .wrongKey:
            touch(now)
            let key = event.chain.map(Self.key) ?? ""
            var record = addresses[key] ?? AddressRecord()
            record.firstWeek = record.firstWeek ?? Self.week(now)
            record.wrongKeys += 1
            if let pressed = event.pressed, !pressed.isEmpty, record.confusion[pressed] != nil || record.confusion.count < Self.confusionCap {
                record.confusion[pressed, default: 0] += 1
            }
            addresses[key] = record

        case .reach:
            guard let routeRaw = event.route, let route = Route(rawValue: routeRaw) else { return }
            let names: [String] = {
                if route == .breath, let apps = event.apps, !apps.isEmpty {
                    return apps.map { $0.lowercased() }.filter { !$0.isEmpty }
                }
                if let name = event.app?.lowercased(), !name.isEmpty {
                    return [name]
                }
                return []
            }()
            guard let name = names.first else { return }
            touch(now)
            if route == .breath {
                let combination = Self.combination(names)
                var recalls = breathRecalls ?? [:]
                var weeks = recalls[combination] ?? [:]
                weeks[Self.week(now), default: 0] += 1
                Self.prune(&weeks)
                recalls[combination] = weeks
                breathRecalls = recalls
            }
            for other in names.dropFirst() {
                var record = apps[other] ?? AppRecord()
                record.firstWeek = record.firstWeek ?? Self.week(now)
                record.breath += 1
                record.lastUsed = now
                record.weeks[Self.week(now), default: 0] += 1
                Self.prune(&record.weeks)
                record.dayparts[Self.daypart(now)] += 1
                record.usage.bump(at: now)
                apps[other] = record
            }
            var record = apps[name] ?? AppRecord()
            record.firstWeek = record.firstWeek ?? Self.week(now)
            switch route {
            case .graph: record.graph += 1
            case .searcher: record.searcher += 1
            case .breath: record.breath += 1
            case .chooser: record.chooser += 1
            case .other: record.other += 1
            }
            record.lastUsed = now
            record.weeks[Self.week(now), default: 0] += 1
            Self.prune(&record.weeks)
            record.dayparts[Self.daypart(now)] += 1
            record.usage.bump(at: now)
            if route == .searcher {
                if let typed = event.typed, typed >= 0 {
                    record.typed.add(Double(typed))
                }
                if let rank = event.rank, rank >= 0 {
                    record.rank.add(Double(rank))
                }
                if let length = event.listLength, length >= 0 {
                    record.listLength.add(Double(length))
                }
                if let seconds = event.openToCommit, seconds > 0 {
                    record.commit.add(Foundation.log(seconds))
                }
                if let seconds = event.openToFirstKey, seconds > 0 {
                    record.firstKey.add(Foundation.log(seconds))
                }
                if let prefix = event.queryPrefix, !prefix.isEmpty, record.prefixes[prefix] != nil || record.prefixes.count < Self.prefixCap {
                    record.prefixes[prefix, default: 0] += 1
                }
            }
            apps[name] = record

        case .launcherAbandon:
            touch(now)
            launcherAbandons += 1
            if let typed = event.typed, typed >= 0 {
                launcherAbandonTyped.add(Double(typed))
            }

        case .verb:
            guard let verb = event.verb, !verb.isEmpty else { return }
            touch(now)
            verbs[verb, default: 0] += 1
            var stamps = verbsLastUsed ?? [:]
            stamps[verb] = now
            verbsLastUsed = stamps

        case .web:
            touch(now)
            guard let host = event.host?.lowercased(), !host.isEmpty else { return }
            var record = hosts[host] ?? HostRecord()
            if hosts[host] == nil && hosts.count >= Self.hostCap {
                if let coldest = hosts.min(by: { $0.value.count < $1.value.count }),
                   coldest.value.count <= 1
                {
                    hosts.removeValue(forKey: coldest.key)
                } else {
                    return
                }
            }
            record.firstWeek = record.firstWeek ?? Self.week(now)
            record.count += 1
            record.lastUsed = now
            record.weeks[Self.week(now), default: 0] += 1
            Self.prune(&record.weeks)
            if let profile = event.profile, !profile.isEmpty {
                record.profiles[profile, default: 0] += 1
            }
            if let source = event.source, !source.isEmpty {
                record.sources[source, default: 0] += 1
            }
            hosts[host] = record

        case .focus:
            guard let app = event.app?.lowercased(), !app.isEmpty else { return }
            touch(now)
            if let road = event.route, !road.isEmpty {
                var roads = focusRoads ?? [:]
                roads[road, default: 0] += 1
                focusRoads = roads
            }
            defer { lastApp = app }
            guard let previous = lastApp, previous != app else { return }
            decayTransitions(to: now)
            if transitions[previous]?[app] == nil {
                let known = Set(transitions.keys).union(transitions.values.flatMap(\.keys))
                let need = (known.contains(app) ? 0 : 1)
                    + (known.contains(previous) ? 0 : 1)
                if need > 0, known.count + need > Self.transitionAppCap {
                    return
                }
            }
            transitions[previous, default: [:]][app, default: 0] += 1
            if event.pulled == true {
                var pulls = transitionPulls ?? [:]
                pulls[previous, default: [:]][app, default: 0] += 1
                transitionPulls = pulls
            } else if event.pulled == false, transitionPulls == nil {
                transitionPulls = [:]
            }

        case .epoch:
            touch(now)
            epoch = max(epoch, event.epoch ?? epoch + 1)
            guard let address = event.address else { return }
            if event.change == "moved" {
                guard let to = event.chain, !to.isEmpty else { return }
                var table = redirects ?? [:]
                table[address] = Redirect(chain: Self.key(to), week: Self.week(now))
                redirects = table
                return
            }
            var record = addresses[address] ?? AddressRecord()
            record.epoch = epoch
            record.first = []
            record.trigger = Moments()
            record.inner = Moments()
            record.peeked = 0
            addresses[address] = record
            if event.change == "added" || event.change == "retargeted" {
                markAdopted(address: address, at: now)
            }

        case .select:
            guard let name = event.app?.lowercased(), !name.isEmpty,
                  let action = event.action else { return }
            touch(now)
            var record = selects[name] ?? SelectRecord()
            if action == "completed" {
                record.completed += 1
            } else {
                record.abandoned += 1
            }
            if event.source == "ocr" {
                record.ocr += 1
            } else {
                record.ax += 1
            }
            if event.row == "native" || event.row == "grounded" {
                record.native += 1
            }
            if event.row == "held" {
                record.held += 1
            }
            if event.pointerOn == false {
                record.pointerOff = (record.pointerOff ?? 0) + 1
                if action != "completed" {
                    record.pointerOffAbandoned = (record.pointerOffAbandoned ?? 0) + 1
                }
            }
            if let typed = event.typed, typed >= 0 {
                record.typed.add(Double(typed))
            }
            if let seconds = event.seconds, seconds > 0, seconds < 120 {
                record.seconds.add(seconds)
            }
            if let matches = event.listLength, matches >= 0 {
                record.matches.add(Double(matches))
            }
            record.weeks[Self.week(now), default: 0] += 1
            Self.prune(&record.weeks)
            record.usage.bump(at: now)
            record.lastUsed = now
            selects[name] = record

        case .compose:
            guard let arrival = event.app?.lowercased(), !arrival.isEmpty,
                  let others = event.apps else { return }
            touch(now)
            decayTransitions(to: now)
            var table = compositions ?? [:]
            for other in others.map({ $0.lowercased() }) where !other.isEmpty && other != arrival {
                let (a, b) = arrival < other ? (arrival, other) : (other, arrival)
                if table[a]?[b] == nil {
                    let known = Set(table.keys).union(table.values.flatMap(\.keys))
                    let need = (known.contains(a) ? 0 : 1) + (known.contains(b) ? 0 : 1)
                    if need > 0, known.count + need > Self.transitionAppCap {
                        continue
                    }
                }
                table[a, default: [:]][b, default: 0] += 1
            }
            compositions = table

        case .meeting:
            touch(now)

        case .pulse, .window, .latency, .clicks, .draft, .paste, .scroll, .era, .blind, .editor, .voice:
            touch(now)

        case .coach:
            touch(now)
            guard let action = event.action.flatMap(LedgerEntry.Answer.init(rawValue:)), let kind = event.rec,
                  let target = event.app else { return }
            let id = "\(kind):\(target)"
            let week = Self.week(now)
            let existing = ledger.firstIndex { $0.id == id }
            let status: LedgerEntry.Status
            switch LedgerEntry.transition(from: existing.map { ledger[$0].status }, on: action) {
            case let .to(.some(next), _): status = next
            case .stay: guard let existing else { return }; status = ledger[existing].status
            case .to(.none, _), .ignore, .invalid: return
            }
            var entry = existing.map { ledger[$0] } ?? LedgerEntry(
                id: id, kind: kind, target: target, chain: event.address,
                predictedSecondsPerWeek: event.seconds ?? 0,
                firstOfferedWeek: week, lastOfferedWeek: week, offers: 0,
                status: status,
            )
            entry.status = status
            switch action {
            case .offered:
                entry.offers += 1
                entry.lastOfferedWeek = week
                entry.lastOfferedAt = now
                entry.lastShowingStood = false
                if let seconds = event.seconds {
                    entry.predictedSecondsPerWeek = seconds
                }
                if let chain = event.address {
                    entry.chain = chain
                }
            case .ignored:
                entry.lastShowingStood = true
                entry.ignores = (entry.ignores ?? 0) + 1
            case .accepted:
                entry.acceptedWeek = week
                entry.lastAnsweredAt = now
            case .never:
                entry.neverWeek = week
                entry.lastAnsweredAt = now
            }
            if let existing {
                ledger.remove(at: existing)
            }
            ledger.append(entry)
            if ledger.count > Self.ledgerCap {
                ledger.removeFirst(ledger.count - Self.ledgerCap)
            }
        }
    }

    public static func rebuild(from events: [ObservationEvent]) -> Observations {
        var observations = Observations()
        for event in events {
            observations.apply(event)
        }
        return observations
    }

    private mutating func markAdopted(address: String, at now: Date) {
        for index in ledger.indices
            where ledger[index].adoptedWeek == nil && ledger[index].status == .offered
            && (ledger[index].chain == address || ledger[index].target == address)
        {
            ledger[index].adoptedWeek = Self.week(now)
        }
    }

    public func fluency(_ letters: [String], pos: Int? = nil, minimumSamples: Int = 5)
        -> (median: TimeInterval, samples: Int)?
    {
        guard let record = addresses[Self.key(letters)] else { return nil }
        let samples = record.recent.filter { pos == nil || $0.pos == pos }
        guard samples.count >= minimumSamples,
              let median = Self.median(samples.map(\.log)) else { return nil }
        return (exp(median), samples.count)
    }

    public func blindRate(_ letters: [String], minimumSamples: Int = 5) -> Double? {
        guard let record = addresses[Self.key(letters)],
              record.completions >= minimumSamples else { return nil }
        return 1 - Double(record.peeked) / Double(record.completions)
    }

    public func abandonRate(prefix: [String], minimumEvents: Int = 5) -> Double? {
        let key = Self.key(prefix)
        var completions = 0
        var abandons = 0
        for (address, record) in addresses
            where address == key || address.hasPrefix(key.isEmpty ? "" : key + " ")
        {
            completions += record.completions
            abandons += record.abandons
        }
        let total = completions + abandons
        guard total >= minimumEvents else { return nil }
        return Double(abandons) / Double(total)
    }

    public func composed(_ one: String, _ two: String) -> Double? {
        guard let table = compositions else { return nil }
        let a = one.lowercased(), b = two.lowercased()
        let (x, y) = a < b ? (a, b) : (b, a)
        return table[x]?[y] ?? 0
    }

    public func breathRecalls(holding apps: [String], sinceWeek week: Int) -> Int {
        let wanted = Set(apps.map { $0.lowercased() })
        var total = 0
        for (combination, weeks) in breathRecalls ?? [:] {
            let held = Set(combination.components(separatedBy: " + "))
            guard wanted.isSubset(of: held) else { continue }
            total += weeks.filter { $0.key >= week }.values.reduce(0, +)
        }
        return total
    }

    public static func combination(_ apps: [String]) -> String {
        Set(apps.map { $0.lowercased() }).subtracting([""]).sorted().joined(separator: " + ")
    }

    public func routeShare(_ app: String, minimumReaches: Int = 5) -> Double? {
        guard let record = apps[app.lowercased()], record.reaches >= minimumReaches else {
            return nil
        }
        return Double(record.searcher) / Double(record.reaches)
    }

    public func launcherSeconds(_ app: String) -> Double? {
        guard let mean = apps[app.lowercased()]?.commit.mean else { return nil }
        return exp(mean)
    }

    public func medianTyped(_ app: String) -> Int? {
        guard let mean = apps[app.lowercased()]?.typed.mean else { return nil }
        return Int(mean.rounded())
    }

    public func activeWeeks(address letters: [String]) -> Int {
        addresses[Self.key(letters)]?.weeks.values.filter { $0 > 0 }.count ?? 0
    }

    public func activeWeeks(app: String) -> Int {
        apps[app.lowercased()]?.weeks.values.filter { $0 > 0 }.count ?? 0
    }

    static func observedWeeks(firstWeek: Int?, weeks: [Int: Int], now: Date) -> Int {
        if let firstWeek {
            return max(1, week(now) - firstWeek + 1)
        }
        return max(1, weeks.values.filter { $0 > 0 }.count)
    }

    public func observedWeeks(address letters: [String], now: Date = Moment.now.date) -> Int {
        observedWeeks(addressKey: Self.key(letters), now: now)
    }

    public func observedWeeks(addressKey: String, now: Date = Moment.now.date) -> Int {
        let record = addresses[addressKey]
        return Self.observedWeeks(firstWeek: record?.firstWeek,
                                  weeks: record?.weeks ?? [:], now: now)
    }

    public func observedWeeks(app: String, now: Date = Moment.now.date) -> Int {
        let record = apps[app.lowercased()]
        return Self.observedWeeks(firstWeek: record?.firstWeek,
                                  weeks: record?.weeks ?? [:], now: now)
    }

    public func observedWeeks(host: String, now: Date = Moment.now.date) -> Int {
        let record = hosts[host]
        return Self.observedWeeks(firstWeek: record?.firstWeek,
                                  weeks: record?.weeks ?? [:], now: now)
    }

    public func typicalPause(minimumSamples: Int = 5) -> TimeInterval? {
        let medians = addresses.values.compactMap { record -> Double? in
            let samples = record.recent.filter { $0.pos == 0 }
            guard samples.count >= minimumSamples else { return nil }
            return Self.median(samples.map(\.log))
        }
        return Self.median(medians).map(exp)
    }

    public func unused(among bound: [[String]]) -> [[String]] {
        bound.filter { (addresses[Self.key($0)]?.completions ?? 0) == 0 }
    }

    private mutating func touch(_ now: Date) {
        if since == .distantPast {
            since = now
        }
        updated = now
    }

    private mutating func decayTransitions(to now: Date) {
        guard transitionsDecayedAt != .distantPast else { transitionsDecayedAt = now; return }
        let weeks = now.timeIntervalSince(transitionsDecayedAt) / 604_800
        guard weeks > 0 else { return }
        let factor = pow(0.5, weeks)
        guard factor < 0.999 else { return }
        for (from, row) in transitions {
            var decayed = row.mapValues { $0 * factor }
            decayed = decayed.filter { $0.value > 0.01 }
            if decayed.isEmpty {
                transitions.removeValue(forKey: from)
            } else {
                transitions[from] = decayed
            }
        }
        if let pulls = transitionPulls {
            var kept: [String: [String: Double]] = [:]
            for (from, row) in pulls {
                let decayed = row.mapValues { $0 * factor }.filter { $0.value > 0.01 }
                if !decayed.isEmpty {
                    kept[from] = decayed
                }
            }
            transitionPulls = kept
        }
        if let table = compositions {
            var kept: [String: [String: Double]] = [:]
            for (from, row) in table {
                let decayed = row.mapValues { $0 * factor }.filter { $0.value > 0.01 }
                if !decayed.isEmpty {
                    kept[from] = decayed
                }
            }
            compositions = kept
        }
        transitionsDecayedAt = now
    }

    private static func prune(_ weeks: inout [Int: Int]) {
        guard weeks.count > weekCap else { return }
        for key in weeks.keys.sorted().prefix(weeks.count - weekCap) {
            weeks.removeValue(forKey: key)
        }
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }
}
