@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarRecords
import XCTest

final class KeyboardsPageTests: XCTestCase {
    private let kinesis = SettingsModel.Keyboard(id: "7504:24926:782ec294", name: "Kinesis Advantage360",
                                                 builtIn: false, attached: true)
    private let apple = SettingsModel.Keyboard(id: "1452:834:bc1af98d", name: "Apple Internal Keyboard",
                                               builtIn: true, attached: true)

    private func machine(_ keyboards: [SettingsModel.Keyboard]) -> SettingsModel.MachineState {
        var machine = SettingsModel.MachineState()
        machine.keyboards = keyboards
        return machine
    }

    private func page(config: Config = Config(), keyboards: [SettingsModel.Keyboard],
                      selected: String? = nil) -> SettingsModel.Section
    {
        SettingsModel.pages(config: config, machine: machine(keyboards),
                            view: SettingsModel.ViewState(selectedKeyboard: selected))
            .first { $0.name == SettingsModel.keyboardsPage }!
    }

    func testThePageIsAPageOfKeysNotAPlace() {
        let page = page(keyboards: [apple, kinesis])
        XCTAssertEqual(page.parent, "Input")
        XCTAssertFalse(SettingsModel.catalog(config: Config(), machine: machine([apple, kinesis]))
            .contains { $0.name == SettingsModel.keyboardsPage }, "never on the rail")
    }

    func testTheFirstRowChoosesTheBoardAndOpensToTheExternalOne() {
        let page = page(keyboards: [apple, kinesis])
        guard case let .selector(options, labels, current) = page.rows[0].control else {
            return XCTFail("the first row chooses the keyboard")
        }
        XCTAssertEqual(options, [apple.id, kinesis.id])
        XCTAssertEqual(labels, ["Apple Internal Keyboard", "Kinesis Advantage360"])
        XCTAssertEqual(current, kinesis.id)
        XCTAssertTrue(page.rows[0].path.isEmpty, "the window's choice, not the file's")
        XCTAssertTrue(page.rows[0].detail?.hasPrefix(kinesis.id) ?? false,
                      "the id first, so the file can be read against the page")
        XCTAssertTrue(page.rows[0].detail?.contains("Either") ?? false,
                      "and the one naming rule a split board needs")
    }

    func testTheChoiceIsHonoredAndAnUnpluggedBoardSaysSo() {
        let bag = SettingsModel.Keyboard(id: "13364:2064:cf3d8489", name: "Keychron Q1 Max",
                                         builtIn: false, attached: false)
        let page = page(keyboards: [apple, kinesis, bag], selected: bag.id)
        guard case let .selector(_, labels, current) = page.rows[0].control else { return XCTFail() }
        XCTAssertEqual(current, bag.id)
        XCTAssertEqual(labels.last, "Keychron Q1 Max · not attached")
    }

    func testEveryKeyIsARowAtItsOwnPathWithStandardLabelled() throws {
        let page = page(keyboards: [apple, kinesis])
        let keys = page.rows.dropFirst()
        XCTAssertEqual(keys.count, Keys.SpecialKey.allCases.count)
        XCTAssertEqual(keys.map(\.title), Keys.SpecialKey.allCases.map(\.label))
        XCTAssertEqual(keys.map(\.path), Keys.SpecialKey.allCases.map { "health.keyboards.\(kinesis.id).\($0.rawValue)" })
        XCTAssertTrue(keys.allSatisfy(\.isDefault))
        XCTAssertEqual(keys.first?.group, "Keys")
        XCTAssertTrue(keys.dropFirst().allSatisfy { $0.group == nil }, "one heading, not fourteen")
        let enter = try XCTUnwrap(keys.first { $0.title == "Enter" })
        guard case let .choice(options, labels, current) = enter.control else { return XCTFail() }
        XCTAssertEqual(options.count, 16, "standard, then three sides by five fingers")
        XCTAssertEqual(options[0], "")
        XCTAssertEqual(labels[0], "Right pinky · standard")
        XCTAssertEqual(options[1...].map(\.self), FingerMap.Placement.all.map(\.text))
        XCTAssertEqual(labels[1], "Left thumb")
        XCTAssertEqual(current, "")
        let space = try XCTUnwrap(keys.first { $0.title == "Space" })
        if case let .choice(_, labels, _) = space.control {
            XCTAssertEqual(labels[0], "Either thumb · standard")
        }
    }

    func testADeclaredPlacementShowsAsTheRowsValueAndMarksItChanged() throws {
        var config = Config()
        config.fingerMap = FingerMap([kinesis.id: [.enter: FingerMap.Placement(.right, .thumb)]])
        let page = page(config: config, keyboards: [apple, kinesis])
        let enter = try XCTUnwrap(page.rows.first { $0.title == "Enter" })
        XCTAssertFalse(enter.isDefault)
        if case let .choice(_, _, current) = enter.control {
            XCTAssertEqual(current, "right thumb")
        }
        let tab = try XCTUnwrap(page.rows.first { $0.title == "Tab" })
        XCTAssertTrue(tab.isDefault)
        let applePage = self.page(config: config, keyboards: [apple, kinesis], selected: apple.id)
        XCTAssertTrue(applePage.rows.dropFirst().allSatisfy(\.isDefault))
    }

    func testTheHealthRowSummarizesTheExternalBoards() throws {
        var config = Config()
        config.fingerMap = FingerMap([kinesis.id: [.enter: FingerMap.Placement(.right, .thumb),
                                                   .space: FingerMap.Placement(.right, .thumb)]])
        let coach = try XCTUnwrap(SettingsModel.catalog(config: config, machine: machine([apple, kinesis]))
            .first { $0.name == "Input" })
        let row = try XCTUnwrap(coach.rows.first { $0.path == "health.keyboards" })
        XCTAssertEqual(row.detail, "Kinesis Advantage360 · 2 keys differ")
        XCTAssertFalse(row.isDefault)
        let bare = try XCTUnwrap(SettingsModel.catalog(config: Config(), machine: machine([apple, kinesis]))
            .first { $0.name == "Input" }?.rows.first { $0.path == "health.keyboards" })
        XCTAssertEqual(bare.detail, "Kinesis Advantage360 · standard")
        XCTAssertTrue(bare.isDefault)
        let none = try XCTUnwrap(SettingsModel.catalog(config: Config(), machine: machine([apple]))
            .first { $0.name == "Input" }?.rows.first { $0.path == "health.keyboards" })
        XCTAssertTrue(none.detail?.contains("split or custom keyboard") ?? false)
    }

    func testABoardNeitherAttachedNorDeclaredIsAbsent() throws {
        let gone = SettingsModel.Keyboard(id: "13364:2064:cf3d8489", name: "Keychron Q1 Max",
                                          builtIn: false, attached: true)
        var config = Config()
        config.fingerMap = FingerMap([gone.id: [.enter: FingerMap.Placement(.right, .thumb)]])
        let declared = page(config: config, keyboards: [apple, kinesis], selected: nil)
        guard case let .selector(options, labels, _) = declared.rows[0].control else { return XCTFail() }
        XCTAssertFalse(options.contains(gone.id), "the machine did not offer it, so the page cannot")
        XCTAssertFalse(labels.contains { $0.contains("Keychron") })
        let coach = try XCTUnwrap(SettingsModel.catalog(config: Config(), machine: machine([apple, kinesis]))
            .first { $0.name == "Input" })
        XCTAssertFalse(try XCTUnwrap(coach.rows.first { $0.path == "health.keyboards" }?
                .detail?.contains("Keychron")))
    }

    func testWithNoKeyboardThePageSaysSoInsteadOfGuessing() {
        let page = page(keyboards: [])
        XCTAssertEqual(page.rows.count, 1)
        guard case .readout = page.rows[0].control else { return XCTFail("a readout, not a choice") }
    }
}
