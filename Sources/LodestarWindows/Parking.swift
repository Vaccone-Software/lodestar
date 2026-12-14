import AppKit
import CoreGraphics
import LodestarCore

/// AppKit clamps a fully off-screen frame, so a parked window keeps a 1pt sliver at its display's corner.
public final class ParkingLot {
    public private(set) var spots: [CGWindowID: CGRect] = [:]

    private let mover: WindowMoving
    private let bounds: () -> [CGRect]

    private let moveQueue: DispatchQueue?

    public init(mover: WindowMoving = AXMover(), bounds: @escaping () -> [CGRect] = Displays.allBounds,
                moveQueue: DispatchQueue? = nil)
    {
        self.moveQueue = moveQueue
        self.mover = mover
        self.bounds = bounds
    }

    public static func parkPosition(on display: CGRect) -> CGPoint {
        CGPoint(x: display.maxX - 1, y: display.maxY - 30)
    }

    public func isParked(_ id: CGWindowID) -> Bool {
        spots[id] != nil
    }

    @discardableResult
    public func park(_ window: WindowModel.Window) -> Bool {
        guard spots[window.id] == nil else { return true }
        guard window.isAlive else { return false }
        let allBounds = bounds()
        // With no display attached (around sleep) the union is CGRect.null, and AX accepts the (inf, inf) it yields.
        guard let display = allBounds.first(where: { $0.intersects(window.frame) })
            ?? allBounds.first
        else {
            Log.error("park: no display to park onto", ["window": window.id])
            return false
        }
        // Through the mover: its setters suppress the AXEnhancedUserInterface move animation, so a park snaps.
        let target = Self.parkPosition(on: display)
        let original = window.frame
        spots[window.id] = original
        let id = window.id
        let ok = write({ [mover] in mover.setPosition(window, target) }) { [weak self] in
            guard let self, spots[id] == original else { return }
            spots.removeValue(forKey: id)
        }
        if !ok {
            spots.removeValue(forKey: id)
        }
        return ok
    }

    private func write(_ work: @escaping @Sendable () -> Bool, onFailure: @escaping () -> Void) -> Bool {
        guard let moveQueue else { return work() }
        let failed = MainQueueOnly(value: onFailure)
        moveQueue.async {
            if !work() {
                DispatchQueue.main.async { failed.value() }
            }
        }
        return true
    }

    public func waitForWrites() {
        moveQueue?.sync {}
    }

    @discardableResult
    public func unpark(_ window: WindowModel.Window) -> Bool {
        guard let original = spots[window.id] else { return true }
        guard window.isAlive else {
            spots.removeValue(forKey: window.id)
            return false
        }
        spots.removeValue(forKey: window.id)
        let frame = restorable(original)
        return write({ [mover] in mover.setFrame(window, frame) }) {
            Log.error("unpark: the app refused the frame", ["window": window.id])
        }
    }

    private func restorable(_ frame: CGRect) -> CGRect {
        let allBounds = bounds()
        let live = allBounds.first { $0.intersects(frame) }
        let degenerate = frame.width < 8 || frame.height < 8

        if live != nil, !degenerate {
            return frame
        }

        guard let home = live ?? allBounds.first else { return frame }
        var out = frame
        if degenerate {
            out.size = CGSize(width: 320, height: 240)
        }
        out.size.width = min(out.width, home.width)
        out.size.height = min(out.height, home.height)
        out.origin.x = min(max(out.minX, home.minX), home.maxX - out.width)
        out.origin.y = min(max(out.minY, home.minY), home.maxY - out.height)
        return out
    }

    public func claim(_ id: CGWindowID) {
        spots.removeValue(forKey: id)
    }

    public func forget(_ id: CGWindowID) {
        spots.removeValue(forKey: id)
    }

    public func snapshot() -> [CGWindowID: CGRect] {
        spots
    }

    public func adopt(_ state: [CGWindowID: CGRect]) {
        spots.merge(state) { current, _ in current }
    }
}
