import AppKit
import CoreGraphics
import LodestarCore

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

    public static func parkPosition(for size: CGSize, on home: CGRect, among displays: [CGRect]) -> CGPoint {
        let others = displays.filter { $0 != home }
        for display in [home] + others {
            let y = display.maxY - 30
            for x in [display.maxX - 1, display.minX - size.width + 1] {
                let landing = CGRect(origin: CGPoint(x: x, y: y), size: size)
                if !displays.contains(where: { $0 != display && $0.intersects(landing) }) {
                    return landing.origin
                }
            }
        }
        return CGPoint(x: home.maxX - 1, y: home.maxY - 30)
    }

    private func corner(for size: CGSize, from original: CGRect) -> CGPoint? {
        let displays = bounds()
        guard let home = displays.first(where: { $0.intersects(original) }) ?? displays.first else { return nil }
        return Self.parkPosition(for: size, on: home, among: displays)
    }

    public func isParked(_ id: CGWindowID) -> Bool {
        spots[id] != nil
    }

    @discardableResult
    public func park(_ window: WindowModel.Window) -> Bool {
        guard spots[window.id] == nil else { return true }
        guard window.isAlive else { return false }
        let original = window.frame
        guard let target = corner(for: original.size, from: original) else {
            Log.error("park: no display to park onto", ["window": window.id])
            return false
        }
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

    public func followDisplays(_ window: (CGWindowID) -> WindowModel.Window?) {
        for (id, original) in spots {
            guard let window = window(id), window.isAlive,
                  let target = corner(for: window.frame.size, from: original),
                  !Self.rests(window.frame.origin, at: target) else { continue }
            let refused = { Log.error("park: the app refused its new corner", ["window": id]) }
            if !write({ [mover] in mover.setPosition(window, target) }, onFailure: refused) {
                refused()
            }
        }
    }

    private static func rests(_ origin: CGPoint, at corner: CGPoint) -> Bool {
        let titleBarNudge: CGFloat = 8
        return abs(origin.x - corner.x) < 1 && abs(origin.y - corner.y) <= titleBarNudge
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
