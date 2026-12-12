import Foundation
import Stoic
import StoicTime
import Synchronization

public enum Log {
    public static let directory = Paths.data
    public static let file = directory.appendingPathComponent("lodestar.log")

    private static let maxBytes = 5_000_000
    private static let keptRotations = 2

    private static func timestamp(_ date: Date) -> String {
        let interval = date.timeIntervalSince1970
        let whole = floor(interval)
        let millis = max(0, min(999, Int(((interval - whole) * 1000).rounded(.down))))
        var sec = time_t(whole)
        var tmValue = tm()
        localtime_r(&sec, &tmValue)
        let h = max(0, min(99, Int(tmValue.tm_hour)))
        let m = max(0, min(99, Int(tmValue.tm_min)))
        let s = max(0, min(99, Int(tmValue.tm_sec)))
        let bytes: [UInt8] = [
            48 &+ UInt8(h / 10), 48 &+ UInt8(h % 10), 58,
            48 &+ UInt8(m / 10), 48 &+ UInt8(m % 10), 58,
            48 &+ UInt8(s / 10), 48 &+ UInt8(s % 10), 46,
            48 &+ UInt8(millis / 100), 48 &+ UInt8((millis / 10) % 10), 48 &+ UInt8(millis % 10),
        ]
        return String(decoding: bytes, as: UTF8.self)
    }

    private static let appender = Mutex(
        AppendingFile(url: file, maxBytes: UInt64(maxBytes), keptRotations: keptRotations),
    )

    private struct Switches {
        var stdoutEnabled = true
        var fileEnabled = !TestRun.active
    }

    private static let switches = Mutex(Switches())

    public static var stdoutEnabled: Bool {
        get { switches.withLock { $0.stdoutEnabled } }
        set { switches.withLock { $0.stdoutEnabled = newValue } }
    }

    public static var listener: ((String) -> Void)? {
        get { listenerSlot.withLock { $0 }.call }
        set { listenerSlot.withLock { $0 = Listener(call: newValue) } }
    }

    // stoic:allow(unchecked-sendable): an immutable box for the closure a test hands to `listener`, which is the test's to guard (the doc on `listener` says so); the slot that holds the box is a Mutex, so the closure itself is swapped and read under a lock, and only a test ever sets it
    private struct Listener: @unchecked Sendable {
        var call: ((String) -> Void)?
    }

    private static let listenerSlot = Mutex(Listener(call: nil))

    public static var fileEnabled: Bool {
        get { switches.withLock { $0.fileEnabled } }
        set { switches.withLock { $0.fileEnabled = newValue } }
    }

    public static func info(_ event: String, _ fields: KeyValuePairs<String, Any> = [:]) {
        write("INFO", event, Array(fields))
    }

    public static func warning(_ event: String, _ fields: KeyValuePairs<String, Any> = [:]) {
        write("WARN", event, Array(fields))
    }

    public static func error(_ event: String, _ fields: KeyValuePairs<String, Any> = [:]) {
        write("ERR ", event, Array(fields))
    }

    public static func info(_ event: String, fields: [(key: String, value: Any)]) {
        write("INFO", event, fields)
    }

    public static func warning(_ event: String, fields: [(key: String, value: Any)]) {
        write("WARN", event, fields)
    }

    public static func error(_ event: String, fields: [(key: String, value: Any)]) {
        write("ERR ", event, fields)
    }

    private static func write(_ level: String, _ event: String, _ fields: [(key: String, value: Any)]) {
        var line = "\(timestamp(Moment.now.date)) \(level) \(event)"
        for (key, value) in fields {
            line += " \(key)=\(format(value))"
        }
        line += "\n"
        listener?(line)
        let (toStdout, toFile) = switches.withLock { ($0.stdoutEnabled, $0.fileEnabled) }
        if toStdout {
            print(line, terminator: "")
        }
        guard toFile, let data = line.data(using: .utf8) else { return }
        appender.withLock { $0.append(data) }
    }

    private static func format(_ value: Any) -> String {
        let text = switch value {
        case let array as [Any]:
            "[" + array.map { "\($0)" }.joined(separator: ",") + "]"
        default:
            "\(value)"
        }
        if text.contains(" ") || text.contains("=") || text.contains("\"") {
            return "\"\(text.replacingOccurrences(of: "\"", with: "'"))\""
        }
        return text.isEmpty ? "\"\"" : text
    }
}

public final class AppendingFile {
    public let url: URL
    private let maxBytes: UInt64
    private let keptRotations: Int
    private var descriptor: Int32 = -1
    private var inode: ino_t = 0
    private var currentSize: UInt64 = 0

    public init(url: URL, maxBytes: UInt64, keptRotations: Int) {
        self.url = url
        self.maxBytes = maxBytes
        self.keptRotations = keptRotations
    }

    deinit { closeDescriptor() }

    public func append(_ data: Data) {
        openIfNeeded()
        guard descriptor >= 0, !data.isEmpty else { return }
        let written = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        guard written >= 0 else {
            closeDescriptor()
            return
        }
        currentSize += UInt64(written)
        if currentSize > maxBytes {
            var status = stat()
            if fstat(descriptor, &status) == 0, UInt64(status.st_size) > maxBytes {
                rotate()
            } else if status.st_size >= 0 {
                currentSize = UInt64(status.st_size)
            }
        }
    }

    private func openIfNeeded() {
        if descriptor >= 0 {
            var onDisk = stat()
            if stat(url.path, &onDisk) == 0, onDisk.st_ino == inode {
                return
            }
            closeDescriptor()
        }
        // stoic:allow(discarded-try): the log cannot log its own failure (this runs inside the appender's lock, which Log.write takes, so a line from here would deadlock); a folder that could not be made makes the open just below fail, and the append then does nothing.
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        var status = stat()
        if fstat(descriptor, &status) == 0 {
            inode = status.st_ino
            currentSize = status.st_size >= 0 ? UInt64(status.st_size) : 0
        } else {
            inode = 0
            currentSize = 0
        }
        if Paths.isBehavioral(url.lastPathComponent) {
            var file = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            // stoic:allow(discarded-try): the log cannot log its own failure (this runs inside the appender's lock, which Log.write takes, so a line from here would deadlock); a file left in backups is swept again by Paths.sweep at the first launch of the next build.
            try? file.setResourceValues(values)
        }
    }

    private func closeDescriptor() {
        if descriptor >= 0 {
            close(descriptor)
        }
        descriptor = -1
        currentSize = 0
    }

    private func rotate() {
        closeDescriptor()
        let fm = FileManager.default
        let base = url.path
        // stoic:allow(discarded-try): the log cannot log its own failure (rotation runs inside the appender's lock, which Log.write takes, so a line from here would deadlock); a rotation that fails leaves the file over its bound and the next append rotates again.
        try? fm.removeItem(atPath: "\(base).\(keptRotations)")
        for index in stride(from: keptRotations - 1, through: 1, by: -1) {
            // stoic:allow(discarded-try): the log cannot log its own failure (rotation runs inside the appender's lock, which Log.write takes, so a line from here would deadlock); a step that fails leaves the file over its bound and the next append rotates again.
            try? fm.moveItem(atPath: "\(base).\(index)", toPath: "\(base).\(index + 1)")
        }
        // stoic:allow(discarded-try): the log cannot log its own failure (rotation runs inside the appender's lock, which Log.write takes, so a line from here would deadlock); if the move fails the file stays at its path, over its bound, and the next append rotates again.
        try? fm.moveItem(atPath: base, toPath: "\(base).1")
    }
}
