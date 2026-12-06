import ApplicationServices
import CoreGraphics

public struct AXWindow {
    public let element: AXUIElement
    public let id: CGWindowID

    public init?(element: AXUIElement) {
        guard let id = windowID(of: element) else { return nil }
        self.element = element
        self.id = id
    }

    public var title: String? {
        AX.string(element, kAXTitleAttribute)
    }

    public var subrole: String? {
        AX.string(element, kAXSubroleAttribute)
    }

    public var isMinimized: Bool {
        AX.bool(element, kAXMinimizedAttribute) ?? false
    }

    public var position: CGPoint? {
        AX.point(element, kAXPositionAttribute)
    }

    public var size: CGSize? {
        AX.size(element, kAXSizeAttribute)
    }

    public var frame: CGRect? {
        guard let position, let size else { return nil }
        return CGRect(origin: position, size: size)
    }

    @discardableResult
    public func setPosition(_ point: CGPoint) -> Bool {
        withoutMoveAnimation { AX.set(element, kAXPositionAttribute, to: point) }
    }

    /// macOS clamps a size to the display the window is on now, so a cross-display move sets size, position, size.
    @discardableResult
    public func setFrame(_ frame: CGRect) -> Bool {
        withoutMoveAnimation {
            let sizedFirst = AX.set(element, kAXSizeAttribute, to: frame.size)
            let positioned = AX.set(element, kAXPositionAttribute, to: frame.origin)
            let sizedAgain = AX.set(element, kAXSizeAttribute, to: frame.size)
            return sizedFirst && positioned && sizedAgain
        }
    }

    /// With AXEnhancedUserInterface on (VoiceOver and similar), macOS animates AX moves; drop it for the move.
    private func withoutMoveAnimation(_ mutate: () -> Bool) -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return mutate() }
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        let enhanced = AXUIElementCopyAttributeValue(app, "AXEnhancedUserInterface" as CFString, &value) == .success
            && (value as? Bool) == true
        guard enhanced else { return mutate() }
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        let result = mutate()
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        return result
    }

    @discardableResult
    public func raise() -> Bool {
        guard !HungApps.shared.skips(element) else { return false }
        let error = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        HungApps.shared.heard(error, from: element)
        return error == .success
    }

    @discardableResult
    public func setMinimized(_ minimized: Bool) -> Bool {
        AX.set(element, kAXMinimizedAttribute, to: minimized)
    }

    @discardableResult
    public func makeMain() -> Bool {
        AX.set(element, kAXMainAttribute, to: true)
    }
}
