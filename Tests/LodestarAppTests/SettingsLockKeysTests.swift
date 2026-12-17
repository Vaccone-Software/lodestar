import AppKit
@testable import lodestar
@testable import LodestarConfig
@testable import LodestarSettings
@testable import LodestarShell
import XCTest

final class SettingsLockKeysTests: XCTestCase {
    private struct Written: Equatable {
        var path: [String]
        var value: ConfigValue?
    }

    private let yubikey = SettingsModel.SecurityKey(id: "com.apple.pivtoken:7E68CA73", name: "Yubico YubiKey")
    private var entryPath: [String] {
        ["lock", "keys", "com.apple.pivtoken:7E68CA73"]
    }

    private func controller(keys: [SettingsModel.SecurityKey], config: Config = Config(),
                            written: @escaping (Written) -> Void) -> SettingsController
    {
        let settings = SettingsController.preview(-1)
        settings.applyEntries = { removals, sets in
            for path in removals {
                written(Written(path: path, value: nil))
            }
            for (path, value) in sets {
                written(Written(path: path, value: value))
            }
            return nil
        }
        settings.machineState = { SettingsModel.MachineState() }
        settings.heardSecurityKeys = { keys }
        settings.config = config
        settings.renderForTesting(place: SettingsModel.placeIndex("Input"))
        return settings
    }

    private func rows(_ config: Config = Config(), keys: [SettingsModel.SecurityKey] = []) -> [SettingsModel.Row] {
        var machine = SettingsModel.MachineState()
        machine.securityKeys = keys
        return SettingsModel.catalog(config: config, machine: machine).first { $0.name == "Input" }?
            .rows.filter { $0.group == "Security keys" } ?? []
    }

    private func active(_ name: String = "Work key") -> Config {
        var config = Config()
        config.lockKeys = [yubikey.id: name]
        return config
    }

    func testThereIsNoSecurityKeysPage() {
        XCTAssertFalse(SettingsModel.pages(config: Config(), machine: .init()).contains { $0.name == "Security keys" })
    }

    func testSecurityKeysAreInInputAfterTheMiceAndNotInGeneral() throws {
        var machine = SettingsModel.MachineState()
        machine.securityKeys = [yubikey]
        let catalog = SettingsModel.catalog(config: Config(), machine: machine)
        XCTAssertFalse(try XCTUnwrap(catalog.first { $0.name == "General" }).rows.contains { $0.path.hasPrefix("lock.") })
        let groups = try XCTUnwrap(catalog.first { $0.name == "Input" }).rows.compactMap(\.group)
        XCTAssertEqual(groups.suffix(2), ["Security keys", "Security keys"])
        XCTAssertEqual(groups.dropLast(2).last, "Mice")
        for word in ["yubikey", "security key", "auto-lock"] {
            XCTAssertEqual(SettingsModel.search(word, in: catalog).first?.sectionName, "Input", word)
        }
    }

    func testWithNoKeySeenThereIsNoGroup() {
        XCTAssertEqual(rows(), [])
        var config = Config()
        config.lockEnabled = true
        XCTAssertEqual(rows(config), [], "the switch alone does not show the group")
    }

    func testAPluggedInKeyShowsTheGroupWithTheSwitchFirst() {
        XCTAssertEqual(rows(keys: [yubikey]).map(\.title), ["Auto-lock", "Yubico YubiKey"])
        XCTAssertEqual(rows(keys: [yubikey]).first?.control, .toggle(false))
    }

    func testAnActiveKeyKeepsTheGroupWhileUnplugged() {
        XCTAssertEqual(rows(active()).map(\.title), ["Auto-lock", "Work key"])
    }

    func testAPluggedInKeyIsOneRowByItsOwnNameThatCannotBeRenamedUntilOn() throws {
        let row = try XCTUnwrap(rows(keys: [yubikey]).last)
        XCTAssertEqual(row.title, "Yubico YubiKey")
        XCTAssertEqual(row.path, "lock.keys.com.apple.pivtoken:7E68CA73")
        XCTAssertEqual(row.control, .toggle(false))
        XCTAssertEqual(row.detail, "Plugged in. Unplugging it does nothing")
        XCTAssertNil(row.rename)
    }

    func testAnActiveKeyShowsItsNameAndWhetherItIsPluggedIn() throws {
        var config = active()
        config.lockEnabled = true
        let plugged = try XCTUnwrap(rows(config, keys: [yubikey]).last)
        XCTAssertEqual(plugged.title, "Work key")
        XCTAssertEqual(plugged.control, .toggle(true))
        XCTAssertEqual(plugged.detail, "Plugged in. Plugging it in keeps your Mac awake, and unplugging it locks your Mac")
        XCTAssertEqual(plugged.rename, "Yubico YubiKey")
        let away = try XCTUnwrap(rows(config).last)
        XCTAssertEqual(away.detail, "Not plugged in. Plugging it in keeps your Mac awake, and unplugging it locks your Mac")
        XCTAssertEqual(away.control, .toggle(true), "an unplugged key stays listed so it can be turned off")
    }

    func testAnActiveKeySaysItWaitsForAutoLock() {
        XCTAssertEqual(rows(active(), keys: [yubikey]).last?.detail, "Plugged in. Keeps your Mac awake and locks it once Auto-lock is on")
    }

    func testTheLetterTurnsAKeyOnByWritingItsEntryWithTheIdWhole() throws {
        var written: [Written] = []
        let settings = controller(keys: [yubikey]) { written.append($0) }
        defer { settings.close() }
        XCTAssertTrue(try settings.keyForTesting(XCTUnwrap(rows(keys: [yubikey]).last?.letter)))
        XCTAssertEqual(written, [Written(path: entryPath, value: .string("Yubico YubiKey"))])
    }

    func testTheLetterTurnsAnActiveKeyOff() throws {
        var written: [Written] = []
        let settings = controller(keys: [yubikey], config: active()) { written.append($0) }
        defer { settings.close() }
        XCTAssertTrue(try settings.keyForTesting(XCTUnwrap(rows(active(), keys: [yubikey]).last?.letter)))
        XCTAssertEqual(written, [Written(path: entryPath, value: nil)])
    }

    private func renameField(_ settings: SettingsController) -> NSTextField? {
        settings.viewsForTesting(of: NSTextField.self).first {
            $0.identifier?.rawValue == "name|lock.keys.\(yubikey.id)"
        }
    }

    private func rename(_ typed: String, config: Config, keys: [SettingsModel.SecurityKey]) throws -> [Written] {
        var written: [Written] = []
        let settings = controller(keys: keys, config: config) { written.append($0) }
        defer { settings.close() }
        XCTAssertNil(renameField(settings), "the name is a title until asked")
        let letter = try XCTUnwrap(rows(config, keys: keys).last?.letter)
        XCTAssertTrue(settings.keyForTesting(letter, shift: true))
        XCTAssertEqual(written, [], "Shift and the letter renames, it does not turn the key off")
        let field = try XCTUnwrap(renameField(settings))
        XCTAssertEqual(field.stringValue, "Work key")
        field.stringValue = typed
        XCTAssertTrue(settings.control(field, textView: NSTextView(),
                                       doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertNil(renameField(settings), "return puts the title back")
        return written
    }

    func testShiftAndTheLetterRenamesAKeyInPlace() throws {
        XCTAssertEqual(try rename("  Desk key ", config: active(), keys: [yubikey]),
                       [Written(path: entryPath, value: .string("Desk key"))])
    }

    func testAnEmptyNameGoesBackToTheKeysOwn() throws {
        XCTAssertEqual(try rename("", config: active(), keys: [yubikey]),
                       [Written(path: entryPath, value: .string("Yubico YubiKey"))])
        XCTAssertEqual(try rename("", config: active(), keys: []), [], "unplugged, it keeps the name it had")
    }

    func testTheRenameButtonShowsOnlyOnAnActiveKey() {
        let off = controller(keys: [yubikey]) { _ in }
        XCTAssertFalse(off.viewsForTesting(of: RoomButton.self).contains { $0.accessibilityLabel() == "Rename" })
        off.close()
        let on = controller(keys: [yubikey], config: active()) { _ in }
        XCTAssertTrue(on.viewsForTesting(of: RoomButton.self).contains { $0.accessibilityLabel() == "Rename" })
        on.close()
    }
}
