import AppKit
import CoreGraphics

public enum Displays {
    public static func visibleFrame(containing rect: CGRect) -> CGRect {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return unionBounds() }
        let primaryHeight = primary.frame.maxY

        func toQuartz(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
        }

        let candidate = screens.first { toQuartz($0.frame).intersects(rect) }
            ?? NSScreen.main
            ?? primary
        return toQuartz(candidate.visibleFrame)
    }

    public static func allBounds() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success, count > 0 else {
            return []
        }
        return (0 ..< Int(count)).map { CGDisplayBounds(ids[$0]) }
    }

    public static func unionBounds() -> CGRect {
        allBounds().reduce(.null) { $0.union($1) }
    }

    public struct DisplayInfo: Equatable, Sendable {
        public let id: CGDirectDisplayID
        public let bounds: CGRect
    }

    public static func ordered() -> [DisplayInfo] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success, count > 0 else {
            return []
        }
        return (0 ..< Int(count))
            .map { DisplayInfo(id: ids[$0], bounds: CGDisplayBounds(ids[$0])) }
            .sorted {
                if $0.bounds.minX != $1.bounds.minX {
                    return $0.bounds.minX < $1.bounds.minX
                }
                return $0.bounds.minY < $1.bounds.minY
            }
    }

    public static func display(containing rect: CGRect) -> DisplayInfo? {
        let displays = ordered()
        if let best = displays.max(by: {
            area($0.bounds.intersection(rect)) < area($1.bounds.intersection(rect))
        }), area(best.bounds.intersection(rect)) > 0 {
            return best
        }
        return displays.min {
            distance($0.bounds, to: rect) < distance($1.bounds, to: rect)
        }
    }

    public static func uuid(for id: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    public static func neighbor(of display: DisplayInfo, direction: Int) -> DisplayInfo? {
        let displays = ordered()
        guard displays.count > 1,
              let index = displays.firstIndex(of: display) else { return nil }
        return displays[(index + direction + displays.count) % displays.count]
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull || rect.isEmpty ? 0 : rect.width * rect.height
    }

    private static func distance(_ bounds: CGRect, to rect: CGRect) -> CGFloat {
        let dx = bounds.midX - rect.midX
        let dy = bounds.midY - rect.midY
        return dx * dx + dy * dy
    }

    public static func parkingPosition(padding: CGFloat = 128) -> CGPoint {
        let union = unionBounds()
        return CGPoint(x: union.maxX + padding, y: union.maxY + padding)
    }
}
