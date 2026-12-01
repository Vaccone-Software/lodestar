import Foundation
import StoicTime

extension TimeZone {
    public static var device: TimeZone { TimeZone(TimeZoneID.device) ?? .gmt }
}

extension Calendar {
    public static var device: Calendar {
        var calendar = Locale.current.calendar
        calendar.timeZone = .device
        return calendar
    }
}
