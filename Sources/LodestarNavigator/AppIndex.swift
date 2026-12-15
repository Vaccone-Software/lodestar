import AppKit
import Foundation
import LodestarCore
import Stoic
import StoicFuzzy
import Synchronization

package final class AppIndex {
    package init() {}

    package struct Entry {
        package let name: String
        let url: URL
        var isRunning: Bool
        var pid: pid_t?
        package var bundleID: String?
    }

    package private(set) var entries: [Entry] = []
    private var byLowerName: [String: Entry] = [:]
    private var lastScan: AnyClock.Instant?
    private(set) var scanning = false
    private var icons: [String: NSImage?] = [:]

    package var usageBoost: (String?) -> Double = { _ in 0 }

    private static let roots = [
        "/Applications",
        "/Applications/Utilities",
        "/System/Applications",
        "/System/Applications/Utilities",
        Paths.userHome.path + "/Applications",
    ]

    private final class Scan: Sendable {
        let done = DispatchGroup()
        let clock: AnyClock
        let found = Mutex<[String: Entry]>([:])

        init(clock: AnyClock) {
            self.clock = clock
        }
    }

    private var pending: Scan?

    package func refreshIfStale() {
        let clock = Ambient.current.clock
        guard lastScan.map({ $0.duration(to: clock.now) > .seconds(30) }) ?? true, !scanning else { return }
        scanning = true
        let scan = Scan(clock: clock)
        pending = scan
        scan.done.enter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = AppIndex.scanDisk()
            scan.found.withLock { $0 = found }
            scan.done.leave()
            DispatchQueue.main.async { self?.adopt(scan) }
        }
    }

    package func waitForScan(upTo seconds: TimeInterval) {
        guard let scan = pending, scan.done.wait(timeout: .now() + seconds) == .success else { return }
        adopt(scan)
    }

    package func refresh() {
        install(AppIndex.mergeRunning(into: AppIndex.scanDisk()))
        lastScan = Ambient.current.clock.now
    }

    private func adopt(_ scan: Scan) {
        guard pending === scan else { return }
        pending = nil
        install(AppIndex.mergeRunning(into: scan.found.withLock { $0 }))
        lastScan = scan.clock.now
        scanning = false
    }

    private func install(_ fresh: [Entry]) {
        let changed = Set(fresh.map(\.name)) != Set(entries.map(\.name))
        entries = fresh
        byLowerName = Dictionary(fresh.map { ($0.name.lowercased(), $0) },
                                 uniquingKeysWith: { first, _ in first })
        if changed {
            icons.removeAll()
        }
    }

    func icon(named name: String) -> NSImage? {
        if let cached = icons[name] {
            return cached
        }
        let resolved = entry(named: name).map { NSWorkspace.shared.icon(forFile: $0.url.path) }
        icons[name] = resolved
        return resolved
    }

    private static func scanDisk() -> [String: Entry] {
        let fm = FileManager.default
        var found: [String: Entry] = [:]
        for root in roots {
            guard let names = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for item in names where item.hasSuffix(".app") {
                let path = root + "/" + item
                let url = URL(fileURLWithPath: path)
                let display = fm.displayName(atPath: path)
                let name = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
                found[name.lowercased()] = Entry(
                    name: name, url: url, isRunning: false, pid: nil,
                    bundleID: Bundle(url: url)?.bundleIdentifier,
                )
            }
        }
        return found
    }

    private static func mergeRunning(into scanned: [String: Entry]) -> [Entry] {
        var found = scanned
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let name = app.localizedName else { continue }
            let key = name.lowercased()
            if var entry = found[key] {
                entry.isRunning = true
                entry.pid = app.processIdentifier
                entry.bundleID = app.bundleIdentifier ?? entry.bundleID
                found[key] = entry
            } else if let url = app.bundleURL {
                found[key] = Entry(
                    name: name, url: url, isRunning: true,
                    pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                )
            }
        }
        return Array(found.values)
    }

    func query(_ text: String, limit: Int = 8) -> [Entry] {
        refreshIfStale()
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return Self.ranked(trimmed, in: entries, usageBoost: usageBoost, limit: limit)
    }

    static func ranked(_ query: String, in entries: [Entry], usageBoost: (String?) -> Double,
                       limit: Int) -> [Entry]
    {
        FuzzyIndex(preferred(entries, usageBoost: usageBoost)) { [$0.name] }
            .search(query, limit: limit).map(\.item)
    }

    private static func preferred(_ entries: [Entry], usageBoost: (String?) -> Double) -> [Entry] {
        entries
            .map { (entry: $0, boost: usageBoost($0.bundleID)) }
            .sorted { a, b in
                if a.boost != b.boost {
                    return a.boost > b.boost
                }
                if a.entry.isRunning != b.entry.isRunning {
                    return a.entry.isRunning
                }
                return a.entry.name.lowercased() < b.entry.name.lowercased()
            }
            .map(\.entry)
    }

    package func entry(named name: String) -> Entry? {
        refreshIfStale()
        if let exact = byLowerName[name.lowercased()] {
            return exact
        }
        return Self.ranked(name, in: entries, usageBoost: usageBoost, limit: 1).first
    }
}
