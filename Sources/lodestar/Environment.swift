import AppKit
import Carbon
import Foundation
import LodestarCore
import Stoic
import StoicTime

enum Environment {
    static func displays() -> [DisplayInfo] {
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

    static func screenIndex(of point: CGPoint) -> Int {
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 else { return 0 }
        return NSScreen.screens.firstIndex { displayID(of: $0) == id } ?? 0
    }

    static func layoutID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    static func inputSettings() -> InputSettings {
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

final class EraTracker {
    let file: URL
    private let stored: SealedValueFile

    init(file: URL = Paths.data.appendingPathComponent("era.json"), ring: Vault.Ring) {
        self.file = file
        stored = SealedValueFile(url: file, ring: ring)
    }

    private struct Stored: Codable {
        var fingerprint: String
        var at: Date
        var intervals: [String: ReportInterval]?
    }

    func migrateLegacy() -> RecordMigration {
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
            outcome.failed = ["era.json"]
            Log.error("era: could not seal era.json (\(why)) — the plaintext was kept")
        }
        return outcome
    }

    func check(_ info: EraInfo, now: Date = Moment.now.date) -> ObservationEvent? {
        let previous: Stored?
        switch stored.read() {
        case .absent:
            previous = nil
        case let .value(data, _):
            previous = try? JSONDecoder().decode(Stored.self, from: Data(data))
        case .unavailable, .unreadable:
            return nil
        }
        let known = previous?.intervals ?? [:]
        let unseen = (info.reportIntervals ?? [:]).filter { known[$0.key] != $0.value }
        let changed = previous?.fingerprint != info.fingerprint
        guard changed || !unseen.isEmpty else { return nil }
        var info = info
        info.reason = previous == nil ? "boot" : changed ? "changed" : "keyboard"
        let intervals = known.merging(info.reportIntervals ?? [:]) { _, new in new }
        guard let data = try? JSONEncoder().encode(Stored(fingerprint: info.fingerprint, at: now, intervals: intervals)),
              stored.write([UInt8](data)) == .written
        else {
            return nil
        }
        var event = ObservationEvent(t: now, kind: .era)
        event.era = info
        return event
    }
}
