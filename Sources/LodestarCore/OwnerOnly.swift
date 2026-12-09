import Foundation
import StoicStore

public enum OwnerOnly {
    public static let fileSystem = PosixFileSystem(newFileMode: 0o600, newDirectoryMode: 0o700)

    @discardableResult
    public static func tighten(_ directory: URL, skipping skipped: Set<String> = []) -> Int {
        let manager = FileManager.default
        var tightened = 0
        var info = stat()
        if lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, narrow(directory.path, info, to: 0o700) {
            tightened += 1
        }
        var pending = [directory.path]
        while let folder = pending.popLast() {
            for name in (try? manager.contentsOfDirectory(atPath: folder)) ?? []
                where folder != directory.path || !skipped.contains(name)
            {
                let path = folder + "/" + name
                guard lstat(path, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    if narrow(path, info, to: 0o700) {
                        tightened += 1
                    }
                    pending.append(path)
                case S_IFREG:
                    if narrow(path, info, to: 0o600) {
                        tightened += 1
                    }
                default: break
                }
            }
        }
        return tightened
    }

    private static func narrow(_ path: String, _ info: stat, to mode: mode_t) -> Bool {
        info.st_mode & 0o077 != 0 && chmod(path, mode) == 0
    }
}
