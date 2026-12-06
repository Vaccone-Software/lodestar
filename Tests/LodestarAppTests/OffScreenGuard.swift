import AppKit
import CoreGraphics
import XCTest

enum OffScreenGuard {
    struct Finding: Hashable {
        let window: String
        let frame: NSRect
        let display: NSRect

        var message: String {
            "\(window) is at \(Self.show(frame)), on a real display (\(Self.show(display))). Under a test run a "
                + "surface is laid out on the stand-in display (Screens.standIn, Stage.screen); route the window "
                + "through it, never around the guard."
        }

        private static func show(_ rect: NSRect) -> String {
            "(\(Int(rect.minX)), \(Int(rect.minY)), \(Int(rect.width)) by \(Int(rect.height)))"
        }
    }

    static var realDisplays: (frames: [NSRect], primaryHeight: CGFloat) {
        let screens = NSScreen.screens
        return (screens.map(\.frame), screens.first?.frame.maxY ?? 0)
    }

    static func findings(
        windows: [NSWindow] = NSApp?.windows ?? [],
        displays: [NSRect] = realDisplays.frames,
        primaryHeight: CGFloat = realDisplays.primaryHeight,
        server: [[String: Any]] = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [],
    ) -> [Finding] {
        func crossing(_ frame: NSRect) -> NSRect? {
            displays.first { $0.intersects(frame) }
        }
        var found: [Finding] = []
        var known = Set<Int>()
        for window in windows {
            known.insert(window.windowNumber)
            guard window.isVisible, let display = crossing(window.frame) else { continue }
            let title = window.title.isEmpty ? "" : " \"\(window.title)\""
            found.append(Finding(window: "\(type(of: window))\(title)", frame: window.frame, display: display))
        }
        for entry in server {
            guard let pid = entry[kCGWindowOwnerPID as String] as? Int32, pid == getpid(),
                  let number = entry[kCGWindowNumber as String] as? Int, !known.contains(number),
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let quartz = CGRect(dictionaryRepresentation: bounds) else { continue }
            let frame = NSRect(x: quartz.minX, y: primaryHeight - quartz.maxY, width: quartz.width, height: quartz.height)
            guard let display = crossing(frame) else { continue }
            let name = entry[kCGWindowName as String] as? String ?? ""
            let layer = entry[kCGWindowLayer as String] as? Int ?? 0
            found.append(Finding(window: "window \(number)\(name.isEmpty ? "" : " \"\(name)\"") on layer \(layer) (not an NSWindow)",
                                 frame: frame, display: display))
        }
        return found
    }

    private nonisolated(unsafe) static var seen = Set<Finding>()
    private nonisolated(unsafe) static var watching = false

    static func watch() {
        guard !watching else { return }
        watching = true
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue, true, 0,
        ) { _, _ in
            guard NSApp != nil else { return }
            let displays = realDisplays.frames
            for window in NSApp.windows where window.isVisible {
                if let display = displays.first(where: { $0.intersects(window.frame) }) {
                    let title = window.title.isEmpty ? "" : " \"\(window.title)\""
                    seen.insert(Finding(window: "\(type(of: window))\(title)", frame: window.frame, display: display))
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    static func begin() {
        seen.removeAll()
    }

    static func violations() -> [String] {
        let all = Set(findings()).union(seen)
        seen.removeAll()
        let displays = realDisplays.frames
        for window in NSApp?.windows ?? [] where window.isVisible && displays.contains(where: { $0.intersects(window.frame) }) {
            window.orderOut(nil)
        }
        return all.map(\.message).sorted()
    }
}
