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
        var option: CGWindowListOption = [.excludeDesktopElements]
        if onScreenOnly {
            option.insert(.optionOnScreenOnly)
        }
        guard let array = CGWindowListCopyWindowInfo(option, kCGNullWindowID) else { return [] }
        let count = CFArrayGetCount(array)
        var ids = Set<CGWindowID>()
        ids.reserveCapacity(count)
        let key = Unmanaged.passUnretained(kCGWindowNumber).toOpaque()
        for index in 0 ..< count {
            guard let rawDict = CFArrayGetValueAtIndex(array, index) else { continue }
            let dict = Unmanaged<CFDictionary>.fromOpaque(rawDict).takeUnretainedValue()
            guard let rawNum = CFDictionaryGetValue(dict, key) else { continue }
            let num = Unmanaged<CFNumber>.fromOpaque(rawNum).takeUnretainedValue()
            var value: UInt32 = 0
            if CFNumberGetValue(num, .sInt32Type, &value) {
                ids.insert(value)
            }
        }
        return ids
    }

    public static func layer(of id: CGWindowID) -> Int? {
        (CGWindowListCreateDescriptionFromArray([id] as CFArray) as? [[String: Any]])?
            .first?[kCGWindowLayer as String] as? Int
    }

    public static func contains(_ id: CGWindowID, onScreenOnly: Bool = false) -> Bool {
        if !onScreenOnly {
            guard let array = CGWindowListCreateDescriptionFromArray([id] as CFArray) else { return false }
            return CFArrayGetCount(array) > 0
        }
        return liveIDs(onScreenOnly: true).contains(id)
    }
}
