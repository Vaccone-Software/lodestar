import CoreGraphics

public protocol WindowMoving: AnyObject, Sendable {
    @discardableResult func setFrame(_ window: WindowModel.Window, _ frame: CGRect) -> Bool
    @discardableResult func setPosition(_ window: WindowModel.Window, _ point: CGPoint) -> Bool
    func raise(_ window: WindowModel.Window)
}

public final class AXMover: WindowMoving {
    public init() {}

    @discardableResult
    public func setFrame(_ window: WindowModel.Window, _ frame: CGRect) -> Bool {
        AXWindow(element: window.element)?.setFrame(frame) ?? false
    }

    @discardableResult
    public func setPosition(_ window: WindowModel.Window, _ point: CGPoint) -> Bool {
        AXWindow(element: window.element)?.setPosition(point) ?? false
    }

    public func raise(_ window: WindowModel.Window) {
        let ax = AXWindow(element: window.element)
        ax?.makeMain()
        ax?.raise()
    }
}

public struct DisplayOracle: Sendable {
    public var ordered: @Sendable () -> [Displays.DisplayInfo]
    public var visibleFrame: @Sendable (CGRect) -> CGRect
    public var displayContaining: @Sendable (CGRect) -> Displays.DisplayInfo?
    public var uuid: @Sendable (CGDirectDisplayID) -> String?

    public init(ordered: @escaping @Sendable () -> [Displays.DisplayInfo],
                visibleFrame: @escaping @Sendable (CGRect) -> CGRect,
                displayContaining: @escaping @Sendable (CGRect) -> Displays.DisplayInfo?,
                uuid: @escaping @Sendable (CGDirectDisplayID) -> String?)
    {
        self.ordered = ordered
        self.visibleFrame = visibleFrame
        self.displayContaining = displayContaining
        self.uuid = uuid
    }

    public static let live = DisplayOracle(
        ordered: Displays.ordered,
        visibleFrame: Displays.visibleFrame(containing:),
        displayContaining: Displays.display(containing:),
        uuid: Displays.uuid(for:),
    )
}

public protocol WindowQuerying: AnyObject {
    func window(_ id: CGWindowID) -> WindowModel.Window?
    var focusedWindow: WindowModel.Window? { get }
    func refreshFrames(_ ids: [CGWindowID], completion: @escaping () -> Void)
}

extension WindowModel: WindowQuerying {}
