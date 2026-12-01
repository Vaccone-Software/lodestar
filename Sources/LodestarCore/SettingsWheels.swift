import Foundation

extension SettingsModel {
    public static let wheelsPath = "mice.reversed-wheels"

    public struct Wheel: Equatable {
        public let id: String
        public let name: String
        public let present: Bool

        public init(id: String, name: String, present: Bool) {
            self.id = id
            self.name = name
            self.present = present
        }
    }

    public struct WheelEntry: Equatable {
        public let id: String
        public let title: String
        public let name: String
        public let present: Bool
        public let ticked: Bool
        public var isApp: Bool { WheelSource.bundleID(of: id) != nil }
    }

    public static func wheelSources(config: Config, machine: MachineState) -> [WheelEntry] {
        var byID: [String: Wheel] = Dictionary(machine.wheels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, name) in config.reversedWheels where byID[id] == nil {
            byID[id] = Wheel(id: id, name: name, present: false)
        }
        return byID.values.map { wheel in
            let isApp = WheelSource.bundleID(of: wheel.id) != nil
            return WheelEntry(id: wheel.id, title: isApp ? "Mice through \(wheel.name)" : wheel.name,
                              name: wheel.name, present: wheel.present,
                              ticked: config.reversedWheels[wheel.id] != nil)
        }
        .sorted { ($0.isApp ? 1 : 0, $0.title, $0.id) < ($1.isApp ? 1 : 0, $1.title, $1.id) }
    }

    static func wheelRows(config: Config, machine: MachineState) -> [Row] {
        let allowed = granted(machine.inputMonitoring)
        let rows = wheelSources(config: config, machine: machine).map { source -> Row in
            let detail: String
            if !allowed {
                detail = "Needs Input Monitoring"
            } else if !source.present {
                detail = source.isApp ? "Not running" : "Not connected"
            } else {
                detail = source.ticked ? "Its wheel scrolls the other way" : "Its wheel scrolls the way the Mac does"
            }
            return Row(title: source.title, path: "\(wheelsPath).\(source.id)", control: .toggle(source.ticked),
                       detail: detail, isDefault: !source.ticked, dimmed: !allowed, group: "Mice")
        }
        guard rows.isEmpty else { return rows }
        return [Row(title: "No mouse heard", path: wheelsPath, control: .readout("Turn the wheel of a mouse to list it here", sub: nil),
                    detail: allowed ? nil : "Needs Input Monitoring", group: "Mice")]
    }
}
