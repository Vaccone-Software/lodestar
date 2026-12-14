import Foundation
import StoicTime

public extension TimeZone {
    static var device: TimeZone {
        TimeZone(TimeZoneID.device) ?? .gmt
    }
}

public extension Calendar {
    static var device: Calendar {
        var calendar = Locale.current.calendar
        calendar.timeZone = .device
        return calendar
    }
}
