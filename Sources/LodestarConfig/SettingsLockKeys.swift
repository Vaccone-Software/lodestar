import Foundation

public extension SettingsModel {
    static let lockKeysPath = "lock.keys"
    static let securityKeysGroup = "Security keys"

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
        public let device: String?
        public let ticked: Bool

        public var present: Bool {
            device != nil
        }
    }

    static func lockKeySources(config: Config, machine: MachineState) -> [SecurityKeyEntry] {
        var devices: [String: String] = [:]
        for key in machine.securityKeys where devices[key.id] == nil {
            devices[key.id] = key.name
        }
        let ids = Set(devices.keys).union(config.lockKeys.keys)
        return ids.compactMap { id in
            guard let name = config.lockKeys[id] ?? devices[id] else { return nil }
            return SecurityKeyEntry(id: id, name: name, device: devices[id], ticked: config.lockKeys[id] != nil)
        }
        .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    static func lockKeyName(_ typed: String, device: String?) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? device : name
    }

    internal static func autoLockRow(config: Config) -> Row {
        Row(title: "Auto-lock", path: "lock.enabled", control: .toggle(config.lockEnabled),
            detail: "Keeps your Mac awake while a security key turned on below is plugged in, and locks it when you unplug the key",
            isDefault: !config.lockEnabled, group: securityKeysGroup)
    }

    /// Empty until a key is plugged in or turned on, so a Mac with no security key never sees the group.
    internal static func securityKeyRows(config: Config, machine: MachineState) -> [Row] {
        let keys = lockKeySources(config: config, machine: machine)
        guard !keys.isEmpty else { return [] }
        return [autoLockRow(config: config)] + keys.map { key in
            let plugged = key.present ? "Plugged in" : "Not plugged in"
            let effect = if !key.ticked {
                "Unplugging it does nothing"
            } else if config.lockEnabled {
                "Plugging it in keeps your Mac awake, and unplugging it locks your Mac"
            } else {
                "Keeps your Mac awake and locks it once Auto-lock is on"
            }
            let row = Row(title: key.name, path: "\(lockKeysPath).\(key.id)", control: .toggle(key.ticked),
                          detail: "\(plugged). \(effect)", isDefault: !key.ticked, group: securityKeysGroup)
            return key.ticked ? row.renamed(placeholder: key.device ?? key.name) : row
        }
    }
}
