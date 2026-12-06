import CoreGraphics
import Foundation

public struct PointerTracker: Equatable {
    public static let restGap: TimeInterval = 0.5
    public static let travelCeiling: TimeInterval = 10.0
    public static let settleCeiling: TimeInterval = 5.0
    public static let homingCeiling: TimeInterval = 5.0
    public static let returnCeiling: TimeInterval = 5.0
    public static let dragThreshold: Double = 4.0
    public static let pressCeiling: TimeInterval = 10.0

    public struct Click: Equatable {
        public var travel: Double
        public var settle: Double
        public var homing: Double?
        public var path: Double
        public var displacement: Double
        public var stationary: Bool
        public var kin: Kinematics?
        public var motion: ReachMotion?

        public init(travel: Double = 0, settle: Double = 0, homing: Double? = nil,
                    path: Double = 0, displacement: Double = 0, stationary: Bool = false,
                    kin: Kinematics? = nil, motion: ReachMotion? = nil)
        {
            self.travel = travel
            self.settle = settle
            self.homing = homing
            self.path = path
            self.displacement = displacement
            self.stationary = stationary
            self.kin = kin
            self.motion = motion
        }
    }

    public struct Release: Equatable {
        public var press: Double
        public var drag: Drag?
        public init(press: Double, drag: Drag? = nil) {
            self.press = press
            self.drag = drag
        }
    }

    public struct Drag: Equatable {
        public var seconds: Double
        public var path: Double
        public init(seconds: Double, path: Double) {
            self.seconds = seconds
            self.path = path
        }
    }

    public struct Run: Equatable {
        public var motion: ReachMotion
        public var held: Bool
        public var last: CGPoint
    }

    public private(set) var ended: [Run] = []

    public mutating func takeEnded() -> [Run] {
        defer { ended = [] }
        return ended
    }

    private struct Reach: Equatable {
        var start: Date
        var last: Date
        var origin: CGPoint
        var current: CGPoint
        var path = 0.0
        var motion = ReachMotion()
    }

    private var reach: Reach?
    private var lastKeyAt: Date?
    private var lastPressAt: Date?
    private var pressed: (at: Date, origin: CGPoint, path: Double, last: CGPoint)?
    private var keyedSincePress = true
    private var movedSincePress = false
    private var dragMotion = ReachMotion()

    public init() {}

    public static func == (lhs: PointerTracker, rhs: PointerTracker) -> Bool {
        lhs.reach == rhs.reach && lhs.lastKeyAt == rhs.lastKeyAt
            && lhs.lastPressAt == rhs.lastPressAt
            && lhs.keyedSincePress == rhs.keyedSincePress
            && lhs.movedSincePress == rhs.movedSincePress
    }

    public mutating func moved(to point: CGPoint, at now: Date) {
        if var held = pressed {
            held.path += Self.distance(held.last, point)
            held.last = point
            pressed = held
            return
        }
        movedSincePress = true
        if var open = reach, now.timeIntervalSince(open.last) <= Self.restGap {
            open.path += Self.distance(open.current, point)
            open.current = point
            open.last = now
            reach = open
        } else {
            if let open = reach, open.motion.count > 0 {
                ended.append(Run(motion: open.motion, held: false, last: open.current))
            }
            reach = Reach(start: now, last: now, origin: point, current: point)
        }
    }

    public mutating func moved(to point: CGPoint, dx: Double, dy: Double, at now: Date) {
        moved(to: point, at: now)
        guard pressed == nil else { return dragMotion.add(dx: dx, dy: dy, at: now) }
        reach?.motion.add(dx: dx, dy: dy, at: now)
    }

    public mutating func closeRested(now: Date, all: Bool = false) {
        if let open = reach, all || now.timeIntervalSince(open.last) > Self.settleCeiling {
            if open.motion.count > 0 {
                ended.append(Run(motion: open.motion, held: false, last: open.current))
            }
            reach = nil
        }
        if all, let held = pressed, dragMotion.count > 0 {
            ended.append(Run(motion: dragMotion, held: true, last: held.last))
            dragMotion.reset()
        }
    }

    @discardableResult
    public mutating func keyed(at now: Date) -> Double? {
        lastKeyAt = now
        defer { keyedSincePress = true }
        guard !keyedSincePress, let press = lastPressAt else { return nil }
        let gap = now.timeIntervalSince(press)
        return gap >= 0 && gap <= Self.returnCeiling ? gap : nil
    }

    public mutating func down(at point: CGPoint, at now: Date) -> Click {
        defer {
            reach = nil
            lastPressAt = now
            keyedSincePress = false
            movedSincePress = false
            pressed = (at: now, origin: point, path: 0, last: point)
            dragMotion.reset()
        }
        guard let open = reach, movedSincePress,
              now.timeIntervalSince(open.last) <= Self.settleCeiling
        else {
            if let open = reach, open.motion.count > 0 {
                ended.append(Run(motion: open.motion, held: false, last: open.current))
            }
            return Click(stationary: true)
        }
        let travel = min(open.last.timeIntervalSince(open.start), Self.travelCeiling)
        let settle = min(max(0, now.timeIntervalSince(open.last)), Self.settleCeiling)
        var homing: Double?
        if let key = lastKeyAt, key <= open.start, open.start.timeIntervalSince(key) <= Self.homingCeiling {
            homing = open.start.timeIntervalSince(key)
        }
        return Click(travel: travel, settle: settle, homing: homing,
                     path: open.path + Self.distance(open.current, point),
                     displacement: Self.distance(open.origin, point),
                     kin: open.motion.kinematics(end: now),
                     motion: open.motion.count > 0 ? open.motion : nil)
    }

    public mutating func up(at point: CGPoint, at now: Date) -> Release? {
        guard let held = pressed else { return nil }
        pressed = nil
        if dragMotion.count > 0 {
            ended.append(Run(motion: dragMotion, held: true, last: point))
            dragMotion.reset()
        }
        let press = min(max(0, now.timeIntervalSince(held.at)), Self.pressCeiling)
        let path = held.path + Self.distance(held.last, point)
        let drag = path >= Self.dragThreshold ? Drag(seconds: press, path: path) : nil
        return Release(press: press, drag: drag)
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = Double(b.x - a.x)
        let dy = Double(b.y - a.y)
        return (dx * dx + dy * dy).squareRoot()
    }
}

public struct PointerMoments: Codable, Equatable, Sendable {
    public var n = 0
    public var travelSum = 0.0
    public var travelSumSq = 0.0
    public var settleSum = 0.0
    public var homingN = 0
    public var homingSum = 0.0
    public var pathSum = 0.0
    public var displacementSum = 0.0
    public var stationary = 0
    public var pressN = 0
    public var pressSum = 0.0
    public var dragN = 0
    public var dragSum = 0.0
    public var dragPathSum = 0.0
    public var returnN = 0
    public var returnSum = 0.0
    public var kin: KinMoments?

    public init() {}

    public var isEmpty: Bool {
        self == PointerMoments()
    }

    public mutating func add(_ click: PointerTracker.Click) {
        if click.stationary {
            stationary += 1
            return
        }
        n += 1
        travelSum += click.travel
        travelSumSq += click.travel * click.travel
        settleSum += click.settle
        pathSum += click.path
        displacementSum += click.displacement
        if let homing = click.homing {
            homingN += 1
            homingSum += homing
        }
        if let profile = click.kin {
            var folded = kin ?? KinMoments()
            folded.add(profile)
            kin = folded
        }
    }

    public mutating func add(_ release: PointerTracker.Release) {
        pressN += 1
        pressSum += release.press
        if let drag = release.drag {
            dragN += 1
            dragSum += drag.seconds
            dragPathSum += drag.path
        }
    }

    public mutating func addReturn(_ seconds: Double) {
        returnN += 1
        returnSum += seconds
    }

    public mutating func merge(_ other: PointerMoments) {
        n += other.n
        travelSum += other.travelSum
        travelSumSq += other.travelSumSq
        settleSum += other.settleSum
        homingN += other.homingN
        homingSum += other.homingSum
        pathSum += other.pathSum
        displacementSum += other.displacementSum
        stationary += other.stationary
        pressN += other.pressN
        pressSum += other.pressSum
        dragN += other.dragN
        dragSum += other.dragSum
        dragPathSum += other.dragPathSum
        returnN += other.returnN
        returnSum += other.returnSum
        if let theirs = other.kin {
            var folded = kin ?? KinMoments()
            folded.merge(theirs)
            kin = folded
        }
    }

    public var pointMean: Double? {
        n > 0 ? (travelSum + settleSum) / Double(n) : nil
    }

    public var travelMean: Double? {
        n > 0 ? travelSum / Double(n) : nil
    }

    public var settleMean: Double? {
        n > 0 ? settleSum / Double(n) : nil
    }

    public var homingMean: Double? {
        homingN > 0 ? homingSum / Double(homingN) : nil
    }

    public var pressMean: Double? {
        pressN > 0 ? pressSum / Double(pressN) : nil
    }

    public var returnMean: Double? {
        returnN > 0 ? returnSum / Double(returnN) : nil
    }

    public var dragMean: Double? {
        dragN > 0 ? dragSum / Double(dragN) : nil
    }

    public var pathMean: Double? {
        n > 0 ? pathSum / Double(n) : nil
    }

    public var efficiency: Double? {
        pathSum > 0 ? displacementSum / pathSum : nil
    }
}
