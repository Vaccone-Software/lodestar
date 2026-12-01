import Darwin
import Foundation

// Read from sysctl because the kernel signals only a few processes per pressure warning, so a dispatch source can miss one.
public enum MemoryLevel: Int, Sendable {
    case normal = 1
    case warning = 2
    case critical = 4

    public var name: String {
        switch self {
        case .normal: return "normal"
        case .warning: return "warning"
        case .critical: return "critical"
        }
    }

    public static var current: MemoryLevel {
        MemoryLevel(rawValue: Int(MemoryReport.sysctlInt32("kern.memorystatus_vm_pressure_level") ?? 1)) ?? .normal
    }
}

public struct MemoryApp: Equatable, Sendable {
    public var name: String
    public var mb: Int

    public init(name: String, mb: Int) {
        self.name = name
        self.mb = mb
    }
}

public struct MemoryReading: Equatable, Sendable {
    public var footprintMB: Int
    public var peakMB: Int
    public var level: MemoryLevel
    public var freePercent: Int
    public var compressorMB: Int
    public var swapMB: Int
    public var top: [MemoryApp]

    public init(footprintMB: Int, peakMB: Int, level: MemoryLevel, freePercent: Int,
                compressorMB: Int, swapMB: Int, top: [MemoryApp]) {
        self.footprintMB = footprintMB
        self.peakMB = peakMB
        self.level = level
        self.freePercent = freePercent
        self.compressorMB = compressorMB
        self.swapMB = swapMB
        self.top = top
    }

    public var topLine: String {
        top.map { "\($0.name) \($0.mb)" }.joined(separator: ", ")
    }
}

public enum MemoryReport {
    public static func read(topCount: Int = 6) -> MemoryReading {
        let own = ownFootprintMB()
        return MemoryReading(footprintMB: own.now, peakMB: own.peak, level: .current,
                             freePercent: Int(sysctlInt32("kern.memorystatus_level") ?? -1),
                             compressorMB: compressorMB(), swapMB: swapMB(),
                             top: largest(runningProcesses(), count: topCount))
    }

    public static func ownFootprintMB() -> (now: Int, peak: Int) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (-1, -1) }
        return (Int(info.phys_footprint >> 20), Int(info.ledger_phys_footprint_peak >> 20))
    }

    public static func appName(path: String) -> String {
        let parts = path.split(separator: "/")
        if let bundle = parts.first(where: { $0.hasSuffix(".app") }) { return String(bundle.dropLast(4)) }
        return parts.last.map(String.init) ?? path
    }

    public static func largest(_ processes: [(path: String, bytes: UInt64)], count: Int) -> [MemoryApp] {
        var bytes: [String: UInt64] = [:]
        for process in processes { bytes[appName(path: process.path), default: 0] += process.bytes }
        return bytes.map { MemoryApp(name: $0.key, mb: Int($0.value >> 20)) }
            .sorted { $0.mb != $1.mb ? $0.mb > $1.mb : $0.name < $1.name }
            .prefix(count).map { $0 }
    }

    static func runningProcesses() -> [(path: String, bytes: UInt64)] {
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: capacity + 64)
        let found = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        guard found > 0 else { return [] }
        var out: [(path: String, bytes: UInt64)] = []
        out.reserveCapacity(Int(found))
        var buffer = [CChar](repeating: 0, count: 4096) // PROC_PIDPATHINFO_MAXSIZE
        for pid in pids.prefix(Int(found)) where pid > 0 {
            var usage = rusage_info_v4()
            let read = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            guard read == 0 else { continue }
            guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            let path = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            out.append((String(decoding: path, as: UTF8.self), usage.ri_phys_footprint))
        }
        return out
    }

    static func sysctlInt32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : nil
    }

    private static func compressorMB() -> Int {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Int(UInt64(stats.compressor_page_count) * UInt64(getpagesize()) >> 20)
    }

    private static func swapMB() -> Int {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return -1 }
        return Int(usage.xsu_used >> 20)
    }
}

public struct MemoryLogPlan: Sendable {
    public static let heartbeat: TimeInterval = 5 * 60

    private var lastLine: Date?
    private var lastLevel: MemoryLevel?

    public init() {}

    public mutating func why(at now: Date, level: MemoryLevel) -> String? {
        defer { lastLevel = level }
        let why: String?
        if lastLine == nil {
            why = "start"
        } else if level != lastLevel {
            why = "level"
        } else if let lastLine, now.timeIntervalSince(lastLine) >= Self.heartbeat {
            why = "beat"
        } else {
            why = nil
        }
        if why != nil { lastLine = now }
        return why
    }
}
