import LodestarCore

public enum LoudAudio {
    public enum Level: String, CaseIterable, Equatable, Sendable {
        case off, standard, strong

        public var limitDBA: Double? {
            switch self {
            case .off: nil
            case .standard: 80
            case .strong: 75
            }
        }

        public func ceilingDecibels(fullScaleDBA: Double, call: Bool = false) -> Float? {
            let content = call ? loudestCallContentDBFS : loudestContentDBFS
            return limitDBA.map { Float($0 - fullScaleDBA - content) }
        }

        public var name: String {
            switch self {
            case .off: "Off"
            case .standard: "Standard"
            case .strong: "Strong"
            }
        }
    }

    public static let bluetoothFullScaleDBA = 110.0
    public static let wiredFullScaleDBA = 120.0
    public static let bluetoothTransports: Set<UInt32> = [fourCharacterCode("blue"), fourCharacterCode("blea")]

    private static func fourCharacterCode(_ code: StaticString) -> UInt32 {
        code.withUTF8Buffer { $0.reduce(0) { $0 << 8 | UInt32($1) } }
    }

    public static func isBluetooth(transport: UInt32?) -> Bool {
        transport.map(bluetoothTransports.contains) == true
    }

    public static func fullScaleDBA(transport: UInt32?) -> Double {
        isBluetooth(transport: transport) ? bluetoothFullScaleDBA : wiredFullScaleDBA
    }

    public static let bluetoothCurve: (bottom: Float, top: Float) = (-40, 0)

    public static func bluetoothDecibels(_ scalar: Float) -> Float {
        bluetoothCurve.bottom + (bluetoothCurve.top - bluetoothCurve.bottom) * scalar
    }

    public static let noticeSentence = "Your volume is held to protect your hearing"
    public static func noticeDetail(_ level: Level) -> String {
        "Reduce loud audio is set to \(level.name) in Settings"
    }

    public static let loudestContentDBFS = -8.0
    public static let loudestCallContentDBFS = -20.0
    public static var callAllowance: Double {
        loudestContentDBFS - loudestCallContentDBFS
    }

    public static func isCall(bundleID: String) -> Bool {
        var id = bundleID.lowercased()
        if callBundles.contains(id) || id.hasPrefix("us.zoom.") {
            return true
        }
        if id.hasSuffix(".helper") {
            id.removeLast(".helper".count)
        }
        return ["meeting", "chat", "browser"].contains(AppCategory.of(bundleID: id, declared: nil).kind)
    }

    static let callBundles: Set<String> = ["com.apple.webkit.gpu", "com.apple.avconferenced"]

    public static let tolerance: Float = 0.0005

    public static let headphonesTerminal: UInt32 = fourCharacterCode("hdph")
    public static let headphonesInTheJackDataSource: UInt32 = fourCharacterCode("hdpn")

    public static func isHeadphones(terminal: UInt32?, dataSource: UInt32?) -> Bool {
        terminal == headphonesTerminal || dataSource == headphonesInTheJackDataSource
    }

    public static let minimumCurveSpan: Float = 20
    static let curveSamples = 16

    public static func ceilingScalar(_ ceilingDecibels: Float, decibels: (Float) -> Float?) -> Float? {
        guard let curve = plausibleCurve(decibels) else { return nil }
        let (bottom, top) = curve
        if top <= ceilingDecibels {
            return 1
        }
        guard bottom <= ceilingDecibels else { return nil }
        var low: Float = 0
        var high: Float = 1
        for _ in 0 ..< 32 {
            let middle = (low + high) / 2
            guard let db = decibels(middle) else { return nil }
            if db <= ceilingDecibels {
                low = middle
            } else {
                high = middle
            }
        }
        return low
    }

    public static func plausibleCurve(_ decibels: (Float) -> Float?) -> (bottom: Float, top: Float)? {
        var points: [Float] = []
        for index in 0 ... curveSamples {
            guard let db = decibels(Float(index) / Float(curveSamples)), db.isFinite || db == -.infinity else { return nil }
            points.append(db)
        }
        guard let bottom = points.first, let top = points.last, top.isFinite,
              zip(points, points.dropFirst()).allSatisfy({ $0 <= $1 + 0.01 }),
              top - bottom >= minimumCurveSpan else { return nil }
        return (bottom, top)
    }

    public static func isOver(_ volume: Float, ceiling: Float) -> Bool {
        volume > ceiling + tolerance
    }

    public static func keyStep(fine: Bool) -> Float {
        fine ? 1.0 / 64 : 1.0 / 16
    }

    public static func swallowsVolumeUp(at volume: Float, step: Float, ceiling: Float) -> Bool {
        volume + step > ceiling + tolerance
    }

    public static let soundUpKey = 0
    public static let mediaKeySubtype = 8
    private static let mediaKeyDown = 0xA

    public static func isPress(data1: Int) -> Bool {
        (data1 & 0xFF00) >> 8 == mediaKeyDown
    }

    public static func isVolumeUp(subtype: Int, data1: Int) -> Bool {
        subtype == mediaKeySubtype && (data1 & 0xFFFF_0000) >> 16 == soundUpKey
    }
}
