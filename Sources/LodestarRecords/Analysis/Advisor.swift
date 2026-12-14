import Foundation
import LodestarCore
import Stoic
import StoicTime

public enum ConfigEdit: Codable, Equatable {
    case bindTarget(chain: [String], target: String)
    case removeChain(chain: [String])
    case supersede(old: [String], new: [String], target: String)
    case addRoute(pattern: String, profileKey: String)
    case enableMeetings
    case closeRoad(app: String, chain: [String])
    case composeBreath(apps: [String], path: String)
}

public struct Recommendation: Codable, Equatable {
    public enum Kind: String, Codable {
        case bind
        case rebind
        case shorten
        case flatten
        case retire
        case nudge
        case breath
        case route
        case meetings
        case dormant

        public var supersedes: Bool {
            self == .shorten || self == .rebind || self == .flatten
        }
    }

    public var kind: Kind
    public var target: String
    public var detail: String
    public var secondsPerWeek: Double
    public var probability: Double
    public var evidence: [String]
    public var display: String?
    public var edit: ConfigEdit?

    public init(kind: Kind, target: String, detail: String, secondsPerWeek: Double,
                probability: Double, evidence: [String], display: String? = nil,
                edit: ConfigEdit? = nil)
    {
        self.kind = kind
        self.target = target
        self.detail = detail
        self.secondsPerWeek = secondsPerWeek
        self.probability = probability
        self.evidence = evidence
        self.display = display
        self.edit = edit
    }
}

public enum Advisor {
    public struct Leaf {
        public let chain: [String]
        public let label: String
        public let value: String

        public init(chain: [String], label: String, value: String) {
            self.chain = chain
            self.label = label
            self.value = value
        }
    }

    public struct Context {
        public var observations: Observations
        public var events: [ObservationEvent]
        public var leaves: [Leaf]
        public var webRoutes: [String: String]
        public var profileKeys: [String: String]
        public var meetingsEnabled: Bool
        public var breathPaths: [String]
        public var breaths: [Breath]
        public var disabledGestures: Set<String>
        public var now: Date

        public init(observations: Observations, events: [ObservationEvent],
                    leaves: [Leaf],
                    webRoutes: [String: String] = [:],
                    profileKeys: [String: String] = [:],
                    meetingsEnabled: Bool = false,
                    breathPaths: [String] = [],
                    breaths: [Breath] = [],
                    disabledGestures: Set<String> = [], now: Date = Moment.now.date)
        {
            self.observations = observations
            self.events = events
            self.leaves = leaves
            self.webRoutes = webRoutes
            self.profileKeys = profileKeys
            self.meetingsEnabled = meetingsEnabled
            self.breathPaths = breathPaths
            self.breaths = breaths
            self.disabledGestures = disabledGestures
            self.now = now
        }
    }

    public struct Breath: Equatable {
        public var path: String
        public var apps: [String]
        public init(path: String, apps: [String]) {
            self.path = path
            self.apps = apps.map { $0.lowercased() }
        }

        public func holds(_ pair: [String]) -> Bool {
            Set(apps).isSuperset(of: pair.map { $0.lowercased() })
        }
    }

    static let horizonWeeks = 26
    static let horizonHalfLife = 12.0
    static let probabilityGate = 0.9

    /// hashValue is randomized per process; FNV-1a keeps the Monte Carlo seed the same on every run.
    static func seed(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    struct Random {
        private var state: UInt64
        init(seed: UInt64 = 0x5_DEEC_E66D) {
            state = seed
        }

        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }

        mutating func normal(mean: Double, sd: Double) -> Double {
            let u1 = max(1e-12, next())
            let u2 = next()
            return mean + sd * (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
        }
    }

    struct Candidate {
        let rec: Recommendation
        let p: Double?
        let offerable: Bool
    }

    public static func recommend(_ context: Context) -> [Recommendation] {
        let o = context.observations
        let latency = LatencyModel.fit(samples: LatencyModel.samples(from: context.events))
        let curve = LearningCurve.fit(observations: o)
        let learningCost = curve?.typicalLearningCost() ?? 60

        var candidates: [Candidate] = []
        candidates += bindCandidates(context, latency: latency, learningCost: learningCost)
        candidates += rebindCandidates(context)
        candidates += shortenCandidates(context, latency: latency, learningCost: learningCost)
        candidates += flattenCandidates(context, latency: latency, learningCost: learningCost)
        candidates += retireCandidates(context)
        candidates += nudgeCandidates(context, latency: latency)
        candidates += breathCandidates(context)
        candidates += routeCandidates(context)
        candidates += meetingsCandidates(context)
        candidates += dormantCandidates(context)

        let tested = candidates.indices.filter { candidates[$0].p != nil }
        let surviving = Maths.benjaminiHochberg(
            tested.map { candidates[$0].p! }, q: 0.1,
        )
        let cleared = Set(surviving.map { tested[$0] })
        return candidates.indices
            .filter { candidates[$0].offerable
                && (candidates[$0].p == nil || cleared.contains($0))
            }
            .map { candidates[$0].rec }
            .sorted { $0.secondsPerWeek * $0.probability > $1.secondsPerWeek * $1.probability }
    }

    static let gestureVerbs: [String: String] = [
        "launcher": "launcher", "web-bar": "web", "commands": "menu", "draft": "draft",
        "scroll": "scroll", "hints": "hints", "maximize": "maximize", "index-jump": "index",
        "flip-orientation": "orientation", "layout-undo": "undo", "display-move": "displays",
        "select": "select",
    ]

    public static let dormantDays = 90

    public static func dormantGestures(_ observations: Observations, disabled: Set<String>,
                                       now: Date) -> [(name: String, days: Int)]
    {
        guard observations.since != .distantPast else { return [] }
        var out: [(name: String, days: Int)] = []
        for verb in Gestures.roster {
            guard let counted = gestureVerbs[verb.name], !disabled.contains(verb.name) else { continue }
            let last = observations.verbsLastUsed?[counted] ?? observations.since
            let days = Int(now.timeIntervalSince(last) / 86400)
            if days >= dormantDays {
                out.append((verb.name, days))
            }
        }
        return out.sorted { $0.days > $1.days || ($0.days == $1.days && $0.name < $1.name) }
    }

    static func dormantCandidates(_ context: Context) -> [Candidate] {
        let about = Dictionary(uniqueKeysWithValues: Gestures.roster.map { ($0.name, $0.about) })
        return dormantGestures(context.observations, disabled: context.disabledGestures,
                               now: context.now).map { item in
            Candidate(rec: Recommendation(
                kind: .dormant, target: item.name,
                detail: "\(about[item.name] ?? item.name) has not fired in \(item.days) days"
                    + " · gestures.\(item.name) false gives its keys back to the app",
                secondsPerWeek: 0, probability: 1,
                evidence: ["quiet for \(item.days) days"],
                edit: nil,
            ), p: nil, offerable: true)
        }
    }

    static let reservedLetters: Set<String> = Gestures.reservedLetters

    static func freeLetters(_ context: Context) -> Set<String> {
        let taken = Set(context.leaves.compactMap(\.chain.first))
        let alphabet = "abcdefghijklmnopqrstuvwxyz".map(String.init)
        return Set(alphabet).subtracting(taken).subtracting(reservedLetters)
    }

    static func chainFree(_ proposed: [String], leaves: [Leaf],
                          ignoring: [String]? = nil) -> Bool
    {
        guard let first = proposed.first, !reservedLetters.contains(first) else {
            return false
        }
        let key = Observations.key(proposed)
        for leaf in leaves {
            if let ignoring, leaf.chain == ignoring {
                continue
            }
            let bound = Observations.key(leaf.chain)
            if bound == key || bound.hasPrefix(key + " ") || key.hasPrefix(bound + " ") {
                return false
            }
        }
        return true
    }

    static func addressedNames(_ leaves: [Leaf]) -> Set<String> {
        var names = Set(leaves.map { $0.label.lowercased() })
        for leaf in leaves {
            if let profile = BrowserProfile.parse(reference: leaf.value) {
                names.insert(profile.browser.appName.lowercased())
            }
        }
        return names
    }

    static func mnemonicLetters(app: String, record: Observations.AppRecord?) -> [String] {
        var letters: [String] = []
        for word in app.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            if let first = word.first(where: { $0.isLetter }) {
                letters.append(String(first))
            }
        }
        if let prefixes = record?.prefixes {
            for (prefix, _) in prefixes.sorted(by: { $0.value > $1.value }) {
                if let first = prefix.first(where: { $0.isLetter }) {
                    letters.append(String(first))
                }
            }
        }
        var seen = Set<String>()
        return letters.filter { seen.insert($0).inserted }
    }

    static let reachOrderedLetters: [String] =
        "asdfghjklqwertyuiopzxcvbnm".map(String.init)

    static func promotionSlot(app: String, record: Observations.AppRecord?,
                              free: Set<String>) -> String?
    {
        (mnemonicLetters(app: app, record: record) + reachOrderedLetters)
            .first(where: { free.contains($0) })
    }

    static func netBenefit(perUseSavedMean: Double, perUseSavedSD: Double,
                           usesPerWeek: Double, usesPerWeekSE: Double,
                           oneOffCost: Double, seed: UInt64)
        -> (secondsPerWeek: Double, probability: Double)
    {
        var rng = Random(seed: seed)
        let horizon = (0 ..< horizonWeeks).reduce(0.0) {
            $0 + pow(0.5, Double($1) / horizonHalfLife)
        }
        var wins = 0
        let draws = 400
        for _ in 0 ..< draws {
            let saved = rng.normal(mean: perUseSavedMean, sd: perUseSavedSD)
            let uses = max(0, rng.normal(mean: usesPerWeek, sd: usesPerWeekSE))
            if saved * uses * horizon - oneOffCost > 0 {
                wins += 1
            }
        }
        let weekly = perUseSavedMean * usesPerWeek - oneOffCost / horizon
        return (weekly, Double(wins) / Double(draws))
    }

    static func meetingsCandidates(_ context: Context) -> [Candidate] {
        guard !context.meetingsEnabled else { return [] }
        var stamps: [Date] = []
        for event in context.events {
            switch event.kind {
            case .web:
                if let host = event.host, Meetings.isMeetingHost(host) {
                    stamps.append(event.t)
                }
            case .focus:
                if let app = event.app, Meetings.meetingApps.contains(app) {
                    stamps.append(event.t)
                }
            default:
                continue
            }
        }
        var joins: [Date] = []
        var previous: Date?
        for stamp in stamps.sorted() {
            defer { previous = stamp }
            if let previous, stamp.timeIntervalSince(previous) < 1800 {
                continue
            }
            joins.append(stamp)
        }
        var byWeek: [Int: Int] = [:]
        for join in joins {
            byWeek[Observations.week(join), default: 0] += 1
        }
        guard let first = byWeek.keys.min() else { return [] }
        let current = Observations.week(context.now)
        guard current >= first else { return [] }
        let counts = (first ... current).map { byWeek[$0] ?? 0 }
        guard let demand = Demand.fit(weeklyCounts: counts),
              demand.perWeek >= 1, demand.weeks >= 2 else { return [] }
        let value = netBenefit(perUseSavedMean: 20, perUseSavedSD: 8,
                               usesPerWeek: demand.perWeek, usesPerWeekSE: demand.se,
                               oneOffCost: 120, seed: seed("meetings"))
        let weekly = Int(demand.perWeek.rounded())
        return [Candidate(rec: Recommendation(
                kind: .meetings, target: "meetings",
                detail: "about \(weekly) meeting\(weekly == 1 ? "" : "s") a week joined by hand",
                secondsPerWeek: value.secondsPerWeek,
                probability: value.probability,
                evidence: [
                    "\(joins.count) manual joins across \(demand.weeks) week\(demand.weeks == 1 ? "" : "s")",
                    "per-join saving is a prior (20s), not a measurement",
                    "one-off cost priced as the permission flow (120s)",
                ],
                display: "meetings at the door",
                edit: .enableMeetings,
            ), p: 1 - value.probability,
            offerable: value.probability >= probabilityGate)]
    }

    static func bindCandidates(_ context: Context, latency: LatencyModel?,
                               learningCost: Double) -> [Candidate]
    {
        let o = context.observations
        let addressed = addressedNames(context.leaves)
        let free = freeLetters(context)
        let searcherWeeks = Demand.weeklySearcherCountsByApp(events: context.events)
        var out: [Candidate] = []
        for (app, record) in o.apps where !addressed.contains(app) {
            guard record.searcher >= 8, o.activeWeeks(app: app) >= 2,
                  let launcherMean = record.commit.mean else { continue }
            let counts = Demand.series(byWeek: searcherWeeks[app] ?? [:], now: context.now)
            guard let demand = Demand.fit(weeklyCounts: counts), demand.perWeek > 0, let slot = mnemonicLetters(app: app, record: record).first(where: {
                free.contains($0)
            }) else { continue }
            let launcherSeconds = exp(launcherMean)
            let chainSeconds = latency?.chainSeconds([slot]) ?? 0.6
            let saved = launcherSeconds - chainSeconds
            guard saved > 0 else { continue }
            let launcherSD = launcherSeconds * (record.commit.se ?? 0.5)
            let value = netBenefit(perUseSavedMean: saved,
                                   perUseSavedSD: max(0.1, launcherSD),
                                   usesPerWeek: demand.perWeek, usesPerWeekSE: demand.se,
                                   oneOffCost: learningCost,
                                   seed: seed(app))
            out.append(Candidate(rec: Recommendation(
                    kind: .bind, target: app,
                    detail: "\(app) is searched \(String(format: "%.1f", demand.perWeek))×/week"
                        + " with no address · lode \(slot) would pay for itself",
                    secondsPerWeek: value.secondsPerWeek, probability: value.probability,
                    evidence: [
                        "\(record.searcher) launcher reaches across \(o.observedWeeks(app: app, now: context.now)) weeks",
                        String(format: "launcher costs %.2fs; lode %@ predicted %.2fs",
                               launcherSeconds, slot, chainSeconds),
                        String(format: "learning bill ≈ %.0fs, from your own curves", learningCost),
                    ], edit: .bindTarget(chain: [slot], target: app),
                ), p: 1 - value.probability,
                offerable: value.probability >= probabilityGate))
        }
        return out
    }

    static func rebindCandidates(_ context: Context) -> [Candidate] {
        let o = context.observations
        let recoveries = rebindRecoveries(context.events)
        var out: [Candidate] = []
        for (key, record) in o.addresses {
            guard record.wrongKeys >= 5,
                  let (letter, count) = record.confusion.max(by: { $0.value < $1.value })
            else { continue }
            let share = Double(count) / Double(record.wrongKeys)
            let lower = Maths.wilsonLower(successes: count, trials: record.wrongKeys)
            let p = Maths.binomialTail(atLeast: count, n: record.wrongKeys, p: 0.25)
            let shown = key.isEmpty
                ? "lode"
                : "lode " + key.split(separator: " ")
                .joined(separator: " ")
            let weeks = o.observedWeeks(addressKey: key, now: context.now)
            let weekly = Double(record.wrongKeys) / Double(weeks) * 1.5
            var detail = "at \(shown) your hand keeps pressing \(letter) · "
                + "the name in your head disagrees with the graph"
            var evidence = ["\(count) of \(record.wrongKeys) wrong keys were "
                + letter]
            var edit: ConfigEdit?
            var display: String?
            let prefix = key.isEmpty ? [] : key.split(separator: " ").map(String.init)
            let proposed = prefix + [letter]
            if let resolved = dominantRecovery(recoveries["\(key)|\(letter)"],
                                               context: context, proposed: proposed)
            {
                edit = resolved.edit
                display = resolved.label
                let shownNew = proposed.joined(separator: " ")
                detail = "your hand keeps pressing lode \(shownNew) for \(resolved.label) · "
                    + "the graph could agree with it"
                evidence.append(resolved.evidence)
            }
            out.append(Candidate(rec: Recommendation(
                    kind: .rebind, target: key.isEmpty ? "lode" : key,
                    detail: detail,
                    secondsPerWeek: weekly, probability: lower,
                    evidence: evidence, display: display, edit: edit,
                ), p: p,
                offerable: share >= 0.6 && lower > 0.4))
        }
        return out
    }

    private static func chronological(_ events: [ObservationEvent]) -> [ObservationEvent] {
        guard events.count > 1 else { return events }
        for i in 1 ..< events.count where events[i].t < events[i - 1].t {
            return events.sorted { $0.t < $1.t }
        }
        return events
    }

    static func rebindRecoveries(_ events: [ObservationEvent]) -> [String: [String: Int]] {
        var out: [String: [String: Int]] = [:]
        let ordered = chronological(events)
        for (index, event) in ordered.enumerated() where event.kind == .wrongKey {
            guard let pressed = event.pressed else { continue }
            let prefix = event.chain.map(Observations.key) ?? ""
            for follower in ordered.dropFirst(index + 1) {
                guard follower.t.timeIntervalSince(event.t) <= 10 else { break }
                if follower.kind == .chain, let chain = follower.chain {
                    let winner = "chain:\(Observations.key(chain))"
                    out["\(prefix)|\(pressed)", default: [:]][winner, default: 0] += 1
                    break
                }
                if follower.kind == .reach, follower.route == "searcher",
                   let app = follower.app
                {
                    out["\(prefix)|\(pressed)", default: [:]]["app:\(app)", default: 0] += 1
                    break
                }
            }
        }
        return out
    }

    private static func dominantRecovery(_ tally: [String: Int]?, context: Context,
                                         proposed: [String])
        -> (edit: ConfigEdit, label: String, evidence: String)?
    {
        guard let tally, !tally.isEmpty else { return nil }
        let total = tally.values.reduce(0, +)
        guard total >= 3,
              let (winner, count) = tally.max(by: { $0.value < $1.value }),
              Double(count) / Double(total) >= 0.6 else { return nil }
        if winner.hasPrefix("chain:") {
            let key = String(winner.dropFirst(6))
            guard let leaf = context.leaves.first(where: {
                      Observations.key($0.chain) == key
                  }), leaf.chain != proposed,
                  chainFree(proposed, leaves: context.leaves, ignoring: leaf.chain)
            else { return nil }
            return (.supersede(old: leaf.chain, new: proposed, target: leaf.value),
                    leaf.label,
                    "\(count) of \(total) stumbles ended at \(leaf.label)")
        }
        let app = String(winner.dropFirst(4))
        if let leaf = context.leaves
            .filter({ $0.label.lowercased() == app })
            .min(by: { $0.chain.count < $1.chain.count })
        {
            guard leaf.chain != proposed,
                  chainFree(proposed, leaves: context.leaves, ignoring: leaf.chain)
            else { return nil }
            return (.supersede(old: leaf.chain, new: proposed, target: leaf.value),
                    leaf.label,
                    "\(count) of \(total) stumbles ended at \(leaf.label)")
        }
        guard chainFree(proposed, leaves: context.leaves) else { return nil }
        return (.bindTarget(chain: proposed, target: app), app,
                "\(count) of \(total) stumbles ended at \(app) via the launcher")
    }

    static func shortenCandidates(_ context: Context, latency: LatencyModel?,
                                  learningCost: Double) -> [Candidate]
    {
        let o = context.observations
        let free = freeLetters(context)
        var out: [Candidate] = []
        for leaf in context.leaves where leaf.chain.count >= 2 {
            let key = Observations.key(leaf.chain)
            guard let record = o.addresses[key], record.completions >= 20,
                  let latency else { continue }
            let weeks = Double(o.observedWeeks(address: leaf.chain, now: context.now))
            let weekly = Double(record.completions) / weeks
            guard weekly >= 3, let slot = promotionSlot(app: leaf.label,
                                                        record: o.apps[leaf.label.lowercased()],
                                                        free: free) else { continue }
            let current = latency.chainSeconds(leaf.chain, address: key)
            let proposed = latency.chainSeconds([slot])
            let saved = current - proposed
            guard saved > 0.05 else { continue }
            let currentSD = current * latency.residualSD
                / Double(max(1, record.completions)).squareRoot()
            let proposedSD = proposed * latency.residualSD
            let savedSD = (currentSD * currentSD + proposedSD * proposedSD).squareRoot()
            let value = netBenefit(perUseSavedMean: saved, perUseSavedSD: savedSD,
                                   usesPerWeek: weekly,
                                   usesPerWeekSE: (weekly / weeks).squareRoot(),
                                   oneOffCost: learningCost,
                                   seed: seed(key))
            let shown = "lode " + leaf.chain.joined(separator: " ")
            out.append(Candidate(rec: Recommendation(
                    kind: .shorten, target: key,
                    detail: "\(shown) fires \(Int(weekly))×/week · it has earned "
                        + "lode \(slot)",
                    secondsPerWeek: value.secondsPerWeek, probability: value.probability,
                    evidence: [String(format: "%.2fs now vs %.2fs shortened, %d completions",
                                      current, proposed, record.completions)],
                    display: leaf.label,
                    edit: .supersede(old: leaf.chain, new: [slot], target: leaf.value),
                ),
                p: 1 - value.probability,
                offerable: value.probability >= probabilityGate))
        }
        return out
    }

    static let flattenRecoverySeconds = 1.5

    static func flattenCandidates(_ context: Context, latency: LatencyModel?,
                                  learningCost: Double) -> [Candidate]
    {
        let o = context.observations
        guard let latency else { return [] }
        let free = freeLetters(context)
        var out: [Candidate] = []
        for leaf in context.leaves where leaf.chain.count >= 2 {
            let key = Observations.key(leaf.chain)
            guard let record = o.addresses[key], record.completions >= 10 else { continue }
            var failures = Double(record.wrongKeys + record.abandons)
            for depth in 1 ..< leaf.chain.count {
                let prefixKey = Observations.key(Array(leaf.chain.prefix(depth)))
                guard let prefix = o.addresses[prefixKey],
                      prefix.wrongKeys + prefix.abandons > 0 else { continue }
                var subtree = 0
                for (address, entry) in o.addresses
                    where address == prefixKey || address.hasPrefix(prefixKey + " ")
                {
                    subtree += entry.completions
                }
                guard subtree > 0 else { continue }
                failures += Double(prefix.wrongKeys + prefix.abandons)
                    * Double(record.completions) / Double(subtree)
            }
            let failed = Int(failures.rounded())
            let attempts = record.completions + failed
            guard failed > 0, attempts >= 20 else { continue }
            let rate = Double(failed) / Double(attempts)
            let p = Maths.binomialTail(atLeast: failed, n: attempts, p: 0.02)
            let lower = Maths.wilsonLower(successes: failed, trials: attempts)
            let weeks = Double(o.observedWeeks(addressKey: key, now: context.now))
            let weekly = Double(attempts) / weeks
            let slot = promotionSlot(app: leaf.label,
                                     record: o.apps[leaf.label.lowercased()],
                                     free: free)
            let current = latency.chainSeconds(leaf.chain, address: key)
            let proposed = latency.chainSeconds([slot ?? "j"])
            let saved = max(0, current - proposed) + rate * Self.flattenRecoverySeconds
            let currentSD = current * latency.residualSD
                / Double(max(1, record.completions)).squareRoot()
            let proposedSD = proposed * latency.residualSD
            let savedSD = (currentSD * currentSD + proposedSD * proposedSD).squareRoot()
            let value = netBenefit(perUseSavedMean: saved, perUseSavedSD: savedSD,
                                   usesPerWeek: weekly,
                                   usesPerWeekSE: (weekly / weeks).squareRoot(),
                                   oneOffCost: learningCost,
                                   seed: seed("flatten " + key))
            let shown = "lode " + leaf.chain.joined(separator: " ")
            let detail = if let slot {
                "\(shown) misfires \(Int((rate * 100).rounded()))% of its starts · "
                    + "lode \(slot) would end the stumbles"
            } else {
                "\(shown) misfires \(Int((rate * 100).rounded()))% of its starts · "
                    + "no letter is free to move it to"
            }
            out.append(Candidate(rec: Recommendation(
                    kind: .flatten, target: key,
                    detail: detail,
                    secondsPerWeek: value.secondsPerWeek, probability: value.probability,
                    evidence: [
                        "\(failed) failed starts across \(attempts), with the prefix's share counted",
                        String(format: "%.2fs now vs %.2fs at a bare key", current, proposed),
                    ],
                    display: leaf.label,
                    edit: slot.map { .supersede(old: leaf.chain, new: [$0], target: leaf.value) },
                ),
                p: p,
                offerable: rate >= 0.08 && lower > 0.04
                    && value.probability >= probabilityGate))
        }
        return out
    }

    static func retireCandidates(_ context: Context) -> [Candidate] {
        let o = context.observations
        guard o.since != .distantPast,
              context.now.timeIntervalSince(o.since) >= 28 * 86400 else { return [] }
        var addedAt: [String: Date] = [:]
        for event in context.events where event.kind == .epoch {
            guard let address = event.address,
                  event.change == "added" || event.change == "retargeted" else { continue }
            addedAt[address] = event.t
        }
        return o.unused(among: context.leaves.map(\.chain)).compactMap { chain in
            guard !chain.isEmpty else { return nil }
            let key = Observations.key(chain)
            if let added = addedAt[key],
               context.now.timeIntervalSince(added) < 28 * 86400
            {
                return nil
            }
            let shown = "lode " + chain.joined(separator: " ")
            return Candidate(rec: Recommendation(
                kind: .retire, target: key,
                detail: "\(shown) has never been typed · a letter spent on nothing",
                secondsPerWeek: 0, probability: 0.95,
                evidence: ["four weeks of observation, zero completions"],
                edit: .removeChain(chain: chain),
            ), p: nil, offerable: true)
        }
    }

    static func nudgeCandidates(_ context: Context, latency: LatencyModel?)
        -> [Candidate]
    {
        let o = context.observations
        var out: [Candidate] = []
        var rescues: [String: [String: Int]] = [:]
        let ordered = chronological(context.events)
        for (index, event) in ordered.enumerated() where event.kind == .abandon {
            guard let prefix = event.chain else { continue }
            for follower in ordered.dropFirst(index + 1) {
                guard follower.t.timeIntervalSince(event.t) <= 10 else { break }
                if follower.kind == .reach, follower.route == "searcher",
                   let reached = follower.app
                {
                    rescues[Observations.key(prefix), default: [:]][reached, default: 0] += 1
                    break
                }
            }
        }
        for leaf in context.leaves {
            let app = leaf.label.lowercased()
            guard let record = o.apps[app], record.reaches >= 10,
                  let share = o.routeShare(app),
                  let launcherSeconds = o.launcherSeconds(app) else { continue }
            let key = Observations.key(leaf.chain)
            let chainSeconds = latency?.chainSeconds(leaf.chain, address: key) ?? 0.8
            let saved = launcherSeconds - chainSeconds
            guard saved > 0 else { continue }
            let weekly = Double(record.searcher)
                / Double(o.observedWeeks(app: app, now: context.now))
            let lower = Maths.wilsonLower(successes: record.searcher, trials: record.reaches)
            let p = Maths.binomialTail(atLeast: record.searcher, n: record.reaches, p: 0.5)
            let shown = "lode " + leaf.chain.joined(separator: " ")
            var evidence = [String(format: "%d%% of %d reaches went through the launcher",
                                   Int(share * 100), record.reaches)]
            let rescued = (1 ... leaf.chain.count)
                .map { Observations.key(Array(leaf.chain.prefix($0))) }
                .compactMap { rescues[$0]?[app] }
                .reduce(0, +)
            if rescued > 0 {
                evidence.append("\(rescued) abandoned chains were rescued by the launcher")
            }
            out.append(Candidate(rec: Recommendation(
                    kind: .nudge, target: app,
                    detail: "\(app) has \(shown) and you search for it anyway · "
                        + String(format: "each search pays %.1fs over the chain", saved),
                    secondsPerWeek: saved * weekly, probability: lower,
                    evidence: evidence, display: leaf.label,
                    edit: .closeRoad(app: app, chain: leaf.chain),
                ), p: p,
                offerable: share > 0.6 && lower > 0.5))
        }
        return out
    }

    static let breathComposedFloor = 8.0
    static let breathOfferCap = 1

    static func breathCandidates(_ context: Context) -> [Candidate] {
        let pairs = Transitions.strongPairs(context.observations.transitions)
        var out: [Candidate] = []
        var seen = Set<Set<String>>()
        var offered = 0
        for pair in pairs where pair.count >= 20 {
            guard seen.insert(Set([pair.from, pair.to])).inserted else { continue }
            let apps = [pair.from, pair.to].sorted()
            let name = "\(apps[0]) + \(apps[1])"
            let held = context.breaths.contains { $0.holds(apps) }
            let expected = pair.count / pair.lift
            let z = (pair.count - expected) / max(1, expected).squareRoot()
            let p = 1 - Maths.normalCDF(z)
            let probability = min(0.95, Maths.normalCDF(z))
            let composed = context.observations.composed(apps[0], apps[1]) ?? 0
            let offerable = pair.lift >= 1.3 && offered < breathOfferCap
                && composed >= breathComposedFloor && !held
            if offerable {
                offered += 1
            }
            let edit = held ? nil : breathLetter(for: pair, context: context).map {
                ConfigEdit.composeBreath(apps: apps, path: $0)
            }
            out.append(Candidate(rec: Recommendation(
                    kind: .breath, target: name,
                    detail: "\(pair.from) and \(pair.to) travel together "
                        + String(format: "%.0f×", pair.count)
                        + (pair.moreThanChance.map { ", " + $0 } ?? "")
                        + String(format: " · composed side by side %.0f×", composed)
                        + (held ? " · a saved breath already holds them"
                            : " · a breath would bring them back with one key"),
                    secondsPerWeek: composed,
                    probability: probability,
                    evidence: (pair.moreThanChance.map { [$0] } ?? [])
                        + [String(format: "composed by hand %.0f× in two weeks", composed)],
                    display: name,
                    edit: edit,
                ),
                p: p, offerable: offerable))
        }
        return out
    }

    static func breathLetter(for pair: Transitions.Pair, context: Context) -> String? {
        let taken = context.breathPaths + context.breaths.map(\.path)
        func free(_ letter: String) -> Bool {
            !taken.contains { $0 == letter || $0.hasPrefix(letter) }
        }
        var candidates: [String] = []
        for app in [pair.from, pair.to] {
            candidates.append(contentsOf: mnemonicLetters(app: app, record: nil))
        }
        candidates.append(contentsOf: "abcdefghijklmnopqrstuvwxyz".map(String.init))
        return candidates.first(where: free)
    }

    static func routeCandidates(_ context: Context) -> [Candidate] {
        let o = context.observations
        var out: [Candidate] = []
        for (host, record) in o.hosts {
            let chosen = record.chosenProfiles
            let total = chosen.values.reduce(0, +)
            guard total >= 8,
                  let (profile, hits) = chosen.max(by: { $0.value < $1.value })
            else { continue }
            guard WebRouting.routePattern("https://\(host)", routes: context.webRoutes) == nil
            else { continue }
            let lower = Maths.wilsonLower(successes: hits, trials: total)
            let p = Maths.binomialTail(atLeast: hits, n: total, p: 0.5)
            let edit = context.profileKeys[profile].map {
                ConfigEdit.addRoute(pattern: host, profileKey: $0)
            }
            out.append(Candidate(rec: Recommendation(
                    kind: .route, target: host,
                    detail: "\(host) has landed in \(profile) \(hits) of \(total) times · "
                        + "one route line would make it a fact instead of a habit",
                    secondsPerWeek: Double(total)
                        / Double(o.observedWeeks(host: host, now: context.now)) * 1.5,
                    probability: lower,
                    evidence: ["\(hits)/\(total) chosen opens in \(profile)"], edit: edit,
                ),
                p: p,
                offerable: Double(hits) / Double(total) >= 0.9 && lower > 0.6))
        }
        return out
    }
}
