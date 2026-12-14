import Foundation
import Stoic
import StoicTime

public enum Circadian {
    public static let dayStartHour = 4

    public struct Profile: Equatable {
        public var days = 0
        public var averageDay = [Double](repeating: 0, count: 24)

        public var interdailyStability: Double?
        public var intradailyVariability: Double?
        public var m10: Double?
        public var m10Hour: Int?
        public var l5: Double?
        public var l5Hour: Int?
        public var relativeAmplitude: Double?

        public var onsetHour: Double?
        public var offsetHour: Double?
        public var midpointHour: Double?
        public var workMidpointHour: Double?
        public var freeMidpointHour: Double?
        public var socialJetlagHours: Double? {
            guard let work = workMidpointHour, let free = freeMidpointHour else { return nil }
            return abs(free - work)
        }
    }

    struct Day {
        var ordinal: Int
        var hours = [Double](repeating: 0, count: 24)
        var firstOffset: Double?
        var lastOffset: Double?
        var weekend = false
        var total: Double {
            hours.reduce(0, +)
        }
    }

    public static func profile(events: [ObservationEvent], days: Int,
                               now: Date = Moment.now.date,
                               calendar: Calendar = .current) -> Profile?
    {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let pulses = events.filter { $0.kind == .pulse && $0.t >= cutoff }
            .sorted { $0.t < $1.t }
        guard !pulses.isEmpty else { return nil }

        var table: [Int: Day] = [:]
        for pulse in pulses {
            let minutes = Double(pulse.activeMinutes ?? 0)
            guard minutes > 0 else { continue }
            let span = min(HealthPulse.windowSeconds,
                           max(60, Double(pulse.activeMinutes ?? 1) * 60))
            for (hourDate, share) in hourShares(from: pulse.t, span: span, calendar: calendar) {
                let ordinal = dayOrdinal(hourDate, calendar: calendar)
                var day = table[ordinal] ?? blankDay(ordinal: ordinal, at: hourDate, calendar: calendar)
                let hour = calendar.component(.hour, from: hourDate)
                day.hours[hour] += minutes * share
                table[ordinal] = day
            }
            let ordinal = dayOrdinal(pulse.t, calendar: calendar)
            var day = table[ordinal] ?? blankDay(ordinal: ordinal, at: pulse.t, calendar: calendar)
            let offset = minutesSinceDayStart(pulse.t, calendar: calendar)
            day.firstOffset = min(day.firstOffset ?? offset, offset)
            day.lastOffset = max(day.lastOffset ?? offset, offset + minutes)
            table[ordinal] = day
        }

        let sorted = table.values.filter { $0.total > 0 }.sorted { $0.ordinal < $1.ordinal }
        guard !sorted.isEmpty else { return nil }

        var out = Profile()
        out.days = sorted.count
        for hour in 0 ..< 24 {
            out.averageDay[hour] = sorted.map { $0.hours[hour] }.reduce(0, +) / Double(sorted.count)
        }

        let series = sorted.flatMap(\.hours)
        out.interdailyStability = stability(series: series, averageDay: out.averageDay)
        out.intradailyVariability = variability(series: series)

        if let window = extreme(out.averageDay, width: 10, highest: true) {
            out.m10 = window.mean
            out.m10Hour = window.start
        }
        if let window = extreme(out.averageDay, width: 5, highest: false) {
            out.l5 = window.mean
            out.l5Hour = window.start
        }
        if let m10 = out.m10, let l5 = out.l5, m10 + l5 > 0 {
            out.relativeAmplitude = (m10 - l5) / (m10 + l5)
        }

        let onsets = sorted.compactMap(\.firstOffset)
        let offsets = sorted.compactMap(\.lastOffset)
        if !onsets.isEmpty {
            out.onsetHour = Double(dayStartHour) + onsets.reduce(0, +) / Double(onsets.count) / 60
        }
        if !offsets.isEmpty {
            out.offsetHour = Double(dayStartHour) + offsets.reduce(0, +) / Double(offsets.count) / 60
        }
        out.midpointHour = midpoint(of: sorted)
        let work = sorted.filter { !$0.weekend }
        let free = sorted.filter(\.weekend)
        if work.count >= 2 {
            out.workMidpointHour = midpoint(of: work)
        }
        if free.count >= 2 {
            out.freeMidpointHour = midpoint(of: free)
        }
        return out
    }

    static func midpoint(of days: [Day]) -> Double? {
        var weight = 0.0
        var sum = 0.0
        for day in days {
            for hour in 0 ..< 24 where day.hours[hour] > 0 {
                var position = Double(hour) - Double(dayStartHour)
                if position < 0 {
                    position += 24
                }
                sum += (position + 0.5) * day.hours[hour]
                weight += day.hours[hour]
            }
        }
        guard weight > 0 else { return nil }
        return Double(dayStartHour) + sum / weight
    }

    static func stability(series: [Double], averageDay: [Double]) -> Double? {
        let n = series.count
        guard n >= 48 else { return nil }
        let mean = series.reduce(0, +) / Double(n)
        let total = series.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        guard total > 0 else { return nil }
        let across = averageDay.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        return (Double(n) * across) / (24 * total)
    }

    static func variability(series: [Double]) -> Double? {
        let n = series.count
        guard n >= 48 else { return nil }
        let mean = series.reduce(0, +) / Double(n)
        let total = series.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        guard total > 0 else { return nil }
        var steps = 0.0
        for i in 1 ..< n {
            let delta = series[i] - series[i - 1]
            steps += delta * delta
        }
        return (Double(n) * steps) / (Double(n - 1) * total)
    }

    static func extreme(_ averageDay: [Double], width: Int,
                        highest: Bool) -> (start: Int, mean: Double)?
    {
        guard averageDay.count == 24, width > 0, width <= 24 else { return nil }
        var best: (start: Int, mean: Double)?
        for start in 0 ..< 24 {
            var sum = 0.0
            for offset in 0 ..< width {
                sum += averageDay[(start + offset) % 24]
            }
            let mean = sum / Double(width)
            if let current = best {
                if highest ? mean > current.mean : mean < current.mean {
                    best = (start, mean)
                }
            } else {
                best = (start, mean)
            }
        }
        return best
    }

    static func hourShares(from start: Date, span: Double,
                           calendar: Calendar) -> [(Date, Double)]
    {
        guard span > 0 else { return [(start, 1)] }
        var out: [(Date, Double)] = []
        var cursor = start
        let end = start.addingTimeInterval(span)
        while cursor < end {
            let nextHour = calendar.date(bySetting: .minute, value: 0,
                                         of: cursor.addingTimeInterval(3600))
                .map { calendar.date(bySetting: .second, value: 0, of: $0) ?? $0 }
                ?? cursor.addingTimeInterval(3600)
            let slice = min(end, nextHour)
            let seconds = slice.timeIntervalSince(cursor)
            if seconds > 0 {
                out.append((cursor, seconds / span))
            }
            guard slice > cursor else { break }
            cursor = slice
        }
        return out.isEmpty ? [(start, 1)] : out
    }

    static func dayOrdinal(_ date: Date, calendar: Calendar) -> Int {
        let shifted = DayFile.countingDay(of: date, calendar: calendar, startHour: dayStartHour)
        var components = calendar.dateComponents([.year, .month, .day], from: shifted)
        components.timeZone = calendar.timeZone
        let day = calendar.date(from: components) ?? shifted
        return Int(day.timeIntervalSince1970 / 86400)
    }

    static func minutesSinceDayStart(_ date: Date, calendar: Calendar) -> Double {
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        var position = Double(hour * 60 + minute) - Double(dayStartHour * 60)
        if position < 0 {
            position += 24 * 60
        }
        return position
    }

    static func blankDay(ordinal: Int, at date: Date, calendar: Calendar) -> Day {
        var day = Day(ordinal: ordinal)
        let shifted = DayFile.countingDay(of: date, calendar: calendar, startHour: dayStartHour)
        let weekday = calendar.component(.weekday, from: shifted)
        day.weekend = (weekday == 1 || weekday == 7)
        return day
    }
}
