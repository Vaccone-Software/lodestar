import ApplicationServices
import CoreGraphics
import Foundation

public enum ScrollAreas {
    public struct Pane {
        public let element: AXUIElement
        public let frame: CGRect
    }

    public static func panes(of window: AXUIElement) -> [Pane] {
        var found: [Pane] = []
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0

        while !queue.isEmpty, visited < 600, found.count < 10 {
            let (element, depth) = queue.removeFirst()
            visited += 1

            if AX.string(element, kAXRoleAttribute) == "AXScrollArea" {
                if let position = AX.point(element, kAXPositionAttribute),
                   let size = AX.size(element, kAXSizeAttribute),
                   size.width > 80, size.height > 80
                {
                    found.append(Pane(element: element, frame: CGRect(origin: position, size: size)))
                }
                continue
            }
            if depth < 8, let children = AX.elements(element, kAXChildrenAttribute) {
                for child in children.prefix(40) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return found
    }

    @discardableResult
    public static func jumpToEnd(_ pane: AXUIElement, bottom: Bool) -> Bool {
        guard let bar = AX.element(pane, kAXVerticalScrollBarAttribute) else { return false }
        let value = NSNumber(value: bottom ? 1.0 : 0.0)
        return AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, value) == .success
    }

    @discardableResult
    public static func jumpToSide(_ pane: AXUIElement, left: Bool) -> Bool {
        guard let bar = AX.element(pane, kAXHorizontalScrollBarAttribute) else { return false }
        let value = NSNumber(value: left ? 0.0 : 1.0)
        return AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, value) == .success
    }
}
