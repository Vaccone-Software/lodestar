import CoreGraphics
import Foundation

public enum SyntheticPointer {
    public struct Step: Equatable {
        public let type: CGEventType
        public let point: CGPoint
        public let flags: CGEventFlags

        public init(_ type: CGEventType, _ point: CGPoint, flags: CGEventFlags = []) {
            self.type = type
            self.point = point
            self.flags = flags
        }
    }

    public static func click(at point: CGPoint, right: Bool = false, command: Bool = false) -> [Step] {
        let flags: CGEventFlags = command && !right ? .maskCommand : []
        return [Step(.mouseMoved, point),
                Step(right ? .rightMouseDown : .leftMouseDown, point, flags: flags),
                Step(right ? .rightMouseUp : .leftMouseUp, point, flags: flags)]
    }

    public static func drag(from start: CGPoint, to end: CGPoint) -> [Step] {
        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        return [Step(.mouseMoved, start),
                Step(.leftMouseDown, start),
                Step(.leftMouseDragged, mid),
                Step(.leftMouseDragged, end),
                Step(.leftMouseUp, end)]
    }

    public static func home(_ origin: CGPoint) -> [Step] {
        [Step(.mouseMoved, origin)]
    }
}

public extension CGEventFlags {
    var withoutModifiers: CGEventFlags {
        subtracting([.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn])
    }
}
