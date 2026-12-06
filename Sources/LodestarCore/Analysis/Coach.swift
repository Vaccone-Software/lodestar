import Foundation
import Stoic
import StoicTime

public enum Coach {
    public static let answerQuietDays = 3.0
    public static let offerQuietDays = 1.0
    public static let stallWeeks = 3
    public static let bentCompletions = 15
    public static let bentBreathRecalls = 5
    public static let maxOffers = 3
    public static let retryCooldownDays = 2.0
    public static let ignoredRetryDays = 4.0
    public static let debutRetryDays = 1.0
    public static let neverSleepWeeks = 13
    public static let neverOverrideFactor = 2.0
    public static let parkedSleepWeeks = 4
    public static let parkedOverrideFactor = 1.5
    public static let supersedeCutoffWeeks = 9

    public static let debutFloorSecondsPerWeek = 30.0

    public static let offerFloorSecondsPerWeek = 10.0

    public enum Cue: Equatable {
        case app(String)
        case host(String)
        case meeting
    }

    public struct Chip: Equatable {
        public let headline: String
        public let evidence: String
        public let footer: String
        public let sentence: String

        public init(headline: String, evidence: String, footer: String, sentence: String = "") {
            self.headline = headline
            self.evidence = evidence
            self.footer = footer
            self.sentence = sentence
        }
    }

    public struct Keymap: Equatable {
        public let keys: [String]
        public let target: String

        public init(keys: [String], target: String) {
            self.keys = keys
            self.target = target
        }

        public static func parse(_ headline: String) -> Keymap? {
            let parts = headline.components(separatedBy: " → ")
            guard parts.count == 2, parts[0].hasPrefix("lode ") else { return nil }
            let keys = parts[0].split(separator: " ").map(String.init)
            guard keys.count >= 2 else { return nil }
            return Keymap(keys: keys, target: parts[1])
        }
    }

    public static let declinedNote = "Declined, and not offered again for a season"

    public static let chipSeconds: TimeInterval = 60
    public static let seenSeconds: TimeInterval = 10
    public static let reshowSeconds: TimeInterval = 120
    public static let settleSeconds: TimeInterval = 5
    public static let presenceCeiling: TimeInterval = 120

    /// The raw value of kCGEventSourceStateHIDSystemState, so this layer need not import CoreGraphics.
    public static let hidSystemStateID: Int64 = 1

    /// The system stamps the posting pid and a poster cannot forge it; the source id can be forged to 1.
    public static func isHumanOrigin(sourceStateID: Int64, postingPID: Int64) -> Bool {
        postingPID == 0 && sourceStateID == hidSystemStateID
    }

    /// Posted events reset CGEventSource's idle clock, so humanIdle must come from a clock only hardware events stamp.
    public static func isPresent(humanIdle: TimeInterval, screenLocked: Bool,
                                 displayAsleep: Bool, onConsole: Bool) -> Bool
    {
        humanIdle < presenceCeiling && !screenLocked && !displayAsleep && onConsole
    }

    public static func offerCounts(stoodFor: TimeInterval, ownsSurface: Bool,
                                   present: Bool) -> Bool
    {
        stoodFor >= seenSeconds && ownsSurface && present
    }

    public struct Moment {
        public var enabled: Bool
        public var chipVisible: Bool
        public var offerSpent: Bool
        public var sinceLastShown: TimeInterval
        public var sinceAnswered: TimeInterval
        public var sinceOffered: TimeInterval
        public var sinceThisOffered: TimeInterval
        public var channelOffers: Int
        public var thisOffers: Int
        public var thisStoodFull: Bool
        public var engineQuiet: Bool
        public var cameraRunning: Bool
        public var present: Bool
        public var inputWasHuman: Bool
        public var pacingScale: Double

        public init(enabled: Bool = true, chipVisible: Bool = false,
                    offerSpent: Bool = false, sinceLastShown: TimeInterval = 3600,
                    sinceAnswered: TimeInterval = .infinity,
                    sinceOffered: TimeInterval = .infinity,
                    sinceThisOffered: TimeInterval = .infinity,
                    channelOffers: Int = 0, thisOffers: Int = 0,
                    thisStoodFull: Bool = false,
                    engineQuiet: Bool = true, cameraRunning: Bool = false,
                    present: Bool = true, inputWasHuman: Bool = true,
                    pacingScale: Double = 1.0)
        {
            self.enabled = enabled
            self.chipVisible = chipVisible
            self.offerSpent = offerSpent
            self.sinceLastShown = sinceLastShown
            self.sinceAnswered = sinceAnswered
            self.sinceOffered = sinceOffered
            self.sinceThisOffered = sinceThisOffered
            self.channelOffers = channelOffers
            self.thisOffers = thisOffers
            self.thisStoodFull = thisStoodFull
            self.engineQuiet = engineQuiet
            self.cameraRunning = cameraRunning
            self.present = present
            self.inputWasHuman = inputWasHuman
            self.pacingScale = pacingScale
        }
    }

    public enum Hold: Equatable {
        case speak
        case disabled
        case chipUp
        case offerSpent
        case tooSoon
        case answerQuiet
        case offerQuiet
        case retryCooldown
        case engineBusy
        case camera
        case absent
        case notHuman
    }

    public static func retryDays(channelOffers: Int, thisOffers: Int,
                                 stoodFull: Bool = false) -> Double
    {
        if stoodFull {
            return ignoredRetryDays
        }
        return channelOffers == 1 && thisOffers == 1 ? debutRetryDays : retryCooldownDays
    }

    public static func hold(_ moment: Moment) -> Hold {
        if !moment.enabled {
            return .disabled
        }
        if moment.chipVisible {
            return .chipUp
        }
        if moment.offerSpent {
            return .offerSpent
        }
        if moment.sinceLastShown < reshowSeconds {
            return .tooSoon
        }
        if moment.sinceAnswered < answerQuietDays * moment.pacingScale * 86400 {
            return .answerQuiet
        }
        if moment.sinceOffered < offerQuietDays * moment.pacingScale * 86400 {
            return .offerQuiet
        }
        if moment.thisOffers > 0,
           moment.sinceThisOffered < retryDays(channelOffers: moment.channelOffers,
                                               thisOffers: moment.thisOffers,
                                               stoodFull: moment.thisStoodFull) * 86400
        {
            return .retryCooldown
        }
        if !moment.engineQuiet {
            return .engineBusy
        }
        if moment.cameraRunning {
            return .camera
        }
        if !moment.present {
            return .absent
        }
        if !moment.inputWasHuman {
            return .notHuman
        }
        return .speak
    }

    public static func showingWait(observations: Observations,
                                   rec: Recommendation, now: Date) -> TimeInterval
    {
        let ledger = observations.ledger
        let scale = pacingScale(observations: observations, kind: rec.kind, now: now)
        var wait: TimeInterval = 0
        if let answered = ledger.compactMap(\.lastAnsweredAt).max() {
            wait = max(wait, answerQuietDays * scale * 86400 - now.timeIntervalSince(answered))
        }
        if let offered = ledger.map(\.lastOfferedAt).filter({ $0 != .distantPast }).max() {
            wait = max(wait, offerQuietDays * scale * 86400 - now.timeIntervalSince(offered))
        }
        if let entry = ledger.first(where: { $0.id == "\(rec.kind.rawValue):\(rec.target)" }),
           entry.offers > 0, entry.lastOfferedAt != .distantPast
        {
            let days = retryDays(channelOffers: ledger.reduce(0) { $0 + $1.offers },
                                 thisOffers: entry.offers,
                                 stoodFull: entry.lastShowingStood ?? false)
            wait = max(wait, days * 86400 - now.timeIntervalSince(entry.lastOfferedAt))
        }
        return max(0, wait)
    }

    public static func kindWeight(observations: Observations,
                                  kind: Recommendation.Kind, now: Date = Stoic.Moment.now.date) -> Double
    {
        var trials = 0
        var wins = 0
        for entry in observations.ledger where entry.kind == kind.rawValue {
            switch entry.status {
            case .accepted:
                if requiresLearning(entry.kind) {
                    if bent(observations: observations, entry: entry) {
                        trials += 1
                        wins += 1
                    } else if let accepted = entry.acceptedWeek,
                              Observations.week(now) - accepted >= stallWeeks
                    {
                        trials += 1
                    }
                } else {
                    trials += 1
                    wins += 1
                }
            case .never:
                trials += 1
            case .offered, .other:
                break
            }
        }
        return 0.5 + (Double(wins) + 1) / (Double(trials) + 2)
    }

    public static func pacingScale(observations: Observations,
                                   kind: Recommendation.Kind, now: Date = Stoic.Moment.now.date) -> Double
    {
        let record = 2.0 - kindWeight(observations: observations, kind: kind, now: now)
        return min(1.5, max(0.125, record * streakScale(observations: observations)))
    }

    public static func acceptStreak(observations: Observations) -> Int {
        let answers = observations.ledger.compactMap { entry -> (Date, Observations.LedgerEntry.Status)? in
            guard let at = entry.lastAnsweredAt,
                  entry.status == .accepted || entry.status == .never else { return nil }
            return (at, entry.status)
        }.sorted { $0.0 > $1.0 }
        var streak = 0
        for (_, status) in answers {
            guard status == .accepted else { break }
            streak += 1
        }
        return streak
    }

    public static func streakScale(observations: Observations) -> Double {
        pow(0.5, Double(min(3, acceptStreak(observations: observations))))
    }

    public static func standingOffer(observations: Observations,
                                     recommendations: [Recommendation],
                                     now: Date) -> Recommendation?
    {
        guard !slotBusy(observations: observations, now: now) else { return nil }
        let ledger = observations.ledger
        let debut = ledger.allSatisfy { $0.offers == 0 }
        let week = Observations.week(now)

        let eligible = recommendations.filter { rec in
            guard rec.edit != nil else { return false }
            if rec.kind != .retire,
               rec.secondsPerWeek < offerFloorSecondsPerWeek
            {
                return false
            }
            if debut, rec.secondsPerWeek < debutFloorSecondsPerWeek {
                return false
            }
            guard let entry = ledger.first(where: { $0.id == "\(rec.kind.rawValue):\(rec.target)" })
            else { return true }
            if entry.status == .accepted || entry.adoptedWeek != nil {
                return false
            }
            if entry.status == .never {
                let slept = week - (entry.neverWeek ?? week) >= neverSleepWeeks
                let outgrew = rec.secondsPerWeek
                    >= entry.predictedSecondsPerWeek * neverOverrideFactor
                return slept || outgrew
            }
            if entry.offers >= maxOffers {
                let slept = week - entry.lastOfferedWeek >= parkedSleepWeeks
                let outgrew = rec.secondsPerWeek
                    >= entry.predictedSecondsPerWeek * parkedOverrideFactor
                return slept || outgrew
            }
            return true
        }
        func score(_ rec: Recommendation) -> Double {
            rec.secondsPerWeek * rec.probability
                * kindWeight(observations: observations, kind: rec.kind, now: now)
        }
        return eligible.max { score($0) < score($1) }
    }

    public static func supersededBy(observations: Observations, letters: [String],
                                    now: Date = Stoic.Moment.now.date) -> String?
    {
        let key = Observations.key(letters)
        func standing(chain: String, since accepted: Int?) -> String? {
            let completions = observations.addresses[chain]?.trigger.n ?? 0
            if completions >= bentCompletions {
                return nil
            }
            if let accepted, Observations.week(now) - accepted >= supersedeCutoffWeeks {
                return nil
            }
            return chain.split(separator: " ").joined(separator: " ")
        }
        if let entry = observations.ledger.first(where: {
            $0.target == key && $0.status == .accepted
                && Recommendation.Kind(rawValue: $0.kind)?.supersedes == true
        }), let chain = entry.chain, !chain.isEmpty {
            return standing(chain: chain, since: entry.acceptedWeek)
        }
        if let redirect = observations.redirects?[key], !redirect.chain.isEmpty {
            return standing(chain: redirect.chain, since: redirect.week)
        }
        return nil
    }

    public static func slotBusy(observations: Observations, now: Date) -> Bool {
        let week = Observations.week(now)
        for entry in observations.ledger where requiresLearning(entry.kind) {
            let startedWeek: Int
            if entry.status == .accepted, let accepted = entry.acceptedWeek {
                startedWeek = accepted
            } else if let adopted = entry.adoptedWeek {
                startedWeek = adopted
            } else {
                continue
            }
            guard week - startedWeek < stallWeeks, entry.chain != nil else { continue }
            if !bent(observations: observations, entry: entry) {
                return true
            }
        }
        return false
    }

    static func requiresLearning(_ kind: String) -> Bool {
        kind == Recommendation.Kind.bind.rawValue
            || kind == Recommendation.Kind.shorten.rawValue
            || kind == Recommendation.Kind.rebind.rawValue
            || kind == Recommendation.Kind.flatten.rawValue
            || kind == Recommendation.Kind.nudge.rawValue
            || kind == Recommendation.Kind.breath.rawValue
    }

    static func bent(observations: Observations, entry: Observations.LedgerEntry) -> Bool {
        guard let chain = entry.chain else { return false }
        if entry.kind == Recommendation.Kind.breath.rawValue {
            guard let accepted = entry.acceptedWeek else { return false }
            let apps = entry.target.components(separatedBy: " + ")
            return observations.breathRecalls(holding: apps, sinceWeek: accepted)
                >= bentBreathRecalls
        }
        if entry.kind == Recommendation.Kind.nudge.rawValue {
            return completions(observations: observations, chain: chain,
                               sinceWeek: entry.acceptedWeek) >= bentCompletions
        }
        return (observations.addresses[chain]?.trigger.n ?? 0) >= bentCompletions
    }

    static func completions(observations: Observations, chain: String,
                            sinceWeek: Int?) -> Int
    {
        guard let record = observations.addresses[chain] else { return 0 }
        guard let since = sinceWeek else { return record.completions }
        return record.weeks.filter { $0.key >= since }.values.reduce(0, +)
    }

    public static func roadClosed(observations: Observations, app: String,
                                  now: Date = Stoic.Moment.now.date) -> [String]?
    {
        let name = app.lowercased()
        guard let entry = observations.ledger.first(where: {
            $0.kind == Recommendation.Kind.nudge.rawValue && $0.target == name
                && $0.status == .accepted
        }), let chain = entry.chain, !chain.isEmpty else { return nil }
        if bent(observations: observations, entry: entry) {
            return nil
        }
        if let accepted = entry.acceptedWeek,
           Observations.week(now) - accepted >= supersedeCutoffWeeks
        {
            return nil
        }
        return chain.split(separator: " ").map(String.init)
    }

    public static func cue(for rec: Recommendation) -> Cue? {
        switch rec.kind {
        case .bind, .nudge: return .app(rec.target)
        case .shorten, .rebind, .flatten:
            if case let .supersede(_, _, target)? = rec.edit {
                return .app((rec.display ?? target).lowercased())
            }
            if case let .bindTarget(_, target)? = rec.edit {
                return .app((rec.display ?? target).lowercased())
            }
            return nil
        case .route: return .host(rec.target)
        case .meetings: return .meeting
        case .retire, .breath, .dormant: return nil
        }
    }

    public static func chip(for rec: Recommendation, observations: Observations) -> Chip {
        let accept: String
        let headline: String
        var evidence = rec.detail
        var sentence = ""
        let display = rec.display ?? rec.target
        switch rec.kind {
        case .nudge where rec.edit == nil,
             .rebind where rec.edit == nil,
             .flatten where rec.edit == nil,
             .breath where rec.edit == nil:
            headline = rec.target
            accept = "see lodestar observations"
            sentence = "The record has something worth reading"
        case .nudge:
            if case let .closeRoad(_, chain)? = rec.edit {
                let shown = chain.joined(separator: " ")
                headline = "lode \(shown) → \(display)"
            } else {
                headline = rec.target
            }
            sentence = "\(display) could take its key instead of the launcher"
            if let record = observations.apps[rec.target.lowercased()],
               let share = observations.routeShare(rec.target)
            {
                evidence = "\(Int(share * 100))% of \(record.reaches) reaches went through the launcher"
                    + secondsClause(rec.secondsPerWeek)
            }
            accept = "Accept closes the launcher road until the hand learns it"
        case .breath:
            if case let .composeBreath(_, path)? = rec.edit {
                headline = "lode ' \(path) → \(display)"
            } else {
                headline = rec.target
            }
            accept = "Accept saves them side by side"
            sentence = "\(display) could stand side by side with one key"
        case .bind, .shorten, .rebind, .flatten:
            let landing: (chain: [String], target: String)? = switch rec.edit {
            case let .bindTarget(chain, target): (chain, target)
            case let .supersede(_, new, target): (new, target)
            default: nil
            }
            if let (chain, target) = landing {
                let shown = chain.joined(separator: " ")
                headline = "lode \(shown) → \(rec.display ?? target)"
            } else {
                headline = rec.target
            }
            if case let .supersede(_, new, _)? = rec.edit {
                accept = "Accept moves it"
                let shown = new.joined(separator: " ")
                sentence = rec.kind == .shorten
                    ? "\(landing.map { rec.display ?? $0.target } ?? display) could be reached with fewer keys"
                    : "\(landing.map { rec.display ?? $0.target } ?? display) could move to lode \(shown)"
            } else {
                accept = "Accept binds it"
                sentence = "\(landing.map { rec.display ?? $0.target } ?? display) could be one key away"
            }
            if rec.kind == .bind, let record = observations.apps[rec.target.lowercased()] {
                let weeks = observations.observedWeeks(app: rec.target)
                evidence = "searched \(record.searcher) times"
                    + " across \(weeks) week\(weeks == 1 ? "" : "s")"
            } else if rec.kind == .shorten,
                      let record = observations.addresses[rec.target]
            {
                let shownOld = rec.target.split(separator: " ")
                    .joined(separator: " ")
                evidence = "lode \(shownOld) has fired \(record.completions) times"
                    + secondsClause(rec.secondsPerWeek)
            } else if rec.kind == .flatten {
                let letters = rec.target.split(separator: " ").map(String.init)
                var stumbles = 0
                for depth in 1 ... max(1, letters.count) {
                    let key = Observations.key(Array(letters.prefix(depth)))
                    if let road = observations.addresses[key] {
                        stumbles += road.wrongKeys + road.abandons
                    }
                }
                let shownOld = letters.joined(separator: " ")
                evidence = "the road to lode \(shownOld) has misfired \(stumbles) times"
                    + secondsClause(rec.secondsPerWeek)
            }
        case .retire:
            let shown = rec.target.split(separator: " ")
                .joined(separator: " ")
            headline = "retire lode \(shown)"
            evidence = "bound and never typed · the letter frees up"
            accept = "Accept retires it"
            sentence = "Lode \(shown) has gone unused and the letter could be freed"
        case .route:
            if case let .addRoute(pattern, profileKey)? = rec.edit {
                headline = "\(pattern) → \(profileKey)"
                sentence = "\(pattern) could open in \(profileKey) on its own"
            } else {
                headline = rec.target
                sentence = "\(rec.target) could open where it always does, on its own"
            }
            if let record = observations.hosts[rec.target],
               let (_, hits) = record.chosenProfiles.max(by: { $0.value < $1.value })
            {
                let total = record.chosenProfiles.values.reduce(0, +)
                evidence = "opened there \(hits) of \(total) times"
                    + secondsClause(rec.secondsPerWeek)
            }
            accept = "Accept adds the route"
        case .meetings:
            headline = "meetings at the door"
            evidence = rec.detail + secondsClause(rec.secondsPerWeek)
            accept = "Accept turns it on"
            sentence = "Meetings could be met at the door"
        case .dormant:
            headline = "gestures.\(rec.target) false"
            evidence = rec.detail
            accept = "in the config"
            sentence = headline
        }
        return Chip(headline: headline, evidence: sentenceCase(evidence), footer: accept, sentence: sentence)
    }

    public static func sentenceCase(_ text: String) -> String {
        guard let first = text.first, first.isLowercase else { return text }
        return first.uppercased() + text.dropFirst()
    }

    static func secondsClause(_ secondsPerWeek: Double) -> String {
        guard secondsPerWeek >= 5 else { return "" }
        var clause = " · about \(Int(secondsPerWeek.rounded())) seconds a week"
        let minutesPerYear = secondsPerWeek * 52 / 60
        if minutesPerYear >= 90 {
            let hours = (minutesPerYear / 60).rounded()
            clause += ", about \(Int(hours)) hour\(hours == 1 ? "" : "s") a year"
        } else if minutesPerYear >= 20 {
            clause += ", about \(minutesPerYear >= 40 ? "an hour" : "half an hour") a year"
        }
        return clause
    }
}
