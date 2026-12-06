import AppKit
import Stoic
import StoicTime
import Synchronization

public enum ActivePolicy {
    private struct State {
        var cachedPresentation: (frame: NSRect, at: Date)?
        var frameOverride: NSRect?
    }

    private static let state = Mutex(State())

    public static func appKitScreen(fallbackFrom layout: LayoutController?) -> Screens.Screen? {
        if let location = CGEvent(source: nil)?.location,
           let display = Displays.display(containing: CGRect(origin: location, size: CGSize(width: 1, height: 1))),
           let screen = screen(for: display.id)
        {
            return screen
        }
        if let display = layout?.activeDisplay(), let screen = screen(for: display.id) {
            return screen
        }
        return Screens.main ?? Screens.primary
    }

    public static func screen(for id: CGDirectDisplayID) -> Screens.Screen? {
        Screens.screen(for: id)
    }

    public static var presentationFrame: NSRect {
        if let frameOverride {
            return frameOverride
        }
        let now = Moment.now.date
        if let cached = state.withLock({ $0.cachedPresentation }), now.timeIntervalSince(cached.at) < 0.25 {
            return cached.frame
        }
        let frame = (appKitScreen(fallbackFrom: nil) ?? Screens.primary)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        state.withLock { $0.cachedPresentation = (frame, now) }
        return frame
    }

    public static var frameOverride: NSRect? {
        get { state.withLock { $0.frameOverride } }
        set { state.withLock { $0.frameOverride = newValue } }
    }
}
