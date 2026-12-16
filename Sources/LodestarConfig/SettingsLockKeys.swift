import Foundation

public extension SettingsModel {
    static let lockKeysPath = "lock.keys"

    struct SecurityKey: Equatable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    struct SecurityKeyEntry: Equatable {
        public let id: String
        public let name: String
        public let present: Bool
        public let ticked: Bool
    }

    static func lockKeySources(config: Config, machine: MachineState) -> [SecurityKeyEntry] {
        var byID: [String: (name: String, present: Bool)] = [:]
        for key in machine.securityKeys where byID[key.id] == nil {
            byID[key.id] = (key.name, true)
        }
        for (id, name) in config.lockKeys where byID[id] == nil {
            byID[id] = (name, false)
        }
        return byID.map { id, key in
            SecurityKeyEntry(id: id, name: key.name, present: key.present, ticked: config.lockKeys[id] != nil)
        }
        .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    internal static func lockKeyRows(config: Config, machine: MachineState) -> [Row] {
        let rows = lockKeySources(config: config, machine: machine).map { key -> Row in
            let detail = if !key.present {
                "Not plugged in"
            } else {
                key.ticked ? "Unplugging it locks your Mac" : "Lock your Mac when it is unplugged"
            }
            return Row(title: key.name, path: "\(lockKeysPath).\(key.id)", control: .toggle(key.ticked),
                       detail: detail, isDefault: !key.ticked, group: "Security keys")
        }
        guard rows.isEmpty else { return rows }
        return [Row(title: "No security key", path: lockKeysPath,
                    control: .readout("Plug in a security key to list it here", sub: nil),
                    detail: "A key you choose locks your Mac when it is unplugged", group: "Security keys")]
    }
}
