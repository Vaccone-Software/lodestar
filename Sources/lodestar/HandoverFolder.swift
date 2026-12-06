import Foundation
import LodestarCore

struct HandoverFolder {
    let parent: URL
    let url: URL

    init(parent: URL = FileManager.default.temporaryDirectory) {
        self.parent = parent
        url = parent.appendingPathComponent("lodestar-handover", isDirectory: true)
    }

    private func owned() -> Bool? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == getuid()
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
        let fm = FileManager.default
        if owned() == true {
            for name in (try? fm.contentsOfDirectory(atPath: url.path)) ?? [] {
                Log.attemptUnlessAbsent("clipboard: could not remove a handed over file") {
                    try fm.removeItem(at: url.appendingPathComponent(name))
                }
            }
            rmdir(url.path)
        }
        for name in (try? fm.contentsOfDirectory(atPath: parent.path)) ?? []
            where name.hasPrefix(Clipboard.handoverPrefix) && name.hasSuffix(".\(Clipboard.pasteableImageExtension)")
        {
            let file = parent.appendingPathComponent(name)
            var info = stat()
            if lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid() {
                Log.attemptUnlessAbsent("clipboard: could not remove a stray handed over image") { try fm.removeItem(at: file) }
            }
        }
    }
}
