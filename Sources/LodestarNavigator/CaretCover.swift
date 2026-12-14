import AppKit
import LodestarWindows

enum CaretCover {
    static func verdict(block: NSRect, primaryHeight: CGFloat) -> String {
        let system = AX.systemWide()
        guard let focused = AX.element(system, kAXFocusedUIElementAttribute as String) else { return "unknown" }
        // AX rects are measured from the primary display's top-left; AppKit's from its bottom-left.
        func flipped(_ rect: CGRect) -> NSRect {
            NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        }
        if let caret = caretBounds(focused), caret.width >= 0, caret.height > 0 {
            return flipped(caret).insetBy(dx: -1, dy: 0).intersects(block) ? "caret covered" : "caret clear"
        }
        if let origin = AX.point(focused, kAXPositionAttribute as String),
           let size = AX.size(focused, kAXSizeAttribute as String), size.width > 0, size.height > 0
        {
            return flipped(CGRect(origin: origin, size: size)).intersects(block) ? "field covered" : "field clear"
        }
        return "unknown"
    }

    private static func caretBounds(_ element: AXUIElement) -> CGRect? {
        guard let raw = AX.copy(element, kAXSelectedTextRangeAttribute as String),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return nil }
        var probe = CFRange(location: range.location, length: max(range.length, 1))
        guard let parameter = AXValueCreate(.cfRange, &probe) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
                  element, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &out,
              ) == .success,
              let value = out, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }
}
