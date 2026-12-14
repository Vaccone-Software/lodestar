import Foundation
import Stoic
import StoicTime

public struct HealthPulse: Equatable {
    public static let windowSeconds: TimeInterval = 900
    public static let interKeyCeiling: TimeInterval = 2.0
    public static let scrollBurstGap: TimeInterval = 1.0
    public static let boutGap: TimeInterval = 600
    public static let holdCeiling: TimeInterval = 1.0
    public static let fixCeiling: TimeInterval = 5.0

    var windowStart: Date?
    var keys = 0
    var backspaces = 0
    var clicks = 0
    var scrolls = 0
    var scrollSeconds = 0.0
    var minutes: Set<Int> = []
    var ikN = 0
    var ikSum = 0.0
    var ikSumSq = 0.0
    var ikTailN = 0
    var ikTailSum = 0.0
    var ikHist = Histogram()
    var holdN = 0
    var holdSum = 0.0
    var holdSumSq = 0.0
    var holdHist = Histogram()
    var jitterN = 0
    var jitterSum = 0.0
    var jitterSumSq = 0.0
    var tapResets = 0
    var fixN = 0
    var fixSum = 0.0
    var fixSumSq = 0.0
    var scrollPrecise = 0
    var scrollMomentum = 0
    var clicksPosted = 0
    var lastKeyAt: Date?
    var lastScrollAt: Date?
    var lastInputAt: Date?
    var boutStart: Date?
    var boutIndex = 0
    var runLength = 0
    var runCounts = [0, 0, 0]
    var runKeys = [0, 0, 0]

    public init() {}

    public mutating func key(at now: Date, backspace: Bool,
                             autorepeat: Bool = false) -> ObservationEvent?
    {
        let flushed = rollIfDue(now: now)
        guard !autorepeat else {
            touch(now)
            return flushed
        }
        keys += 1
        if backspace {
            backspaces += 1
            if runLength == 0, let last = lastKeyAt {
                let gap = now.timeIntervalSince(last)
                if gap > 0, gap <= Self.fixCeiling {
                    fixN += 1
                    fixSum += gap
                    fixSumSq += gap * gap
                }
            }
            runLength += 1
        } else {
            closeRun()
        }
        if let last = lastKeyAt {
            let gap = now.timeIntervalSince(last)
            if gap > 0, gap < Self.boutGap {
                if gap <= Self.interKeyCeiling {
                    ikN += 1
                    ikSum += gap
                    ikSumSq += gap * gap
                } else {
                    ikTailN += 1
                    ikTailSum += gap
                }
                ikHist.add(gap)
            }
        }
        lastKeyAt = now
        touch(now)
        return flushed
    }

    public mutating func hold(_ seconds: Double, at now: Date) -> ObservationEvent? {
        let flushed = rollIfDue(now: now)
        if seconds > 0, seconds <= Self.holdCeiling {
            holdN += 1
            holdSum += seconds
            holdSumSq += seconds * seconds
            holdHist.add(seconds)
        }
        touch(now)
        return flushed
    }

    public mutating func jitter(_ seconds: Double, at now: Date) -> ObservationEvent? {
        let flushed = rollIfDue(now: now)
        jitterN += 1
        jitterSum += seconds
        jitterSumSq += seconds * seconds
        return flushed
    }

    public mutating func tapReset(at now: Date) -> ObservationEvent? {
        let flushed = rollIfDue(now: now)
        tapResets += 1
        return flushed
    }

    public mutating func click(at now: Date) -> ObservationEvent? {
        let flushed = rollIfDue(now: now)
        clicks += 1
        closeRun()
        touch(now)
        return flushed
    }

    public mutating func scroll(at now: Date) -> ObservationEvent? {
        let flushed = rollIfDue(now: now)
        if lastScrollAt.map({ now.timeIntervalSince($0) > Self.scrollBurstGap }) ?? true {
            scrolls += 1
        }
        lastScrollAt = now
        closeRun()
        touch(now)
        return flushed
    }

    public mutating func scroll(from start: Date, to end: Date,
                                precise: Bool = false, momentum: Bool = false) -> ObservationEvent?
    {
        let flushed = rollIfDue(now: start)
        scrolls += 1
        if precise {
            scrollPrecise += 1
        }
        if momentum {
            scrollMomentum += 1
        }
        scrollSeconds += max(0, end.timeIntervalSince(start))
        lastScrollAt = end
        closeRun()
        touch(start)
        touch(end)
        return flushed
    }

    public mutating func postedClick(at now: Date) -> ObservationEvent? {
        let flushed = rollIfDue(now: now)
        clicksPosted += 1
        return flushed
    }

    public mutating func blindBegan() {
        closeRun()
        lastKeyAt = nil
        lastScrollAt = nil
    }

    public mutating func blindEnded(from start: Date, to end: Date) -> ObservationEvent? {
        blindBegan()
        if end.timeIntervalSince(start) >= Self.boutGap {
            let pulse = closedWindow()
            reset(windowStart: nil)
            endBout()
            return pulse
        }
        if let last = lastInputAt {
            lastInputAt = max(last, end)
        }
        return nil
    }

    public mutating func flush(now _: Date = Moment.now.date) -> ObservationEvent? {
        let pulse = closedWindow()
        reset(windowStart: nil)
        endBout()
        return pulse
    }

    private mutating func touch(_ now: Date) {
        if windowStart == nil {
            windowStart = now
        }
        if boutStart == nil {
            boutStart = now
        }
        lastInputAt = now
        minutes.insert(Int(now.timeIntervalSince1970 / 60))
    }

    private mutating func endBout() {
        boutStart = nil
        boutIndex = 0
        lastInputAt = nil
        lastKeyAt = nil
        lastScrollAt = nil
    }

    private mutating func closedWindow() -> ObservationEvent? {
        guard windowStart != nil, keys + clicks + scrolls > 0 else { return nil }
        closeRun()
        return build()
    }

    private mutating func closeRun() {
        guard runLength > 0 else { return }
        let bucket = runLength == 1 ? 0 : (runLength <= 4 ? 1 : 2)
        runCounts[bucket] += 1
        runKeys[bucket] += runLength
        runLength = 0
    }

    private mutating func rollIfDue(now: Date) -> ObservationEvent? {
        if let last = lastInputAt, now.timeIntervalSince(last) >= Self.boutGap {
            let pulse = closedWindow()
            reset(windowStart: nil)
            endBout()
            return pulse
        }
        guard let start = windowStart,
              now.timeIntervalSince(start) >= Self.windowSeconds else { return nil }
        let pulse = closedWindow()
        reset(windowStart: now)
        boutIndex += 1
        return pulse
    }

    private func build() -> ObservationEvent {
        var event = ObservationEvent(t: windowStart ?? Moment.now.date, kind: .pulse)
        event.keys = keys
        event.backspaces = backspaces
        event.clicks = clicks
        event.scrolls = scrolls
        if scrollSeconds > 0 {
            event.scrollSeconds = scrollSeconds
        }
        event.activeMinutes = minutes.count
        event.ikN = ikN
        event.ikSum = ikSum
        event.ikSumSq = ikSumSq
        event.bsRuns = runCounts
        event.bsRunKeys = runKeys
        if ikTailN > 0 {
            event.ikTailN = ikTailN
            event.ikTailSum = ikTailSum
        }
        if !ikHist.isEmpty {
            event.ikHist = ikHist
        }
        if holdN > 0 {
            event.holdN = holdN
            event.holdSum = holdSum
            event.holdSumSq = holdSumSq
            event.holdHist = holdHist
        }
        if jitterN > 0 {
            event.jitterN = jitterN
            event.jitterSum = jitterSum
            event.jitterSumSq = jitterSumSq
        }
        if tapResets > 0 {
            event.tapResets = tapResets
        }
        if fixN > 0 {
            event.fixN = fixN
            event.fixSum = fixSum
            event.fixSumSq = fixSumSq
        }
        if scrollPrecise > 0 {
            event.scrollPrecise = scrollPrecise
        }
        if scrollMomentum > 0 {
            event.scrollMomentum = scrollMomentum
        }
        if clicksPosted > 0 {
            event.clicksPosted = clicksPosted
        }
        event.boutIndex = boutIndex
        if let start = windowStart, let bout = boutStart {
            event.boutSeconds = max(0, start.timeIntervalSince(bout))
        }
        return event
    }

    private mutating func reset(windowStart start: Date?) {
        windowStart = start
        keys = 0
        backspaces = 0
        clicks = 0
        scrolls = 0
        scrollSeconds = 0.0
        minutes = []
        ikN = 0
        ikSum = 0.0
        ikSumSq = 0.0
        ikTailN = 0
        ikTailSum = 0.0
        ikHist = Histogram()
        holdN = 0
        holdSum = 0.0
        holdSumSq = 0.0
        holdHist = Histogram()
        jitterN = 0
        jitterSum = 0.0
        jitterSumSq = 0.0
        tapResets = 0
        fixN = 0
        fixSum = 0.0
        fixSumSq = 0.0
        scrollPrecise = 0
        scrollMomentum = 0
        clicksPosted = 0
        runLength = 0
        runCounts = [0, 0, 0]
        runKeys = [0, 0, 0]
    }
}

public enum Health {
    public struct Summary: Equatable {
        public var days = 0
        public var keys = 0
        public var backspaces = 0
        public var clicks = 0
        public var scrolls = 0
        public var scrollSeconds = 0.0
        public var activeMinutes = 0
        public var interKeyMean: Double?
        public var interKeySD: Double?
        public var hourMinutes = [Int](repeating: 0, count: 24)
        public var weekdayMinutes = [Int](repeating: 0, count: 7)
        public var longestStretchMinutes = 0
        public var backspaceRuns = [0, 0, 0]
        public var backspaceRunKeys = [0, 0, 0]
        public var holdN = 0
        public var holdSum = 0.0
        public var holdSumSq = 0.0
        public var holdHistogram = Histogram()
        public var interKeyHistogram = Histogram()
        public var pauseN = 0
        public var pauseSum = 0.0
        public var jitterN = 0
        public var jitterSum = 0.0
        public var jitterSumSq = 0.0
        public var tapResets = 0
        public var keyboards: Set<String> = []
        public var jitterMean: Double? {
            jitterN > 0 ? jitterSum / Double(jitterN) : nil
        }

        public var fixN = 0
        public var fixSum = 0.0
        public var fixSumSq = 0.0
        public var fixMean: Double? {
            fixN > 0 ? fixSum / Double(fixN) : nil
        }

        public var scrollPrecise = 0
        public var scrollMomentum = 0
        public var clicksPosted = 0
        public var scrollPreciseShare: Double? {
            scrolls > 0 ? Double(scrollPrecise) / Double(scrolls) : nil
        }

        public var scrollMomentumShare: Double? {
            scrolls > 0 ? Double(scrollMomentum) / Double(scrolls) : nil
        }

        public var coverageKeys = 0
        public var coverage: Double? {
            coverageKeys > 0 ? Double(holdN) / Double(coverageKeys) : nil
        }

        public var correctionRate: Double? {
            keys > 0 ? Double(backspaces) / Double(keys) : nil
        }

        public var holdMean: Double? {
            holdN > 0 ? holdSum / Double(holdN) : nil
        }

        public var holdSD: Double? {
            guard holdN > 1, let mean = holdMean else { return nil }
            let variance = max(0, (holdSumSq - Double(holdN) * mean * mean) / Double(holdN - 1))
            return variance.squareRoot()
        }

        public var holdCV: Double? {
            guard let mean = holdMean, mean > 0, let sd = holdSD else { return nil }
            return sd / mean
        }

        public var pauseShare: Double? {
            let total = interKeyGaps + pauseN
            return total > 0 ? Double(pauseN) / Double(total) : nil
        }

        public var pauseMean: Double? {
            pauseN > 0 ? pauseSum / Double(pauseN) : nil
        }

        public var interKeyGaps = 0

        public var typoShare: Double? {
            backspaces > 0 ? Double(backspaceRunKeys[0]) / Double(backspaces) : nil
        }

        public var revisionShare: Double? {
            backspaces > 0 ? Double(backspaceRunKeys[2]) / Double(backspaces) : nil
        }

        public var pointerShare: Double? {
            let total = keys + clicks + scrolls
            guard total > 0 else { return nil }
            return Double(clicks + scrolls) / Double(total)
        }
    }

    public static let stretchGap: TimeInterval = 20 * 60

    public static func summary(events: [ObservationEvent], days: Int,
                               now: Date = Moment.now.date,
                               calendar: Calendar = .current) -> Summary?
    {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let pulses = events.filter { $0.kind == .pulse && $0.t >= cutoff }
        guard !pulses.isEmpty else { return nil }
        var out = Summary()
        var dayOrdinals: Set<String> = []
        var ikN = 0
        var ikSum = 0.0
        var ikSumSq = 0.0
        var stretchEnd: Date?
        var stretchMinutes = 0
        for pulse in pulses.sorted(by: { $0.t < $1.t }) {
            out.keys += pulse.keys ?? 0
            out.backspaces += pulse.backspaces ?? 0
            out.clicks += pulse.clicks ?? 0
            out.scrolls += pulse.scrolls ?? 0
            out.scrollSeconds += pulse.scrollSeconds ?? 0
            let active = pulse.activeMinutes ?? 0
            out.activeMinutes += active
            ikN += pulse.ikN ?? 0
            ikSum += pulse.ikSum ?? 0
            ikSumSq += pulse.ikSumSq ?? 0
            if let runs = pulse.bsRuns, runs.count == 3 {
                for i in 0 ..< 3 {
                    out.backspaceRuns[i] += runs[i]
                }
            }
            if let runKeys = pulse.bsRunKeys, runKeys.count == 3 {
                for i in 0 ..< 3 {
                    out.backspaceRunKeys[i] += runKeys[i]
                }
            }
            out.holdN += pulse.holdN ?? 0
            if pulse.holdN != nil {
                out.coverageKeys += pulse.keys ?? 0
            }
            out.holdSum += pulse.holdSum ?? 0
            out.holdSumSq += pulse.holdSumSq ?? 0
            if let hist = pulse.holdHist {
                out.holdHistogram.merge(hist)
            }
            if let hist = pulse.ikHist {
                out.interKeyHistogram.merge(hist)
            }
            out.pauseN += pulse.ikTailN ?? 0
            out.pauseSum += pulse.ikTailSum ?? 0
            out.jitterN += pulse.jitterN ?? 0
            out.jitterSum += pulse.jitterSum ?? 0
            out.jitterSumSq += pulse.jitterSumSq ?? 0
            out.tapResets += pulse.tapResets ?? 0
            out.fixN += pulse.fixN ?? 0
            out.fixSum += pulse.fixSum ?? 0
            out.fixSumSq += pulse.fixSumSq ?? 0
            out.scrollPrecise += pulse.scrollPrecise ?? 0
            out.scrollMomentum += pulse.scrollMomentum ?? 0
            out.clicksPosted += pulse.clicksPosted ?? 0
            for id in pulse.keyboards ?? [] {
                out.keyboards.insert(id)
            }
            dayOrdinals.insert(DayFile.day(of: pulse.t, calendar: calendar))
            let hour = calendar.component(.hour, from: pulse.t)
            out.hourMinutes[min(23, max(0, hour))] += active
            let weekday = calendar.component(.weekday, from: pulse.t) - 1
            out.weekdayMinutes[min(6, max(0, weekday))] += active
            if let end = stretchEnd, pulse.t.timeIntervalSince(end) <= stretchGap {
                stretchMinutes += active
            } else {
                out.longestStretchMinutes = max(out.longestStretchMinutes, stretchMinutes)
                stretchMinutes = active
            }
            stretchEnd = pulse.t.addingTimeInterval(HealthPulse.windowSeconds)
        }
        out.longestStretchMinutes = max(out.longestStretchMinutes, stretchMinutes)
        out.days = dayOrdinals.count
        out.interKeyGaps = ikN
        if ikN > 1 {
            let mean = ikSum / Double(ikN)
            out.interKeyMean = mean
            let variance = max(0, (ikSumSq - Double(ikN) * mean * mean) / Double(ikN - 1))
            out.interKeySD = variance.squareRoot()
        }
        return out
    }
}
