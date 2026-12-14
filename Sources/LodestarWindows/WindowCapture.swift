import CoreGraphics
import Darwin

/// Looked up at run time: the SDK marks CGWindowListCreateImage unavailable, but CoreGraphics still exports it.
public enum WindowCapture {
    private typealias Create = @convention(c) (
        CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption
    ) -> Unmanaged<CGImage>?

    private static let create: Create? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else {
            return nil
        }
        return unsafeBitCast(symbol, to: Create.self)
    }()

    public static var isAvailable: Bool {
        create != nil
    }

    public static func image(_ bounds: CGRect, _ list: CGWindowListOption,
                             _ window: CGWindowID, _ options: CGWindowImageOption) -> CGImage?
    {
        create?(bounds, list, window, options)?.takeRetainedValue()
    }
}
