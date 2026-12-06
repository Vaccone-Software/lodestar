import AppKit
@testable import lodestar
@testable import LodestarCore
import XCTest

final class SettingsFreshnessTests: XCTestCase {
    private func source(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/lodestar").appendingPathComponent(name)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertGreaterThan(text.count, 200, "\(name) was found")
        return text
    }

    func testTheDeviceListIsReadOutsideTheDoctorsMemo() throws {
        let controller = try source("SettingsController.swift")
        XCTAssertTrue(controller.contains("machine.keyboards = attachedKeyboards()"),
                      "the render must read the boards fresh; a memoized list is how the page went stale")
        guard let memo = controller.range(of: "doctorCache = (machine, findings, now)"),
              let fresh = controller.range(of: "machine.keyboards = attachedKeyboards()")
        else {
            return XCTFail("the render's shape has moved; check the freshness still holds")
        }
        XCTAssertTrue(fresh.lowerBound > memo.lowerBound,
                      "the fresh read comes after the memo, so it wins on a cached turn too")
    }

    func testTheMemoizedMachineStateCarriesNoBoards() throws {
        let main = try source("main.swift")
        XCTAssertFalse(main.contains("state.keyboards"),
                       "boards belong to attachedKeyboards, never to the memoized machine state")
        XCTAssertTrue(main.contains("settings.attachedKeyboards = "),
                      "and the window is given that closure")
    }

    func testThePageAsksTheRosterFreshNotTheTapPathsCache() throws {
        let monitor = try source("HealthMonitor.swift")
        guard let range = monitor.range(of: "func attachedKeyboards()") else {
            return XCTFail("the monitor no longer offers the boards")
        }
        let line = monitor[range.lowerBound...].prefix(200)
        XCTAssertTrue(line.contains("roster.refresh()"),
                      "the page's read bypasses the cache the tap path shares")
    }
}
