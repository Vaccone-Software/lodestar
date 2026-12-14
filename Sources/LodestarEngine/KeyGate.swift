import CoreGraphics
import LodestarCore
import Synchronization

public final class KeyQuiet: Sendable {
    public struct Reading: Equatable, Sendable {
        public var quiet: Bool
        public var trigger: EngineCore.Trigger
        public var keepsShortcut: Bool

        public init(quiet: Bool, trigger: EngineCore.Trigger, keepsShortcut: Bool) {
            self.quiet = quiet
            self.trigger = trigger
            self.keepsShortcut = keepsShortcut
        }
    }

    private let bits = Atomic<UInt8>(0)

    public init() {}

    public func publish(_ reading: Reading) {
        var value: UInt8 = 0
        if reading.quiet {
            value |= 1
        }
        if reading.trigger == .leftCommand {
            value |= 2
        }
        if reading.keepsShortcut {
            value |= 4
        }
        bits.store(value, ordering: .releasing)
    }

    public var reading: Reading {
        let value = bits.load(ordering: .acquiring)
        return Reading(quiet: value & 1 != 0,
                       trigger: value & 2 != 0 ? .leftCommand : .rightCommand,
                       keepsShortcut: value & 4 != 0)
    }
}

public struct KeyGate {
    public enum Verdict: Equatable {
        case pass
        case ask
    }

    public static let replayMark: Int64 = 0x4C4F_4452

    private var lodeHeld = false
    private var askNext = false

    public init() {}

    public mutating func verdict(_ type: CGEventType, flags: CGEventFlags, keycode: Int64,
                                 quiet: KeyQuiet.Reading) -> Verdict
    {
        let held = EngineCore.classify(flags, trigger: quiet.trigger).held
        switch type {
        case .flagsChanged:
            if lodeHeld, !held {
                askNext = true
            }
            lodeHeld = held
            return .pass
        case .keyUp:
            return quiet.quiet ? .pass : .ask
        case .keyDown:
            let opensKeep = quiet.keepsShortcut
                && flags.contains(.maskCommand) && flags.contains(.maskShift)
                && keycode == Keys.vKeycode
            if !quiet.quiet || held || askNext || opensKeep {
                askNext = false
                return .ask
            }
            return .pass
        default:
            return .ask
        }
    }
}
