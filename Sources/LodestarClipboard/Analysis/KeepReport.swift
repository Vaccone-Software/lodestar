import Foundation
import LodestarRecords
import Stoic
import StoicTime

public struct KeepReport: Equatable {
    public struct Landing: Equatable {
        public let app: String
        public let count: Int
    }

    public let days: Int
    public let opens: Int
    public let pasted: Int
    public let acted: Int
    public let abandoned: Int
    public let actedVerbs: [String: Int]

    public let byLabel: Int
    public let byKeepsake: Int
    public let bySearch: Int
    public let plain: Int
    public let native: Int
    public let reading: Int

    public let labelRanks: [Int]
    public let slots: [Int]

    public let lookedAndLeft: Int
    public let typedAndLeft: Int
    public let namedAndLeft: Int
    public let otherKeyAndLeft: Int

    public let thenWatched: Int
    public let thenClosed: [String: Int]
    public let thenNext: [String: Int]
    public let watchedPastes: Int
    public let undone: Int

    public static let closedWords = ["escape", "toggle", "click", "lode", "other"]
    public static let nextWords = ["paste", "copy", "reopen", "typed", "nothing"]

    public let abandonedSeconds: Double?
    public let pastedSeconds: Double?
    public let pastedFirstKey: Double?

    public let searchPasted: Int
    public let searchActed: Int
    public let searchLeft: Int
    public let medianMatches: Double?
    public let depthOnShow: Int
    public let depthBeyond: Int
    public let medianDepth: Double?

    public let apps: [Landing]

    public var perDay: Double {
        Double(opens) / Double(max(1, days))
    }

    public var searches: Int {
        searchPasted + searchActed + searchLeft
    }

    public static func compute(events: [ObservationEvent], days: Int = 28, now: Date = Moment.now.date,
                               calendar: Calendar = .current) -> KeepReport?
    {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let opens = events.filter {
            guard $0.kind == .paste, $0.t >= cutoff,
                  let seconds = $0.seconds, seconds >= 0, seconds < Overhead.pasteCeiling
            else { return false }
            return true
        }
        guard !opens.isEmpty else { return nil }

        let pastes = opens.filter { $0.action == "pasted" }
        let acts = opens.filter { $0.action == "acted" }
        let left = opens.filter { $0.action != "pasted" && $0.action != "acted" }

        var verbs: [String: Int] = [:]
        for event in acts {
            verbs[event.row ?? "other", default: 0] += 1
        }

        var labelRanks = Array(repeating: 0, count: Clipboard.recentLabels.count)
        var slots = Array(repeating: 0, count: Clipboard.pinSlots)
        for event in pastes {
            guard let rank = event.rank else { continue }
            if event.source == "pin", rank >= 1, rank <= slots.count {
                slots[rank - 1] += 1
            } else if event.source == "label", rank >= 0, rank < labelRanks.count {
                labelRanks[rank] += 1
            }
        }

        var looked = 0, typed = 0, named = 0, other = 0
        for event in left {
            if event.openToFirstKey == nil {
                looked += 1
            } else if event.source != nil {
                named += 1
            } else if (event.typed ?? 0) > 0 {
                typed += 1
            } else {
                other += 1
            }
        }

        let watchedLooks = left.filter { $0.openToFirstKey == nil && $0.closed != nil }
        var closedBy: [String: Int] = [:]
        var nextBy: [String: Int] = [:]
        for event in watchedLooks {
            closedBy[event.closed ?? "other", default: 0] += 1
            nextBy[event.after ?? "nothing", default: 0] += 1
        }
        let watchingSince = events.filter { $0.kind == .paste && ($0.closed != nil || $0.after != nil) }
            .map(\.t).min()
        let watchedPastes = watchingSince.map { since in pastes.filter { $0.t >= since } } ?? []

        let searchOpens = opens.filter { $0.source == "search" || ($0.typed ?? 0) > 0 }
        let searchPastes = searchOpens.filter { $0.action == "pasted" }
        let shown = Clipboard.recentLabels.count
        let depths = searchPastes.compactMap(\.depth)

        var landed: [String: Int] = [:]
        for event in pastes {
            landed[event.app ?? "unknown", default: 0] += 1
        }

        func median(_ values: [Double?]) -> Double? {
            Maths.median(values.compactMap(\.self))
        }

        return KeepReport(
            days: max(1, Set(opens.map { DayFile.day(of: $0.t, calendar: calendar) }).count),
            opens: opens.count, pasted: pastes.count, acted: acts.count, abandoned: left.count,
            actedVerbs: verbs,
            byLabel: pastes.filter { $0.source == "label" }.count,
            byKeepsake: pastes.filter { $0.source == "pin" }.count,
            bySearch: pastes.filter { $0.source == "search" }.count,
            plain: pastes.filter { $0.row == "plain" }.count,
            native: pastes.filter { $0.row == "native" }.count,
            reading: pastes.filter { $0.row == "reading" }.count,
            labelRanks: labelRanks, slots: slots,
            lookedAndLeft: looked, typedAndLeft: typed, namedAndLeft: named, otherKeyAndLeft: other,
            thenWatched: watchedLooks.count, thenClosed: closedBy, thenNext: nextBy,
            watchedPastes: watchedPastes.count,
            undone: watchedPastes.filter { $0.after == "undo" }.count,
            abandonedSeconds: median(left.map(\.seconds)),
            pastedSeconds: median(pastes.map(\.seconds)),
            pastedFirstKey: median(pastes.map(\.openToFirstKey)),
            searchPasted: searchPastes.count,
            searchActed: searchOpens.filter { $0.action == "acted" }.count,
            searchLeft: searchOpens.filter { $0.action != "pasted" && $0.action != "acted" }.count,
            medianMatches: median(searchOpens.map { $0.matches.map(Double.init) }),
            depthOnShow: depths.filter { $0 < shown }.count,
            depthBeyond: depths.filter { $0 >= shown }.count,
            medianDepth: Maths.median(depths.map(Double.init)),
            apps: landed.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
                .map { Landing(app: $0.key, count: $0.value) },
        )
    }
}
