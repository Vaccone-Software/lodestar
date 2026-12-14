import AppKit
import LodestarCore

public enum Screens {
    public struct Screen: Equatable, Sendable {
        public var frame: NSRect
        public var visibleFrame: NSRect
        public var id: CGDirectDisplayID?

        public init(frame: NSRect, visibleFrame: NSRect, id: CGDirectDisplayID?) {
            self.frame = frame
            self.visibleFrame = visibleFrame
            self.id = id
        }

        init(_ screen: NSScreen) {
            self.init(frame: screen.frame, visibleFrame: screen.visibleFrame,
                      id: (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value)
        }
    }

    public static let standIn = NSRect(x: -40000, y: -40000, width: 1920, height: 1050)

    public static var all: [Screen] {
        if TestRun.active {
            return [Screen(frame: standIn, visibleFrame: standIn, id: nil)]
        }
        return NSScreen.screens.map(Screen.init)
    }

    public static var primary: Screen? {
        if TestRun.active {
            return all.first
        }
        return NSScreen.screens.first.map(Screen.init)
    }

    public static var main: Screen? {
        if TestRun.active {
            return primary
        }
        return NSScreen.main.map(Screen.init)
    }

    public static var primaryHeight: CGFloat {
        primary?.frame.maxY ?? 0
    }

    public static func screen(for id: CGDirectDisplayID) -> Screen? {
        all.first { $0.id == id }
    }

    public static func screen(containing point: NSPoint) -> Screen? {
        all.first { NSMouseInRect(point, $0.frame, false) }
    }
}
