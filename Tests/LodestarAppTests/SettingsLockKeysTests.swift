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
        settings.renderForTesting(place: SettingsModel.placeIndex("General"))
        settings.openForTesting(page: SettingsModel.securityKeysPage)
        return settings
    }

    private func machine(_ keys: [SettingsModel.SecurityKey]) -> SettingsModel.MachineState {
        var machine = SettingsModel.MachineState()
        machine.securityKeys = keys
        return machine
    }

    private func general(_ config: Config = Config(), keys: [SettingsModel.SecurityKey] = []) -> [SettingsModel.Row] {
        SettingsModel.catalog(config: config, machine: machine(keys)).first { $0.name == "General" }?
            .rows.filter { $0.group == "Auto-lock" } ?? []
    }

    private func page(_ config: Config = Config(), keys: [SettingsModel.SecurityKey]) -> SettingsModel.Section? {
        SettingsModel.pages(config: config, machine: machine(keys)).first { $0.name == SettingsModel.securityKeysPage }
    }

    func testGeneralHasAnAutoLockSwitchAndAPageOfKeys() {
        let rows = general()
        XCTAssertEqual(rows.map(\.title), ["Auto-lock", "Security keys"])
        XCTAssertEqual(rows.first?.path, "lock.enabled")
        XCTAssertEqual(rows.first?.control, .toggle(false))
        XCTAssertEqual(rows.last?.control, .page(SettingsModel.securityKeysPage))
    }

    func testTheKeysRowNamesTheChosenKeys() {
        var config = Config()
        config.lockKeys = [yubikey.id: yubikey.name]
        XCTAssertEqual(general(config, keys: [yubikey]).last?.detail, "Yubico YubiKey")
    }

    func testThePageListsAPluggedInKey() {
        let settings = controller(keys: [yubikey]) { _ in }
        XCTAssertTrue(settings.shownTextsForTesting.contains("Yubico YubiKey"))
        settings.close()
    }

    func testWithNoKeyThePageSaysHowToListOne() {
        let rows = page(keys: [])?.rows ?? []
        XCTAssertEqual(rows.map(\.title), ["No security key"])
        XCTAssertEqual(rows.first?.control, .readout("Plug in a security key to list it here", sub: nil))
    }

    func testThePageSaysWhenAutoLockIsOff() {
        XCTAssertNotNil(page(keys: [yubikey])?.note)
        var config = Config()
        config.lockEnabled = true
        XCTAssertNil(page(config, keys: [yubikey])?.note)
    }

    func testTheLetterChoosesTheKeyByWritingItsEntryWithTheIdWhole() throws {
        var written: [Written] = []
        let settings = controller(keys: [yubikey]) { written.append($0) }
        let letter = try XCTUnwrap(page(keys: [yubikey])?.rows.first?.letter)
        XCTAssertTrue(settings.keyForTesting(letter))
        XCTAssertEqual(written, [Written(path: ["lock", "keys", "com.apple.pivtoken:7E68CA73"], value: .string("Yubico YubiKey"))])
        settings.close()
    }

    func testAnotherPressOfAChosenKeyRemovesItsEntry() throws {
        var written: [Written] = []
        var config = Config()
        config.lockKeys = [yubikey.id: yubikey.name]
        let settings = controller(keys: [yubikey], config: config) { written.append($0) }
        let letter = try XCTUnwrap(page(config, keys: [yubikey])?.rows.first?.letter)
        XCTAssertTrue(settings.keyForTesting(letter))
        XCTAssertEqual(written, [Written(path: ["lock", "keys", "com.apple.pivtoken:7E68CA73"], value: nil)])
        settings.close()
    }

    func testAChosenKeyThatIsUnpluggedStaysListedSoItCanBeTurnedOff() {
        var config = Config()
        config.lockKeys = [yubikey.id: yubikey.name]
        let row = page(config, keys: [])?.rows.first
        XCTAssertEqual(row?.title, "Yubico YubiKey")
        XCTAssertEqual(row?.detail, "Not plugged in")
        XCTAssertEqual(row?.control, .toggle(true))
    }
}
