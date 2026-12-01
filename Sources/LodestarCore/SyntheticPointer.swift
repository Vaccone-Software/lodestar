import CoreGraphics
import Foundation

public enum SyntheticPointer {
    public struct Step: Equatable {
        public let type: CGEventType
        public let point: CGPoint

        public init(_ type: CGEventType, _ point: CGPoint) {
            self.type = type
            self.point = point
        }
    }

    public static func click(at point: CGPoint, right: Bool = false) -> [Step] {
        [Step(.mouseMoved, point),
         Step(right ? .rightMouseDown : .leftMouseDown, point),
         Step(right ? .rightMouseUp : .leftMouseUp, point)]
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

extension CGEventFlags {
    public var withoutModifiers: CGEventFlags {
        subtracting([.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn])
    }
}
