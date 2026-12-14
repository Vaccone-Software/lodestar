import CoreGraphics
import Darwin
import Foundation

package enum EventTime {
    @usableFromInline static let timebase: (numer: Double, denom: Double) = {
        var info = mach_timebase_info()
        mach_timebase_info(&info)
        return (Double(info.numer), Double(info.denom))
    }()

    static func seconds(ticks: Double) -> TimeInterval {
        ticks * timebase.numer / timebase.denom / 1e9
    }

    @inlinable package static func monotonic(of event: CGEvent, now: UInt64 = mach_absolute_time()) -> Double? {
        monotonic(stamp: event.timestamp, now: now)
    }

    @inlinable package static func monotonic(stamp: CGEventTimestamp, now: UInt64 = mach_absolute_time()) -> Double? {
        guard stamp != 0 else { return nil }
        let nowNanos = Double(now) * timebase.numer / timebase.denom
        let asNanos = Double(stamp)
        if abs(nowNanos - asNanos) <= 60e9 {
            return asNanos
        }
        let fromTicks = Double(stamp) * timebase.numer / timebase.denom
        if abs(nowNanos - fromTicks) <= 60e9 {
            return fromTicks
        }
        return nil
    }

    @usableFromInline static func nanoseconds(ticks: UInt64) -> Double {
        Double(ticks) * timebase.numer / timebase.denom
    }

    @inlinable package static func date(of event: CGEvent) -> Date? {
        age(of: event).map { Date(timeIntervalSinceNow: -$0) }
    }

    @inlinable package static func age(of event: CGEvent, now: UInt64 = mach_absolute_time()) -> TimeInterval? {
        guard let stamp = monotonic(of: event, now: now) else { return nil }
        return (nanoseconds(ticks: now) - stamp) / 1e9
    }

    @inlinable package static func interval(from start: (date: Date, stamp: Double?), to end: (date: Date, stamp: Double?)) -> TimeInterval {
        if let a = start.stamp, let b = end.stamp {
            return (b - a) / 1e9
        }
        return end.date.timeIntervalSince(start.date)
    }
}
