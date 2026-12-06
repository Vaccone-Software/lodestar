import CoreGraphics

public enum Sweep {
    public struct Candidate: Equatable {
        public let id: CGWindowID
        public let frame: CGRect
        public let isAlive: Bool
        public let isMinimized: Bool

        public init(id: CGWindowID, frame: CGRect, isAlive: Bool, isMinimized: Bool) {
            self.id = id
            self.frame = frame
            self.isAlive = isAlive
            self.isMinimized = isMinimized
        }
    }

    public static func windows(claimed: Set<CGWindowID>, summoned: CGWindowID,
                               members: Set<CGWindowID>, parked: Set<CGWindowID>,
                               display: CGRect,
                               among candidates: [Candidate]) -> [CGWindowID]
    {
        candidates.filter { window in
            window.id != summoned
                && claimed.contains(window.id)
                && !members.contains(window.id)
                && !parked.contains(window.id)
                && window.isAlive
                && !window.isMinimized
                && window.frame.intersects(display)
        }.map(\.id).sorted()
    }
}
