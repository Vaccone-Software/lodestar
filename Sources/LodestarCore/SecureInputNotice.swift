import Foundation

public struct SecureInputNotice: Sendable {
    public struct Holder: Equatable, Sendable {
        public let pid: Int32
        public let name: String
        public let bundleID: String?

        public init(pid: Int32, name: String, bundleID: String?) {
            self.pid = pid
            self.name = name
            self.bundleID = bundleID
        }
    }

    public struct Sample: Sendable {
        public let on: Bool
        public let holder: Holder?
        public let frontPID: Int32?
        public let screenLocked: Bool

        public init(on: Bool, holder: Holder?, frontPID: Int32?, screenLocked: Bool) {
            self.on = on
            self.holder = holder
            self.frontPID = frontPID
            self.screenLocked = screenLocked
        }
    }

    public enum Change: Equatable, Sendable {
        case none
        case show(Holder)
        case hide(keysBack: Bool)
    }

    public static let samplesToShow = 4

    public private(set) var showing: Holder?
    public private(set) var enabler: Holder?
    private var wasOn = true
    private var stuckPID: Int32?
    private var stuckRun = 0
    private let ownPID: Int32

    public init(ownPID: Int32) {
        self.ownPID = ownPID
    }

    public mutating func sample(_ sample: Sample) -> Change {
        if !sample.on {
            enabler = nil
        } else if !wasOn, !sample.screenLocked {
            enabler = sample.holder
        }
        wasOn = sample.on
        guard sample.on, !sample.screenLocked, let holder = enabler,
              holder.pid != ownPID, holder.pid != sample.frontPID
        else {
            stuckPID = nil
            stuckRun = 0
            guard showing != nil else { return .none }
            showing = nil
            return .hide(keysBack: !sample.on)
        }
        stuckRun = stuckPID == holder.pid ? stuckRun + 1 : 1
        stuckPID = holder.pid
        guard stuckRun >= Self.samplesToShow, showing != holder else { return .none }
        showing = holder
        return .show(holder)
    }

    public static func sentence(_ holder: Holder) -> String {
        "\(holder.name) is holding your keys"
    }

    public static func way(_ holder: Holder) -> String {
        if let bundleID = holder.bundleID, terminals.contains(bundleID) {
            return "Lodestar hears no keys until you finish or cancel its password prompt"
        }
        return "Lodestar hears no keys until you leave its password field or quit it"
    }

    public static let keysBack = "Your keys are back"

    static let terminals: Set<String> = [
        "com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2",
        "com.github.wez.wezterm", "net.kovidgoyal.kitty", "org.alacritty", "dev.warp.Warp-Stable",
    ]
}
