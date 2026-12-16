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
        let keys = lockKeySources(config: config, machine: machine)
        var rows: [Row] = []
        for key in keys where key.ticked {
            let path = "\(lockKeysPath).\(key.id)"
            rows.append(Row(title: "Name", path: path, control: .text(key.name, placeholder: key.device ?? "Name"),
                            detail: key.present ? "Plugged in" : "Not plugged in",
                            isDefault: true, group: key.name))
            rows.append(Row(title: "Active", path: path, control: .toggle(true),
                            detail: "Unplugging it locks your Mac", isDefault: true, group: key.name))
        }
        for key in keys where !key.ticked {
            rows.append(Row(title: key.name, path: "\(lockKeysPath).\(key.id)", control: .toggle(false),
                            detail: "Plugged in. Turn it on to lock your Mac when you unplug it",
                            isDefault: true, group: "Connected"))
        }
        if !keys.contains(where: { !$0.ticked }) {
            let other = keys.isEmpty ? "a " : "another "
            rows.append(Row(title: keys.isEmpty ? "No security key" : "No other key",
                            control: .readout("Plug in \(other)security key to list it here", sub: nil),
                            group: "Connected"))
        }
        return Section(name: securityKeysPage, rows: rows, parent: "General", picture: "place-general",
                       sentence: "The keys that lock your Mac when you unplug them",
                       note: config.lockEnabled ? nil : "Auto-lock is off, so no key locks your Mac yet")
    }
}
