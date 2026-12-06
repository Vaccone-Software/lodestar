import Foundation
import StoicStore

public enum OwnerOnly {
    public static let fileSystem = PosixFileSystem(newFileMode: 0o600, newDirectoryMode: 0o700)

    @discardableResult
    public static func tighten(_ directory: URL) -> Int {
        let manager = FileManager.default
        var tightened = 0
        var pending = [directory.path]
        while let folder = pending.popLast() {
            if narrow(folder, to: 0o700, type: .typeDirectory, manager) {
                tightened += 1
            }
            for name in (try? manager.contentsOfDirectory(atPath: folder)) ?? [] {
                let path = folder + "/" + name
                guard let attributes = try? manager.attributesOfItem(atPath: path),
                      let type = attributes[.type] as? FileAttributeType else { continue }
                switch type {
                case .typeDirectory: pending.append(path)
                case .typeRegular:
                    if narrow(path, to: 0o600, type: .typeRegular, manager) {
                        tightened += 1
                    }
                default: break
                }
            }
        }
        return tightened
    }

    private static func narrow(_ path: String, to mode: Int, type: FileAttributeType, _ manager: FileManager) -> Bool {
        guard let attributes = try? manager.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == type,
              let current = attributes[.posixPermissions] as? Int, current & 0o077 != 0 else { return false }
        return (try? manager.setAttributes([.posixPermissions: mode], ofItemAtPath: path)) != nil
    }
}
