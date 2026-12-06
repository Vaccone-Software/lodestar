import Foundation

public enum PrivateFile {
    public static func write(_ data: Data, to url: URL, atomically: Bool = false, sync: Bool = false) throws {
        try data.withUnsafeBytes { try write(bytes: $0, to: url, atomically: atomically, sync: sync) }
    }

    public static func write(_ bytes: [UInt8], to url: URL, atomically: Bool = false, sync: Bool = false) throws {
        try bytes.withUnsafeBytes { try write(bytes: $0, to: url, atomically: atomically, sync: sync) }
    }

    private static func write(bytes: UnsafeRawBufferPointer, to url: URL, atomically: Bool, sync: Bool) throws {
        let path = url.path
        let target = atomically ? "\(path).\(UUID().uuidString.prefix(8))" : path
        let flags = O_WRONLY | O_CREAT | O_CLOEXEC | (atomically ? O_EXCL : O_TRUNC | O_NOFOLLOW)
        let descriptor = open(target, flags, 0o600)
        guard descriptor >= 0 else { throw failure() }
        var failed: Error?
        do {
            guard fchmod(descriptor, 0o600) == 0 else { throw failure() }
            var written = 0
            while written < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress! + written, bytes.count - written)
                if count < 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw failure()
                }
                written += count
            }
            if sync, fsync(descriptor) != 0 {
                throw failure()
            }
        } catch {
            failed = error
        }
        if close(descriptor) != 0, failed == nil {
            failed = failure()
        }
        if let failed {
            if atomically {
                unlink(target)
            }
            throw failed
        }
        if atomically, rename(target, path) != 0 {
            let error = failure()
            unlink(target)
            throw error
        }
    }

    @discardableResult
    public static func restrict(existing path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_mode & 0o077 != 0 else { return false }
        return chmod(path, 0o600) == 0
    }

    private static func failure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
