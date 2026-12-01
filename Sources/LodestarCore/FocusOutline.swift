import CoreGraphics

public enum FocusOutline {
    public static let tolerance: CGFloat = 2

    public static func frame(focused: WindowModel.Window?, members: [CGWindowID],
                             placed: CGRect?, stack: [CGWindowRecord]) -> CGRect? {
        guard let focused, focused.isAlive, !focused.isMinimized,
              members.count >= 2, members.contains(focused.id),
              let placed, stands(focused.frame, at: placed) else { return nil }
        guard let index = stack.firstIndex(where: { $0.id == focused.id }) else { return nil }
        let inner = focused.frame.insetBy(dx: tolerance, dy: tolerance)
        let covered = stack[..<index].contains { record in
            record.layer == 0 && record.pid != focused.pid && record.bounds.intersects(inner)
        }
        return covered ? nil : focused.frame
    }

    public static func stands(_ frame: CGRect, at placed: CGRect) -> Bool {
        abs(frame.minX - placed.minX) <= tolerance && abs(frame.minY - placed.minY) <= tolerance
            && abs(frame.width - placed.width) <= tolerance && abs(frame.height - placed.height) <= tolerance
    }
}
