import Foundation
import StoicStore
import Synchronization

public enum DurableFile {
    public static func write(_ data: Data, to url: URL, newFileMode: UInt16 = 0o644,
                             fileSystem: any FileSystem = PosixFileSystem()) throws
    {
        let atomic = AtomicFile(fileSystem: fileSystem, options: .init(envelope: false, newFileMode: newFileMode))
        try acceptingUnknownDurability(of: url.lastPathComponent) {
            try atomic.write([UInt8](data), to: url.path)
        }
    }

    public static func acceptingUnknownDurability(of what: String, _ operation: () throws -> Void) throws {
        do {
            try operation()
            unsynced.withLock { _ = $0.remove(what) }
        } catch let error as StoreError where error.kind == .durabilityUnknown {
            if unsynced.withLock({ $0.insert(what).inserted }) {
                Log.warning("\(what): in place, but not known to be durable", ["error": "\(error)"])
            }
        }
    }

    @discardableResult
    public static func save(_ data: Data, to url: URL, as label: String,
                            newFileMode: UInt16 = 0o644, fileSystem: any FileSystem = PosixFileSystem()) -> Bool
    {
        do {
            try write(data, to: url, newFileMode: newFileMode, fileSystem: fileSystem)
            failing.withLock { _ = $0.remove(url.path) }
            return true
        } catch {
            let first = failing.withLock { $0.insert(url.path).inserted }
            if first {
                Log.error("\(label): could not write \(url.lastPathComponent)",
                          ["error": "\(error)"])
            }
            return false
        }
    }

    fileprivate static let failing = Locked<Set<String>>([])
    fileprivate static let unsynced = Locked<Set<String>>([])

    static func forgetFailures() {
        failing.withLock { $0 = [] }
        unsynced.withLock { $0 = [] }
    }

    public static func append(_ data: Data, to url: URL, newFileMode: mode_t = 0o600) throws {
        guard !data.isEmpty else { return }
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, newFileMode)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        defer { close(descriptor) }
        var before = stat()
        let start: off_t? = fstat(descriptor, &before) == 0 ? before.st_size : nil
        do {
            try handle.write(contentsOf: data)
        } catch {
            var after = stat()
            if let start, fstat(descriptor, &after) == 0,
               after.st_size > start, after.st_size - start < off_t(data.count)
            {
                _ = ftruncate(descriptor, start)
            }
            throw error
        }
    }
}

package final class Locked<Value>: Sendable {
    private let mutex: Mutex<Value>
    package init(_ value: sending Value) {
        mutex = Mutex(value)
    }

    package func withLock<R: Sendable>(_ body: (inout Value) -> R) -> R {
        mutex.withLock { body(&$0) }
    }
}
