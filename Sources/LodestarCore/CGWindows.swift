import CoreGraphics
import Foundation

public struct CGWindowRecord {
    public let id: CGWindowID
    public let pid: pid_t
    public let ownerName: String
    public let bounds: CGRect
    public let layer: Int
}

public enum CGWindows {
    private static func rawInfo(onScreenOnly: Bool) -> [[String: Any]] {
        var option: CGWindowListOption = [.excludeDesktopElements]
        if onScreenOnly {
            option.insert(.optionOnScreenOnly)
        }
        return CGWindowListCopyWindowInfo(option, kCGNullWindowID) as? [[String: Any]] ?? []
    }

    public static func list(onScreenOnly: Bool = true) -> [CGWindowRecord] {
        rawInfo(onScreenOnly: onScreenOnly).compactMap { info in
            guard
                let id = info[kCGWindowNumber as String] as? CGWindowID,
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else { return nil }
            return CGWindowRecord(
                id: id,
                pid: pid,
                ownerName: info[kCGWindowOwnerName as String] as? String ?? "?",
                bounds: bounds,
                layer: info[kCGWindowLayer as String] as? Int ?? 0,
            )
        }
    }

    public static func liveIDs(onScreenOnly: Bool = false) -> Set<CGWindowID> {
        Set(rawInfo(onScreenOnly: onScreenOnly)
            .compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    }

    public static func layer(of id: CGWindowID) -> Int? {
        (CGWindowListCreateDescriptionFromArray([id] as CFArray) as? [[String: Any]])?
            .first?[kCGWindowLayer as String] as? Int
    }

    public static func contains(_ id: CGWindowID, onScreenOnly: Bool = false) -> Bool {
        liveIDs(onScreenOnly: onScreenOnly).contains(id)
    }
}
