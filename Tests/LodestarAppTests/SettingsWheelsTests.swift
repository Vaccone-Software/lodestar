import AppKit
@testable import lodestar
@testable import LodestarCore
import XCTest

final class SettingsWheelsTests: XCTestCase {
    private struct Written: Equatable {
        var path: [String]
        var value: ConfigValue?
    }

    private let protoarc = SettingsModel.Wheel(id: "9639:64160:ab12cd34", name: "ProtoArc EM11 NL", present: true)
    private let app = SettingsModel.Wheel(id: "app:com.example.mousetool", name: "Mouse Tool", present: true)

    private func controller(wheels: [SettingsModel.Wheel], config: Config = Config(), inputMonitoring: String = "Granted",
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
        settings.machineState = {
            var machine = SettingsModel.MachineState()
            machine.inputMonitoring = inputMonitoring
            return machine
        }
        settings.heardWheels = { wheels }
        settings.config = config
        settings.renderForTesting(place: SettingsModel.placeIndex("Input"))
        return settings
    }

    func testTheInputPlaceListsTheSources() {
        let settings = controller(wheels: [protoarc]) { _ in }
        XCTAssertNil(settings.pageForTesting)
        XCTAssertTrue(settings.shownTextsForTesting.contains("ProtoArc EM11 NL"))
        settings.close()
    }

    func testTheLetterTicksAMouseByWritingItsEntry() {
        var written: [Written] = []
        let settings = controller(wheels: [protoarc, app]) { written.append($0) }
        XCTAssertTrue(settings.keyForTesting("g"))
        XCTAssertEqual(written, [Written(path: ["mice", "reversed-wheels", protoarc.id], value: .string(protoarc.name))])
        settings.close()
    }

    func testAnAppIsTickedUnderItsOwnNameAndItsIdIsNotSplit() {
        var written: [Written] = []
        let settings = controller(wheels: [protoarc, app]) { written.append($0) }
        XCTAssertTrue(settings.keyForTesting("h"))
        XCTAssertEqual(written, [Written(path: ["mice", "reversed-wheels", "app:com.example.mousetool"],
                                         value: .string("Mouse Tool"))])
        settings.close()
    }

    func testAnotherPressOfATickedSourceRemovesItsEntry() {
        var written: [Written] = []
        var config = Config()
        config.reversedWheels = [protoarc.id: protoarc.name, app.id: app.name]
        let settings = controller(wheels: [protoarc, app], config: config) { written.append($0) }
        XCTAssertTrue(settings.keyForTesting("g"))
        XCTAssertTrue(settings.keyForTesting("h"))
        XCTAssertEqual(written, [Written(path: ["mice", "reversed-wheels", protoarc.id], value: nil),
                                 Written(path: ["mice", "reversed-wheels", "app:com.example.mousetool"], value: nil)])
        settings.close()
    }

    func testWithoutInputMonitoringAPressWritesNothing() {
        var written: [Written] = []
        let settings = controller(wheels: [protoarc], inputMonitoring: "Not granted") { written.append($0) }
        settings.keyForTesting("g")
        XCTAssertEqual(written, [])
        settings.close()
    }

    func testThePlaceSaysWhenItIsOnScreen() {
        var shown: [Bool] = []
        let settings = SettingsController.preview(-1)
        settings.miceShowing = { shown.append($0) }
        settings.heardWheels = { [] }
        settings.renderForTesting(place: SettingsModel.placeIndex("Keep"))
        XCTAssertEqual(shown, [])
        settings.renderForTesting(place: SettingsModel.placeIndex("Input"))
        settings.rerender()
        XCTAssertEqual(shown, [true], "once, not once a render")
        settings.openForTesting(page: SettingsModel.keyboardsPage)
        XCTAssertEqual(shown, [true, false], "a page of Input is not the group")
        settings.openForTesting(place: "Input")
        XCTAssertEqual(shown, [true, false, true])
        settings.openForTesting(place: nil)
        XCTAssertEqual(shown, [true, false, true, false])
        settings.close()
    }

    func testClosingTheWindowSaysTheListIsNoLongerWatched() {
        var shown: [Bool] = []
        let settings = SettingsController.preview(-1)
        settings.miceShowing = { shown.append($0) }
        settings.heardWheels = { [] }
        settings.renderForTesting(place: SettingsModel.placeIndex("Input"))
        XCTAssertEqual(shown, [true])
        settings.close()
        XCTAssertEqual(shown, [true, false])
    }

    func testALitSourceWearsTheLandingBorder() {
        var lit: Set<String> = []
        let settings = controller(wheels: [protoarc, app]) { _ in }
        settings.litWheels = { lit }
        settings.rerender()
        let plain = settings.viewsForTesting(of: LandingStep.self).count
        lit = [protoarc.id]
        settings.rerender()
        XCTAssertEqual(settings.viewsForTesting(of: LandingStep.self).count, plain + 1)
        lit = [protoarc.id, app.id]
        settings.rerender()
        XCTAssertEqual(settings.viewsForTesting(of: LandingStep.self).count, plain + 2)
        lit = []
        settings.rerender()
        XCTAssertEqual(settings.viewsForTesting(of: LandingStep.self).count, plain, "unlit when it stops")
        settings.close()
    }

    func testNothingIsLitWhileInputIsNotOnScreen() {
        let settings = controller(wheels: [protoarc]) { _ in }
        settings.litWheels = { [self.protoarc.id] }
        settings.renderForTesting(place: SettingsModel.placeIndex("Keep"))
        XCTAssertEqual(settings.viewsForTesting(of: LandingStep.self).count, 0)
        settings.openForTesting(page: SettingsModel.keyboardsPage)
        XCTAssertEqual(settings.viewsForTesting(of: LandingStep.self).count, 0)
        settings.close()
    }

    func testTheSourcesAreReadOutsideTheDoctorsMemo() throws {
        let url = DesignDriftTests.appSources.appendingPathComponent("SettingsController.swift")
        let controller = try String(contentsOf: url, encoding: .utf8)
        guard let memo = controller.range(of: "doctorCache = (machine, findings, now)"),
              let fresh = controller.range(of: "machine.wheels = heardWheels()")
        else {
            return XCTFail("the render's shape has moved; check the freshness still holds")
        }
        XCTAssertTrue(fresh.lowerBound > memo.lowerBound)
        let main = try String(contentsOf: DesignDriftTests.appSources.appendingPathComponent("main.swift"), encoding: .utf8)
        XCTAssertFalse(main.contains("state.wheels"), "the sources belong to heardWheels, never to the memoized state")
    }
}
