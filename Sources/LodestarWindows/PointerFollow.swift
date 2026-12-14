import CoreGraphics

public enum PointerFollow {
    public static func destination(pointer: CGPoint, window: CGRect, displays: [CGRect]) -> CGPoint? {
        var home: (bounds: CGRect, overlap: CGRect)?
        var largest: CGFloat = 0
        for bounds in displays {
            let overlap = bounds.intersection(window)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > largest {
                (home, largest) = ((bounds, overlap), area)
            }
        }
        guard let home, !home.bounds.contains(pointer) else { return nil }
        return CGPoint(x: home.overlap.midX, y: home.overlap.midY)
    }
}
