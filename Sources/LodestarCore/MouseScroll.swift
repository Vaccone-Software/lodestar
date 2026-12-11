import CoreGraphics

public enum MouseScroll {
    public static let reportReach: UInt64 = 50_000_000
    public static let reportLead: UInt64 = 5_000_000

    /// HID Generic Desktop (0x01) Wheel (0x38) only; a sideways pan (Consumer 0x0C, AC Pan 0x238) is never turned.
    public static func isVerticalWheel(page: UInt32, usage: UInt32) -> Bool {
        page == 0x01 && usage == 0x38
    }

    public struct Reports {
        public static let capacity = 64
        private var stamps = [UInt64](repeating: 0, count: capacity)
        private var devices = [String](repeating: "", count: capacity)
        private var next = 0

        public init() {}

        public mutating func add(device: String, stamp: UInt64) {
            stamps[next] = stamp
            devices[next] = device
            next = (next + 1) % Self.capacity
        }

        func heard(near stamp: UInt64) -> (device: String?, several: Bool) {
            var first: String?
            var offset = 1
            while offset <= Self.capacity {
                let index = (next - offset + Self.capacity) % Self.capacity
                offset += 1
                let device = devices[index]
                if device.isEmpty {
                    break
                }
                let at = stamps[index]
                if at + MouseScroll.reportReach < stamp {
                    break
                }
                guard at <= stamp + MouseScroll.reportLead else { continue }
                if let first, first != device {
                    return (first, true)
                }
                first = device
            }
            return (first, false)
        }
    }

    public enum Attribution: Equatable {
        case touch
        case own
        case device(String)
        case ambiguous
        case posted(pid: Int64)
        case unknown
    }

    public static func attribution(scrollPhase: Int64, momentumPhase: Int64, postingPID: Int64,
                                   ownPID: Int64, stamp: UInt64, reports: Reports) -> Attribution
    {
        if scrollPhase != 0 || momentumPhase != 0 {
            return .touch
        }
        if postingPID == ownPID {
            return .own
        }
        if postingPID != 0 {
            return .posted(pid: postingPID)
        }
        let heard = reports.heard(near: stamp)
        if heard.several {
            return .ambiguous
        }
        if let device = heard.device {
            return .device(device)
        }
        return .unknown
    }

    public static func turns(_ attribution: Attribution, devices: Set<String>, pids: Set<Int64>) -> Bool {
        switch attribution {
        case let .device(id): devices.contains(id)
        case let .posted(pid): pids.contains(pid)
        case .touch, .own, .ambiguous, .unknown: false
        }
    }

    public static func reverseVertical(_ event: CGEvent) {
        let line = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let point = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -line)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixed)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -point)
    }
}

public struct WheelBurst: Equatable {
    public static let quiet: UInt64 = 600_000_000

    public private(set) var lit: Set<String> = []

    public init() {}

    public mutating func began(_ id: String) -> Bool {
        lit.insert(id).inserted
    }

    public mutating func settle(lastScroll: [String: UInt64], now: UInt64) -> [String] {
        let ended = lit.filter { id in
            guard let last = lastScroll[id] else { return true }
            return now > last && now - last >= Self.quiet
        }
        lit.subtract(ended)
        return ended.sorted()
    }

    public mutating func reset() -> Bool {
        defer { lit = [] }
        return !lit.isEmpty
    }
}

public enum WheelSource {
    private static let appPrefix = "app:"

    public static func app(bundleID: String) -> String {
        appPrefix + bundleID
    }

    public static func bundleID(of id: String) -> String? {
        id.hasPrefix(appPrefix) ? String(id.dropFirst(appPrefix.count)) : nil
    }

    public static func isValid(_ id: String) -> Bool {
        if let bundle = bundleID(of: id) {
            return !bundle.isEmpty
        }
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2].count == 8 else { return false }
        return parts[0 ... 1].allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
            && parts[2].allSatisfy { $0.isASCII && $0.isHexDigit }
    }
}

public struct WheelPlan: Equatable {
    public enum Tap: Equatable {
        case off
        case listen
        case turn
    }

    public let listens: Bool
    public let tap: Tap

    public init(listens: Bool, tap: Tap) {
        self.listens = listens
        self.tap = tap
    }

    public init(ticked: Bool, discovering: Bool, inputMonitoring: Bool, accessibility: Bool) {
        guard inputMonitoring, ticked || discovering else {
            listens = false
            tap = .off
            return
        }
        listens = true
        tap = ticked && accessibility ? .turn : (discovering ? .listen : .off)
    }
}
