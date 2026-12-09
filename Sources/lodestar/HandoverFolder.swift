import Foundation
import LodestarCore

struct HandoverFolder {
    let parent: URL
    let url: URL

    init(parent: URL = FileManager.default.temporaryDirectory) {
        self.parent = parent
        url = parent.appendingPathComponent("lodestar-handover", isDirectory: true)
    }

    var retired: URL {
        parent.appendingPathComponent("lodestar-handover-retired", isDirectory: true)
    }

    private func owned(_ folder: URL) -> Bool? {
        var info = stat()
        guard lstat(folder.path, &info) == 0 else { return nil }
        return (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == getuid()
    }

    private func owned() -> Bool? {
        owned(url)
    }

    func prepared() -> URL? {
        switch owned() {
        case true?:
            var info = stat()
            if lstat(url.path, &info) == 0, info.st_mode & 0o077 != 0 {
                chmod(url.path, 0o700)
            }
            return url
        case false?:
            return nil
        case nil:
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                return nil
            }
            return url
        }
    }

    func sweep() {
        Self.empty(url, owned: owned(url) == true)
    }

    func sweepAtLaunch(on queue: DispatchQueue) {
        if owned() == true, rename(url.path, retired.path) != 0 {
            sweep()
        }
        let retired = retired
        let owned = owned(retired) == true
        queue.async { Self.empty(retired, owned: owned) }
    }

    private static func empty(_ folder: URL, owned: Bool) {
        guard owned else { return }
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
            Log.attemptUnlessAbsent("clipboard: could not remove a handed over file") {
                try fm.removeItem(at: folder.appendingPathComponent(name))
            }
        }
        rmdir(folder.path)
    }
}
