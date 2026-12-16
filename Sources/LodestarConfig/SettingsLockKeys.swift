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

    internal static func autoLockRow(config: Config) -> Row {
        Row(title: "Auto-lock", path: "lock.enabled", control: .toggle(config.lockEnabled),
            detail: "Locks your Mac when you unplug one of your security keys",
            isDefault: !config.lockEnabled, group: "Auto-lock")
    }

    internal static func securityKeysRow(config: Config, machine: MachineState) -> Row {
        let chosen = lockKeySources(config: config, machine: machine).filter(\.ticked).map(\.name)
        let detail = if !chosen.isEmpty {
            chosen.joined(separator: ", ")
        } else if machine.securityKeys.isEmpty {
            "The keys that lock your Mac when unplugged. Plug one in to choose it"
        } else {
            "The keys that lock your Mac when unplugged. None chosen yet"
        }
        return Row(title: "Security keys", path: lockKeysPath, control: .page(securityKeysPage),
                   detail: detail, isDefault: config.lockKeys.isEmpty, group: "Auto-lock")
    }

    internal static func securityKeysSection(config: Config, machine: MachineState) -> Section {
        var rows = lockKeySources(config: config, machine: machine).map { key -> Row in
            let detail = if !key.present {
                "Not plugged in"
            } else {
                key.ticked ? "Unplugging it locks your Mac" : "Unplugging it does nothing"
            }
            return Row(title: key.name, path: "\(lockKeysPath).\(key.id)", control: .toggle(key.ticked),
                       detail: detail, isDefault: !key.ticked, group: "Keys")
        }
        if rows.isEmpty {
            rows = [Row(title: "No security key", control: .readout("Plug in a security key to list it here", sub: nil),
                        group: "Keys")]
        }
        return Section(name: securityKeysPage, rows: rows, parent: "General", picture: "place-general",
                       sentence: "The keys that lock your Mac when you unplug them",
                       note: config.lockEnabled ? nil : "Auto-lock is off, so no key locks your Mac yet")
    }
}
