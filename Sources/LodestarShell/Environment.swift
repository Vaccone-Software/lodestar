import AppKit
import Carbon
import Foundation
import LodestarCore
import LodestarRecords
import Stoic
import StoicTime
import Synchronization

package enum Environment {
    package static func displays() -> [DisplayInfo] {
        NSScreen.screens.map { screen in
            let id = displayID(of: screen)
            let size = id.map { CGDisplayScreenSize($0) } ?? .zero
            return DisplayInfo(width: Int(screen.frame.width), height: Int(screen.frame.height),
                               scale: screen.backingScaleFactor,
                               mmWidth: Double(size.width), mmHeight: Double(size.height),
                               main: screen == NSScreen.main)
        }
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }

    package static func screenIndex(of point: CGPoint) -> Int {
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 else { return 0 }
        var active = [CGDirectDisplayID](repeating: 0, count: 16)
        var activeCount: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(active.count), &active, &activeCount) == .success else { return 0 }
        for index in 0 ..< Int(activeCount) where active[index] == id {
            return index
        }
        return 0
    }

    package static func layoutID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    package static func inputSettings() -> InputSettings {
        func global(_ key: String) -> Any? {
            CFPreferencesCopyAppValue(key as CFString, kCFPreferencesAnyApplication)
        }
        func trackpad(_ key: String) -> Any? {
            CFPreferencesCopyAppValue(key as CFString, "com.apple.AppleMultitouchTrackpad" as CFString)
        }
        func number(_ value: Any?) -> Double? {
            (value as? NSNumber)?.doubleValue
        }
        func flag(_ value: Any?) -> Bool? {
            if let n = value as? NSNumber {
                return n.boolValue
            }
            if let s = value as? String {
                return s.lowercased() == "true" || s == "1"
            }
            return nil
        }
        return InputSettings(
            keyRepeat: number(global("KeyRepeat")),
            initialKeyRepeat: number(global("InitialKeyRepeat")),
            mouseScaling: number(global("com.apple.mouse.scaling")),
            trackpadScaling: number(global("com.apple.trackpad.scaling")),
            naturalScroll: flag(global("com.apple.swipescrolldirection")),
            tapToClick: flag(trackpad("Clicking")),
            forceClick: flag(trackpad("ForceSuppressed")).map { !$0 } ?? flag(global("com.apple.trackpad.forceClick")),
        )
    }
}

package final class EraTracker {
    let file: URL
    private let stored: SealedValueFile
    private let cached = Mutex<(loaded: Bool, value: Stored?)>((false, nil))

    package init(file: URL = Paths.data.appendingPathComponent(RecordFiles.eraFile), ring: Vault.Ring) {
        self.file = file
        stored = SealedValueFile(url: file, ring: ring)
    }

    private struct Stored: Codable, Sendable {
        var fingerprint: String
        var at: Date
        var intervals: [String: ReportInterval]?
    }

    package func forget() {
        cached.withLock { $0 = (true, nil) }
    }

    package func migrateLegacy() -> RecordMigration {
        var outcome = RecordMigration()
        switch stored.migrate() {
        case .nothing: break
        case let .sealed(bytes):
            outcome.files = 1
            outcome.bytes = Int64(bytes)
        case .paused:
            outcome.paused = true
            outcome.remaining = 1
        case let .failed(why):
            outcome.remaining = 1
            outcome.failed = [RecordFiles.eraFile]
            Log.error("era: could not seal era.json (\(why)) — the plaintext was kept")
        }
        return outcome
    }

    package func check(_ info: EraInfo, now: Date = Moment.now.date) -> ObservationEvent? {
        let previous: Stored?
        let already = cached.withLock { $0 }
        if already.loaded {
            previous = already.value
        } else {
            switch stored.read() {
            case .absent:
                previous = nil
                cached.withLock { $0 = (true, nil) }
            case let .value(data, _):
                let decoded = try? JSONDecoder().decode(Stored.self, from: Data(data))
                previous = decoded
                cached.withLock { $0 = (true, decoded) }
            case .unavailable, .unreadable:
                return nil
            }
        }
        let known = previous?.intervals ?? [:]
        let unseen = (info.reportIntervals ?? [:]).filter { known[$0.key] != $0.value }
        let changed = previous?.fingerprint != info.fingerprint
        guard changed || !unseen.isEmpty else { return nil }
        var info = info
        info.reason = previous == nil ? "boot" : changed ? "changed" : "keyboard"
        let intervals = known.merging(info.reportIntervals ?? [:]) { _, new in new }
        let next = Stored(fingerprint: info.fingerprint, at: now, intervals: intervals)
        guard let data = try? JSONEncoder().encode(next),
              stored.write([UInt8](data)) == .written
        else {
            return nil
        }
        cached.withLock { $0 = (true, next) }
        var event = ObservationEvent(t: now, kind: .era)
        event.era = info
        return event
    }
}
