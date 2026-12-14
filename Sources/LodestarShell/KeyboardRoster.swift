import CryptoKit
import Foundation
import IOKit.hid
import LodestarRecords
import Stoic
import StoicTime

/// The HID manager is only enumerated: opening it would ask the person for Input Monitoring.
package class DeviceRoster {
    package struct Device: Equatable {
        package let id: String
        package let name: String
        let transport: String
        package let builtIn: Bool
        var keyboardType: Int?
        var reportInterval: ReportInterval = .unknown
    }

    package static let cacheSeconds: TimeInterval = 30

    private let matching: CFArray
    private let foreign: Set<Int>
    private var cached: [Device] = []
    private var cachedIDs: [String] = []
    private var cachedAt = Date.distantPast
    private let lock = NSLock()

    init(usages: [Int], foreign: [Int]) {
        matching = usages.map {
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: $0] as CFDictionary
        } as CFArray
        self.foreign = Set(foreign)
    }

    static func kept(page: Int?, usage: Int?, foreign: Set<Int>) -> Bool {
        guard page == kHIDPage_GenericDesktop, let usage else { return true }
        return !foreign.contains(usage)
    }

    package func current(now: Date = Moment.now.date) -> [Device] {
        lock.lock()
        defer { lock.unlock() }
        if now.timeIntervalSince(cachedAt) < Self.cacheSeconds {
            return cached
        }
        return reload(now: now)
    }

    package func refresh(now: Date = Moment.now.date) -> [Device] {
        lock.lock()
        defer { lock.unlock() }
        return reload(now: now)
    }

    /// A manager not scheduled on a run loop keeps the device list it was made with, so each read makes one.
    private func reload(now: Date) -> [Device] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching)
        let devices = ((IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []).filter {
            Self.kept(page: IOHIDDeviceGetProperty($0, kIOHIDPrimaryUsagePageKey as CFString) as? Int,
                      usage: IOHIDDeviceGetProperty($0, kIOHIDPrimaryUsageKey as CFString) as? Int,
                      foreign: foreign)
        }
        var seen: Set<String> = []
        cached = devices.map(Self.describe)
            .sorted { ($0.id, $0.keyboardType == nil ? 1 : 0) < ($1.id, $1.keyboardType == nil ? 1 : 0) }
            .filter { seen.insert($0.id).inserted }
        cachedIDs = cached.map(\.id)
        cachedAt = now
        return cached
    }

    package var ids: [String] {
        lock.lock()
        defer { lock.unlock() }
        let now = Moment.now.date
        if now.timeIntervalSince(cachedAt) >= Self.cacheSeconds {
            _ = reload(now: now)
        }
        return cachedIDs
    }

    package var reportIntervals: [String: ReportInterval] {
        Dictionary(current().map { ($0.id, $0.reportInterval) }, uniquingKeysWith: { first, _ in first })
    }

    static func attribute(_ devices: [Device], lidClosed: Bool?, builtIn: Bool? = nil,
                          keyboardType: Int = 0) -> Int
    {
        let typed = devices.contains { $0.keyboardType != nil }
        if keyboardType != 0, typed {
            var candidates = devices.enumerated().filter { $0.element.keyboardType == keyboardType }
            if candidates.count > 1, lidClosed == true {
                candidates = candidates.filter { !$0.element.builtIn }
            }
            return candidates.count == 1 ? candidates[0].offset + 1 : 0
        }
        if devices.count == 1 {
            return 1
        }
        let wantExternal = builtIn == false || (builtIn == nil && lidClosed == true)
        if builtIn == true {
            let builtIns = devices.enumerated().filter(\.element.builtIn)
            return builtIns.count == 1 ? builtIns[0].offset + 1 : 0
        }
        if wantExternal {
            let external = devices.enumerated().filter { !$0.element.builtIn }
            return external.count == 1 ? external[0].offset + 1 : 0
        }
        return 0
    }

    package static func charge(_ devices: [Device], exact: KeyReportMatcher.Match?, lidClosed: Bool?,
                               keyboardType: Int) -> Int
    {
        if case let .device(id)? = exact, let index = devices.firstIndex(where: { $0.id == id }) {
            return index + 1
        }
        return attribute(devices, lidClosed: lidClosed, keyboardType: keyboardType)
    }

    package static func describe(_ device: IOHIDDevice) -> Device {
        func property(_ key: String) -> Any? {
            IOHIDDeviceGetProperty(device, key as CFString)
        }
        let vendor = property(kIOHIDVendorIDKey) as? Int ?? 0
        let product = property(kIOHIDProductIDKey) as? Int ?? 0
        let serial = property(kIOHIDSerialNumberKey) as? String
        let location = property(kIOHIDLocationIDKey) as? Int
        let seed = serial ?? location.map { "loc:\($0)" } ?? "none"
        let digest = SHA256.hash(data: Data(seed.utf8))
        let hash = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        return Device(
            id: "\(vendor):\(product):\(hash)",
            name: property(kIOHIDProductKey) as? String ?? "device",
            transport: property(kIOHIDTransportKey) as? String ?? "unknown",
            builtIn: (property(kIOHIDBuiltInKey) as? Bool) ?? ((property(kIOHIDBuiltInKey) as? Int) == 1),
            keyboardType: subinterface(of: device),
            reportInterval: ReportInterval(registry: property(kIOHIDReportIntervalKey) as? Int),
        )
    }

    package static func isVirtual(_ device: IOHIDDevice) -> Bool {
        func property(_ key: String) -> Any? {
            IOHIDDeviceGetProperty(device, key as CFString)
        }
        return isVirtual(transport: property(kIOHIDTransportKey) as? String,
                         product: property(kIOHIDProductKey) as? String,
                         flagged: (property("VirtualDevice") as? Bool) ?? (property("HIDVirtualDevice") as? Bool) ?? false)
    }

    package static func isVirtual(transport: String?, product: String?, flagged: Bool) -> Bool {
        if flagged {
            return true
        }
        let words = [transport, product].compactMap { $0?.lowercased() }
        return words.contains { $0.contains("virtual") || $0.contains("karabiner") }
    }

    /// The keyboard type is on the event service below the device, not on the device itself.
    static func subinterface(of device: IOHIDDevice) -> Int? {
        let found = IORegistryEntrySearchCFProperty(
            IOHIDDeviceGetService(device), kIOServicePlane, "HIDEventServiceProperties" as CFString,
            kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively),
        )
        return ((found as? [String: Any])?["HIDSubinterfaceID"] as? Int).flatMap { $0 > 0 ? $0 : nil }
    }
}

package final class KeyboardRoster: DeviceRoster {
    package init() {
        super.init(usages: [kHIDUsage_GD_Keyboard], foreign: [kHIDUsage_GD_Mouse, kHIDUsage_GD_Pointer])
    }
}

package final class PointerRoster: DeviceRoster {
    package init() {
        super.init(usages: [kHIDUsage_GD_Mouse, kHIDUsage_GD_Pointer],
                   foreign: [kHIDUsage_GD_Keyboard, kHIDUsage_GD_Keypad])
    }
}
