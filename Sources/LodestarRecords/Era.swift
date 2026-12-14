import Foundation

public struct EraInfo: Codable, Equatable, Sendable {
    public var appVersion: String
    public var keySchema: Int
    public var pointerSchema: Int
    public var layout: String?
    public var keyboards: [String]
    public var pointers: [String]
    public var displays: [DisplayInfo]
    public var settings: InputSettings
    public var lid: Bool?
    public var fingerMap: String?
    public var reportIntervals: [String: ReportInterval]?
    public var exactKeyboards: Bool?
    public var reason: String

    public init(appVersion: String, keySchema: Int, pointerSchema: Int, layout: String? = nil,
                keyboards: [String] = [], pointers: [String] = [], displays: [DisplayInfo] = [],
                settings: InputSettings = InputSettings(), lid: Bool? = nil,
                fingerMap: String? = nil, reportIntervals: [String: ReportInterval]? = nil,
                exactKeyboards: Bool? = nil, reason: String = "boot")
    {
        self.appVersion = appVersion
        self.keySchema = keySchema
        self.pointerSchema = pointerSchema
        self.layout = layout
        self.keyboards = keyboards
        self.pointers = pointers
        self.displays = displays
        self.settings = settings
        self.lid = lid
        self.fingerMap = fingerMap
        self.reportIntervals = reportIntervals
        self.exactKeyboards = exactKeyboards
        self.reason = reason
    }

    public var fingerprint: String {
        let screens = displays.map { "\($0.width)x\($0.height)@\($0.scale)/\($0.mmWidth)x\($0.mmHeight)" }
        var parts = [appVersion, "\(keySchema)", "\(pointerSchema)", layout ?? "",
                     screens.joined(separator: "|"), settings.fingerprint]
        if let fingerMap, !fingerMap.isEmpty {
            parts.append("fingers=" + fingerMap)
        }
        if exactKeyboards == true {
            parts.append("exact-keyboards")
        }
        return parts.joined(separator: ";")
    }
}

public enum ReportInterval: Codable, Equatable, Sendable {
    case microseconds(Int)
    case unknown

    public init(registry value: Int?) {
        if let value, value > 0 {
            self = .microseconds(value)
        } else {
            self = .unknown
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) {
            self = .microseconds(value)
        } else {
            let word = try container.decode(String.self)
            guard word == "unknown" else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "not an interval: \(word)")
            }
            self = .unknown
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .microseconds(value): try container.encode(value)
        case .unknown: try container.encode("unknown")
        }
    }
}

public struct DisplayInfo: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var scale: Double
    public var mmWidth: Double
    public var mmHeight: Double
    public var main: Bool

    public init(width: Int, height: Int, scale: Double, mmWidth: Double, mmHeight: Double, main: Bool) {
        self.width = width
        self.height = height
        self.scale = scale
        self.mmWidth = mmWidth
        self.mmHeight = mmHeight
        self.main = main
    }
}

public struct InputSettings: Codable, Equatable, Sendable {
    public var keyRepeat: Double?
    public var initialKeyRepeat: Double?
    public var mouseScaling: Double?
    public var trackpadScaling: Double?
    public var naturalScroll: Bool?
    public var tapToClick: Bool?
    public var forceClick: Bool?

    public init(keyRepeat: Double? = nil, initialKeyRepeat: Double? = nil, mouseScaling: Double? = nil,
                trackpadScaling: Double? = nil, naturalScroll: Bool? = nil, tapToClick: Bool? = nil,
                forceClick: Bool? = nil)
    {
        self.keyRepeat = keyRepeat
        self.initialKeyRepeat = initialKeyRepeat
        self.mouseScaling = mouseScaling
        self.trackpadScaling = trackpadScaling
        self.naturalScroll = naturalScroll
        self.tapToClick = tapToClick
        self.forceClick = forceClick
    }

    var fingerprint: String {
        func s(_ v: Double?) -> String {
            v.map { String(format: "%.3f", $0) } ?? "-"
        }
        func b(_ v: Bool?) -> String {
            v.map { $0 ? "1" : "0" } ?? "-"
        }
        return [s(keyRepeat), s(initialKeyRepeat), s(mouseScaling), s(trackpadScaling),
                b(naturalScroll), b(tapToClick), b(forceClick)].joined(separator: ",")
    }
}
