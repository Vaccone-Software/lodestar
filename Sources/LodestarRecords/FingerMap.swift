import Foundation
import LodestarCore

public struct FingerMap: Equatable {
    public enum Side: String, CaseIterable, Codable, Sendable {
        case left, right, either

        public var label: String {
            rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    public struct Placement: Equatable, Codable, Sendable {
        public var side: Side
        public var finger: Keys.Finger

        public init(_ side: Side, _ finger: Keys.Finger) {
            self.side = side
            self.finger = finger
        }

        public var text: String {
            "\(side.rawValue) \(finger.name)"
        }

        public var label: String {
            "\(side.label) \(finger.name)"
        }

        public init?(parsing text: String) {
            let words = text.lowercased().split(whereSeparator: { $0 == " " || $0 == "-" }).map(String.init)
            guard words.count == 2, let side = Side(rawValue: words[0]),
                  let finger = Keys.Finger(name: words[1]), finger != .unknown else { return nil }
            self.init(side, finger)
        }

        public static let all: [Placement] = Side.allCases.flatMap { side in
            Keys.Finger.allCases.filter { $0 != .unknown }.map { Placement(side, $0) }
        }
    }

    public var keyboards: [String: [Keys.SpecialKey: Placement]]

    public init(_ keyboards: [String: [Keys.SpecialKey: Placement]] = [:]) {
        self.keyboards = keyboards
    }

    public var isEmpty: Bool {
        keyboards.values.allSatisfy(\.isEmpty)
    }

    public func differing(on keyboard: String) -> Int {
        keyboards[keyboard]?.count ?? 0
    }

    public func placement(of key: Keys.SpecialKey, keyboard: String) -> Placement? {
        keyboards[keyboard]?[key]
    }

    public func effective(of key: Keys.SpecialKey, keyboard: String) -> Placement {
        placement(of: key, keyboard: keyboard) ?? key.standard
    }

    public func apply(to press: KeyPress, keyboard: String) -> KeyPress {
        guard let key = Keys.SpecialKey(press: press),
              let placement = keyboards[keyboard]?[key] else { return press }
        var out = press
        out.finger = placement.finger
        return out
    }

    public func side(of press: KeyPress, keyboard: String) -> Side? {
        if let key = Keys.SpecialKey(press: press), let placement = keyboards[keyboard]?[key] {
            return placement.side
        }
        switch press.hand {
        case .left: return .left
        case .right: return .right
        case .thumb, .other: return nil
        }
    }

    public var fingerprint: String {
        keyboards.keys.sorted().compactMap { id -> String? in
            guard let keys = keyboards[id], !keys.isEmpty else { return nil }
            let body = keys.map { "\($0.key.rawValue):\($0.value.text)" }.sorted().joined(separator: ",")
            return "\(id)=\(body)"
        }.joined(separator: "|")
    }
}

public extension Keys {
    enum SpecialKey: String, CaseIterable, Codable {
        case leftShift = "left-shift"
        case rightShift = "right-shift"
        case leftControl = "left-control"
        case rightControl = "right-control"
        case leftOption = "left-option"
        case rightOption = "right-option"
        case leftCommand = "left-command"
        case rightCommand = "right-command"
        case fn
        case space
        case enter
        case backspace
        case tab
        case escape

        public init?(press: KeyPress) {
            switch press.kind {
            case .modifier:
                let right = press.hand == .right
                switch press.modifiers {
                case .shift: self = right ? .rightShift : .leftShift
                case .control: self = right ? .rightControl : .leftControl
                case .option: self = right ? .rightOption : .leftOption
                case .command: self = right ? .rightCommand : .leftCommand
                case .fn: self = .fn
                default: return nil
                }
            case .space: self = .space
            case .enter: self = .enter
            case .backspace: self = .backspace
            case .tab: self = .tab
            case .escape: self = .escape
            default: return nil
            }
        }

        public init?(keycode: Int64) {
            switch keycode {
            case 56: self = .leftShift
            case 60: self = .rightShift
            case 59: self = .leftControl
            case 62: self = .rightControl
            case 58: self = .leftOption
            case 61: self = .rightOption
            case 55: self = .leftCommand
            case 54: self = .rightCommand
            case 63: self = .fn
            case 49: self = .space
            case 36, 76: self = .enter
            case 51, 117: self = .backspace
            case 48: self = .tab
            case 53: self = .escape
            default: return nil
            }
        }

        public var keycode: Int64 {
            switch self {
            case .leftShift: 56
            case .rightShift: 60
            case .leftControl: 59
            case .rightControl: 62
            case .leftOption: 58
            case .rightOption: 61
            case .leftCommand: 55
            case .rightCommand: 54
            case .fn: 63
            case .space: 49
            case .enter: 36
            case .backspace: 51
            case .tab: 48
            case .escape: 53
            }
        }

        public var label: String {
            switch self {
            case .leftShift: "Left ⇧"
            case .rightShift: "Right ⇧"
            case .leftControl: "Left ⌃"
            case .rightControl: "Right ⌃"
            case .leftOption: "Left ⌥"
            case .rightOption: "Right ⌥"
            case .leftCommand: "Left ⌘"
            case .rightCommand: "Right ⌘"
            case .fn: "fn"
            case .space: "Space"
            case .enter: "Enter"
            case .backspace: "Backspace"
            case .tab: "Tab"
            case .escape: "Escape"
            }
        }

        public var standard: FingerMap.Placement {
            let finger = Keys.finger(for: keycode)
            let side: FingerMap.Side = switch Keys.hand(for: keycode) {
            case .left: .left
            case .right: .right
            case .thumb: .either
            case .other:
                switch self {
                case .tab, .escape: .left
                default: .right
                }
            }
            return FingerMap.Placement(side, finger)
        }
    }
}

public extension Keys.Finger {
    var name: String {
        switch self {
        case .unknown: "unknown"
        case .thumb: "thumb"
        case .index: "index"
        case .middle: "middle"
        case .ring: "ring"
        case .pinky: "pinky"
        }
    }

    init?(name: String) {
        guard let match = Self.allCases.first(where: { $0.name == name.lowercased() }) else { return nil }
        self = match
    }
}

public extension KeyPress {
    func relabeled(by map: FingerMap, keyboard: String) -> KeyPress {
        map.apply(to: self, keyboard: keyboard)
    }
}
