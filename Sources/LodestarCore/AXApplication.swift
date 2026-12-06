import AppKit
import ApplicationServices

public struct AXApplication {
    public let runningApplication: NSRunningApplication
    public let element: AXUIElement

    public init(_ app: NSRunningApplication) {
        runningApplication = app
        element = AXUIElementCreateApplication(app.processIdentifier)
    }

    public var pid: pid_t {
        runningApplication.processIdentifier
    }

    public var bundleID: String? {
        runningApplication.bundleIdentifier
    }

    public var name: String {
        runningApplication.localizedName ?? "pid \(pid)"
    }

    public func windows() -> [AXWindow]? {
        guard let elements = AX.elements(element, kAXWindowsAttribute) else { return nil }
        return elements.compactMap { AXWindow(element: $0) }
    }

    public func unbridgedWindowCount() -> Int {
        guard let elements = AX.elements(element, kAXWindowsAttribute) else { return 0 }
        return elements.filter { windowID(of: $0) == nil }.count
    }

    public func focusedWindow() -> AXWindow? {
        guard let focused = AX.element(element, kAXFocusedWindowAttribute) else { return nil }
        return AXWindow(element: focused)
    }

    public func focusedOrFirstWindow() -> AXWindow? {
        focusedWindow() ?? windows()?.first
    }

    public static func regularApps() -> [AXApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map { AXApplication($0) }
    }

    public static func visibleApps() -> [AXApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy != .prohibited }
            .map { AXApplication($0) }
    }
}
