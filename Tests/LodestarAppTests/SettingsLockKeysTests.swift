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
        return settings
    }

    private func letter(keys: [SettingsModel.SecurityKey], config: Config = Config()) throws -> String {
        var machine = SettingsModel.MachineState()
        machine.securityKeys = keys
        let general = try XCTUnwrap(SettingsModel.catalog(config: config, machine: machine).first { $0.name == "General" })
        let row = try XCTUnwrap(general.rows.first { $0.path.hasPrefix("\(SettingsModel.lockKeysPath).") })
        return try XCTUnwrap(row.letter)
    }

    func testAPluggedInKeyIsListedUnderGeneral() {
        let settings = controller(keys: [yubikey]) { _ in }
        XCTAssertTrue(settings.shownTextsForTesting.contains("Yubico YubiKey"))
        settings.close()
    }

    func testWithNoKeyGeneralSaysHowToListOne() {
        let general = SettingsModel.catalog(config: Config(), machine: SettingsModel.MachineState()).first { $0.name == "General" }
        let rows = general?.rows.filter { $0.group == "Security keys" } ?? []
        XCTAssertEqual(rows.map(\.title), ["No security key"])
        XCTAssertEqual(rows.first?.control, .readout("Plug in a security key to list it here", sub: nil))
    }

    func testTheLetterChoosesTheKeyByWritingItsEntryWithTheIdWhole() throws {
        var written: [Written] = []
        let settings = controller(keys: [yubikey]) { written.append($0) }
        XCTAssertTrue(try settings.keyForTesting(letter(keys: [yubikey])))
        XCTAssertEqual(written, [Written(path: ["lock", "keys", "com.apple.pivtoken:7E68CA73"], value: .string("Yubico YubiKey"))])
        settings.close()
    }

    func testAnotherPressOfAChosenKeyRemovesItsEntry() throws {
        var written: [Written] = []
        var config = Config()
        config.lockKeys = [yubikey.id: yubikey.name]
        let settings = controller(keys: [yubikey], config: config) { written.append($0) }
        XCTAssertTrue(try settings.keyForTesting(letter(keys: [yubikey], config: config)))
        XCTAssertEqual(written, [Written(path: ["lock", "keys", "com.apple.pivtoken:7E68CA73"], value: nil)])
        settings.close()
    }

    func testAChosenKeyThatIsUnpluggedStaysListedSoItCanBeTurnedOff() {
        var config = Config()
        config.lockKeys = [yubikey.id: yubikey.name]
        let general = SettingsModel.catalog(config: config, machine: SettingsModel.MachineState()).first { $0.name == "General" }
        let row = general?.rows.first { $0.group == "Security keys" }
        XCTAssertEqual(row?.title, "Yubico YubiKey")
        XCTAssertEqual(row?.detail, "Not plugged in")
        XCTAssertEqual(row?.control, .toggle(true))
    }
}
