import Foundation
import Stoic
import StoicTime

public struct ProcessIdentity: Equatable, Sendable {
    public var started: Int64
    public var name: String

    public init(started: Int64, name: String) {
        self.started = started
        self.name = name
    }
}

public protocol InstanceProcesses: Sendable {
    func isAlive(_ pid: Int32) -> Bool
    func identity(of pid: Int32) -> ProcessIdentity?
    func terminate(_ pid: Int32)
}

public struct SystemProcesses: InstanceProcesses {
    public init() {}

    public func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0
    }

    public func identity(of pid: Int32) -> ProcessIdentity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let name = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return ProcessIdentity(started: Int64(info.pbi_start_tvsec) * 1_000_000 + Int64(info.pbi_start_tvusec), name: name)
    }

    public func terminate(_ pid: Int32) {
        kill(pid, SIGTERM)
    }
}

public struct InstanceClock: Sendable {
    public var now: @Sendable () -> Date
    public var pause: @Sendable (TimeInterval) -> Void

    public init(now: @escaping @Sendable () -> Date, pause: @escaping @Sendable (TimeInterval) -> Void) {
        self.now = now
        self.pause = pause
    }

    public static let system = InstanceClock(now: { Moment.now.date }, pause: { usleep(UInt32($0 * 1_000_000)) })
}
