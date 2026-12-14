import ApplicationServices
import CoreGraphics

// stoic:allow(unchecked-sendable): an AXUIElement is an immutable CF handle to an object in another process, and this code keeps no state on it, so passing it between threads shares nothing of ours to race on
extension AXUIElement: @retroactive @unchecked Sendable {}

public enum AX {
    /// A timeout set on the system-wide element becomes the whole process's AX timeout; set it on the element returned.
    public static func systemWide() -> AXUIElement {
        AXUIElementCreateSystemWide()
    }

    public static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        guard !HungApps.shared.skips(element) else { return nil }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        HungApps.shared.heard(error, from: element)
        guard error == .success else { return nil }
        return value
    }

    /// Fetch several attributes in one AX IPC. Missing or errored entries return `nil` at their slot.
    public static func copyMultiple(_ element: AXUIElement, _ attributes: [String]) -> [CFTypeRef?]? {
        guard !HungApps.shared.skips(element) else { return nil }
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &values)
        HungApps.shared.heard(error, from: element)
        guard error == .success, let values else { return nil }
        let count = CFArrayGetCount(values)
        var out: [CFTypeRef?] = []
        out.reserveCapacity(count)
        let axValueType = AXValueGetTypeID()
        for index in 0 ..< count {
            guard let raw = CFArrayGetValueAtIndex(values, index) else {
                out.append(nil)
                continue
            }
            let item = Unmanaged<CFTypeRef>.fromOpaque(raw).takeUnretainedValue()
            if CFGetTypeID(item) == axValueType, AXValueGetType(item as! AXValue) == .axError {
                out.append(nil)
            } else {
                out.append(item)
            }
        }
        return out
    }

    public static func point(from value: CFTypeRef?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    public static func size(from value: CFTypeRef?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    private static func write(_ element: AXUIElement, _ attribute: String, _ value: CFTypeRef) -> Bool {
        guard !HungApps.shared.skips(element) else { return false }
        let error = AXUIElementSetAttributeValue(element, attribute as CFString, value)
        HungApps.shared.heard(error, from: element)
        return error == .success
    }

    public static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        copy(element, attribute) as? String
    }

    public static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        copy(element, attribute) as? Bool
    }

    public static func int(_ element: AXUIElement, _ attribute: String) -> Int? {
        copy(element, attribute) as? Int
    }

    public static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        copy(element, attribute) as? [AXUIElement]
    }

    public static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    public static func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        guard AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    public static func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        var size = CGSize.zero
        guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    @discardableResult
    public static func set(_ element: AXUIElement, _ attribute: String, to point: CGPoint) -> Bool {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return write(element, attribute, value)
    }

    @discardableResult
    public static func set(_ element: AXUIElement, _ attribute: String, to size: CGSize) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return write(element, attribute, value)
    }

    @discardableResult
    public static func set(_ element: AXUIElement, _ attribute: String, to flag: Bool) -> Bool {
        write(element, attribute, flag ? kCFBooleanTrue : kCFBooleanFalse)
    }
}

/// The AX timeout is process-wide; 0.25 s keeps ~11 calls to one hung app inside the main-thread watchdog.
public let globalAXTimeout: Float = 0.25

public func setGlobalAXTimeout(_ seconds: Float = globalAXTimeout) {
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), seconds)
}

public extension CGRect {
    var isOnAScreensScale: Bool {
        [minX, minY, width, height].allSatisfy { $0.isFinite && abs($0) < 1_000_000 }
    }
}
