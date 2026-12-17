import AppKit
import CryptoTokenKit
import IOKit.pwr_mgt
import LodestarConfig
import LodestarCore

package final class KeyLock {
    package static let confirmDelay: Duration = .seconds(1)

    package var changed: () -> Void = {}
    var screenLocked: () -> Bool = KeyLock.sessionLocked
    var postLock: () -> Void = KeyLock.postLockShortcut
    var sleepDisplay: () -> Void = KeyLock.sleepDisplayNow
    var keepAwake: (Bool) -> Void = KeepAwake.hold
    var confirm: (_ delay: Duration, _ check: @escaping @MainActor @Sendable () -> Void) -> Void = { delay, check in
        onMain(after: delay, check)
    }

    private var enabled = false
    private var chosen: [String: String] = [:]
    private var present: [String: String] = [:]
    private var watcher: TKTokenWatcher?
    private var awake = false

    package init() {}

    package func configure(enabled: Bool, keys: [String: String]) {
        self.enabled = enabled
        chosen = keys
        settleAwake()
    }

    package func start() {
        guard watcher == nil else { return }
        let watcher = TKTokenWatcher()
        self.watcher = watcher
        watcher.setInsertionHandler { [weak self] id in
            DispatchQueue.main.async { self?.inserted(id) }
        }
        for id in watcher.tokenIDs {
            inserted(id)
        }
    }

    package func sources() -> [SettingsModel.SecurityKey] {
        present.map { SettingsModel.SecurityKey(id: $0.key, name: $0.value) }.sorted { $0.id < $1.id }
    }

    private func inserted(_ id: String) {
        guard present[id] == nil, let watcher, arrived(id, slot: watcher.tokenInfo(forTokenID: id)?.slotName) else { return }
        watcher.addRemovalHandler({ [weak self] gone in
            DispatchQueue.main.async { self?.removed(gone) }
        }, forTokenID: id)
    }

    @discardableResult
    func arrived(_ id: String, slot: String?) -> Bool {
        guard present[id] == nil, let slot else { return false }
        present[id] = SecurityKeyID.displayName(slot: slot)
        Log.info("key lock", ["arrived": present[id] ?? "", "chosen": chosen[id] != nil])
        settleAwake()
        changed()
        return true
    }

    func removed(_ id: String) {
        guard present.removeValue(forKey: id) != nil else { return }
        settleAwake()
        changed()
        guard enabled, chosen[id] != nil else { return }
        lock()
    }

    private func settleAwake() {
        let wanted = enabled && present.keys.contains { chosen[$0] != nil }
        guard wanted != awake else { return }
        awake = wanted
        Log.info("key lock", ["awake": wanted])
        keepAwake(wanted)
    }

    private func lock() {
        guard !screenLocked() else {
            Log.info("key lock", ["removed": "already locked"])
            return
        }
        postLock()
        confirm(Self.confirmDelay) { [weak self] in
            guard let self else { return }
            if screenLocked() {
                Log.info("key lock", ["locked": "shortcut"])
            } else {
                Log.error("key lock", ["locked": "no", "then": "display sleep"])
                sleepDisplay()
            }
        }
    }

    static func sessionLocked() -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        return (session["CGSSessionScreenIsLocked"] as? Int ?? 0) != 0
    }

    static func postLockShortcut() {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
        let q = CGKeyCode(Keys.codes["q"] ?? 12)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: q, keyDown: down)
            event?.flags = [.maskControl, .maskCommand]
            event?.setIntegerValueField(.eventSourceUserData, value: SystemEvents.ownMark)
            SystemEvents.post(event, tap: .cghidEventTap)
        }
    }

    static func sleepDisplayNow() {
        do {
            try SystemEvents.start(Programs.quiet("/usr/bin/pmset", ["displaysleepnow"]),
                                   timeout: .seconds(5), what: "key lock display sleep")
        } catch {
            Log.error("key lock", ["display sleep": "\(error)"])
        }
    }
}

private enum KeepAwake {
    private static var assertion: IOPMAssertionID?

    static func hold(_ on: Bool) {
        if on {
            guard assertion == nil else { return }
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     "Lodestar: a security key is plugged in" as CFString, &id)
            if result == kIOReturnSuccess {
                assertion = id
            } else {
                Log.error("key lock", ["awake": "refused \(result)"])
            }
        } else if let id = assertion {
            IOPMAssertionRelease(id)
            assertion = nil
        }
    }
}
