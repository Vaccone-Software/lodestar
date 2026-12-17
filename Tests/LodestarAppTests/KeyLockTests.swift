@testable import LodestarConfig
@testable import LodestarShell
import XCTest

final class KeyLockTests: XCTestCase {
    private let yubikey = "com.apple.pivtoken:7E68CA73A6B54172AB82B837AB14FEA2"
    private let slot = "Yubico YubiKey OTP+FIDO+CCID"

    private final class Mac {
        var locked = false
        var shortcutLocks = true
        var posted = 0
        var slept = 0
        var changed = 0
        var awake = false
        var awakeChanges = 0
        var waiting: [@MainActor @Sendable () -> Void] = []

        func settle() {
            let checks = waiting
            waiting = []
            MainActor.assumeIsolated {
                for check in checks {
                    check()
                }
            }
        }
    }

    private func keyLock(_ mac: Mac, chosen: [String: String], enabled: Bool = true) -> KeyLock {
        let lock = KeyLock()
        lock.configure(enabled: enabled, keys: chosen)
        lock.screenLocked = { mac.locked }
        lock.postLock = {
            mac.posted += 1
            if mac.shortcutLocks {
                mac.locked = true
            }
        }
        lock.sleepDisplay = { mac.slept += 1 }
        lock.confirm = { _, check in mac.waiting.append(check) }
        lock.changed = { mac.changed += 1 }
        lock.keepAwake = {
            mac.awake = $0
            mac.awakeChanges += 1
        }
        return lock
    }

    func testUnpluggingTheChosenKeyLocksWithTheShortcut() {
        let mac = Mac()
        let lock = keyLock(mac, chosen: [yubikey: "Yubico YubiKey"])
        lock.arrived(yubikey, slot: slot)
        lock.removed(yubikey)
        XCTAssertEqual(mac.posted, 1)
        mac.settle()
        XCTAssertEqual(mac.slept, 0, "the shortcut locked, so the display is left alone")
    }

    func testWhenTheShortcutDoesNotLockTheDisplaySleeps() {
        let mac = Mac()
        mac.shortcutLocks = false
        let lock = keyLock(mac, chosen: [yubikey: "Yubico YubiKey"])
        lock.arrived(yubikey, slot: slot)
        lock.removed(yubikey)
        mac.settle()
        XCTAssertEqual(mac.slept, 1)
    }

    func testAKeyThatWasNotChosenLeavesTheMacAlone() {
        let mac = Mac()
        let lock = keyLock(mac, chosen: ["com.apple.pivtoken:OTHER": "Other key"])
        lock.arrived(yubikey, slot: slot)
        lock.removed(yubikey)
        XCTAssertEqual(mac.posted, 0)
        XCTAssertTrue(mac.waiting.isEmpty)
    }

    func testAnAlreadyLockedScreenIsLeftAlone() {
        let mac = Mac()
        mac.locked = true
        let lock = keyLock(mac, chosen: [yubikey: "Yubico YubiKey"])
        lock.arrived(yubikey, slot: slot)
        lock.removed(yubikey)
        XCTAssertEqual(mac.posted, 0)
        XCTAssertTrue(mac.waiting.isEmpty)
    }

    func testARemovalOfAKeyNeverSeenDoesNothing() {
        let mac = Mac()
        let lock = keyLock(mac, chosen: [yubikey: "Yubico YubiKey"])
        lock.removed(yubikey)
        XCTAssertEqual(mac.posted, 0)
        XCTAssertEqual(mac.changed, 0)
    }

    func testWithAutoLockOffAChosenKeyLeavesTheMacAlone() {
        let mac = Mac()
        let lock = keyLock(mac, chosen: [yubikey: "Yubico YubiKey"], enabled: false)
        lock.arrived(yubikey, slot: slot)
        lock.removed(yubikey)
        XCTAssertEqual(mac.posted, 0)
        XCTAssertTrue(mac.waiting.isEmpty)
    }

    func testTurningTheKeyOffStopsTheLock() {
        let mac = Mac()
        let lock = keyLock(mac, chosen: [yubikey: "Yubico YubiKey"])
        lock.arrived(yubikey, slot: slot)
        lock.configure(enabled: true, keys: [:])
        lock.removed(yubikey)
        XCTAssertEqual(mac.posted, 0)
    }

    func testOnlyAKeyInASlotIsListedAndItLeavesWhenUnplugged() {
        let mac = Mac()
        let lock = keyLock(mac, chosen: [:])
        XCTAssertFalse(lock.arrived("com.apple.setoken", slot: nil), "the Secure Enclave is never unplugged")
        XCTAssertTrue(lock.arrived(yubikey, slot: slot))
        XCTAssertFalse(lock.arrived(yubikey, slot: slot), "a second notice of the same key is not a second key")
        XCTAssertEqual(lock.sources(), [SettingsModel.SecurityKey(id: yubikey, name: "Yubico YubiKey")])
        XCTAssertEqual(mac.changed, 1)
        lock.removed(yubikey)
        XCTAssertEqual(lock.sources(), [])
        XCTAssertEqual(mac.changed, 2)
    }

    func testAChosenKeyKeepsTheMacAwakeWhilePluggedIn() {
        let mac = Mac()
        let lock = keyLock(mac, chosen: [yubikey: "Yubico YubiKey"])
        XCTAssertFalse(mac.awake)
        lock.arrived(yubikey, slot: slot)
        XCTAssertTrue(mac.awake)
        lock.removed(yubikey)
        XCTAssertFalse(mac.awake)
        XCTAssertEqual(mac.awakeChanges, 2)
    }

    func testAKeyThatWasNotChosenNeverKeepsTheMacAwake() {
        let mac = Mac()
        let lock = keyLock(mac, chosen: ["com.apple.pivtoken:OTHER": "Other key"])
        lock.arrived(yubikey, slot: slot)
        XCTAssertFalse(mac.awake)
        XCTAssertEqual(mac.awakeChanges, 0)
    }

    func testWithAutoLockOffAChosenKeyNeverKeepsTheMacAwake() {
        let mac = Mac()
        let lock = keyLock(mac, chosen: [yubikey: "Yubico YubiKey"], enabled: false)
        lock.arrived(yubikey, slot: slot)
        XCTAssertFalse(mac.awake)
    }

    func testChangingSettingsWhilePluggedInFollowsAtOnce() {
        let mac = Mac()
        let lock = keyLock(mac, chosen: [:])
        lock.arrived(yubikey, slot: slot)
        XCTAssertFalse(mac.awake)
        lock.configure(enabled: true, keys: [yubikey: "Yubico YubiKey"])
        XCTAssertTrue(mac.awake)
        lock.configure(enabled: false, keys: [yubikey: "Yubico YubiKey"])
        XCTAssertFalse(mac.awake)
        lock.configure(enabled: true, keys: [yubikey: "Yubico YubiKey"])
        lock.configure(enabled: true, keys: [yubikey: "Work key"])
        XCTAssertEqual(mac.awakeChanges, 3, "a rename is not a second hold")
    }

    func testTheSlotNameLosesItsInterfaces() {
        XCTAssertEqual(SecurityKeyID.displayName(slot: "Yubico YubiKey OTP+FIDO+CCID"), "Yubico YubiKey")
        XCTAssertEqual(SecurityKeyID.displayName(slot: "Yubico YubiKey CCID"), "Yubico YubiKey")
        XCTAssertEqual(SecurityKeyID.displayName(slot: "Feitian ePass2003"), "Feitian ePass2003")
        XCTAssertEqual(SecurityKeyID.displayName(slot: "CCID"), "CCID", "a name of nothing but interfaces stays whole")
    }
}
