import AppKit
@testable import lodestar
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarShell
import XCTest

final class StageLifecycleTests: XCTestCase {
    private func pumpCost() -> Double {
        let start = Date()
        for _ in 0 ..< 200 {
            Stage.pump()
        }
        return Date().timeIntervalSince(start)
    }

    private static let systemWindows: Set<String> = ["TUINSWindow", "NSCampoLightweightUIHostWindow"]

    func testADeadStageLeavesNothingAlive() {
        let baseline = pumpCost()
        let before = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        weak var clipboard: ClipboardController?
        weak var engine: HotkeyEngine?
        weak var hud: HUD?
        weak var health: HealthMonitor?
        weak var observations: ObservationStore?
        for _ in 0 ..< 30 {
            autoreleasepool {
                let stage = Stage()
                stage.pressHeld("a", for: 0.05)
                clipboard = stage.clipboard
                engine = stage.engine
                hud = stage.hud
                health = stage.health
                observations = stage.observations
            }
            Stage.pump()
        }
        let deadline = Date().addingTimeInterval(20)
        while health != nil || observations != nil, Date() < deadline {
            Stage.pump()
        }
        XCTAssertNil(clipboard)
        XCTAssertNil(engine)
        XCTAssertNil(hud)
        XCTAssertNil(health)
        XCTAssertNil(observations)
        let ours = NSApplication.shared.windows.filter {
            !Self.systemWindows.contains(String(describing: type(of: $0))) && !before.contains(ObjectIdentifier($0))
        }
        XCTAssertEqual(ours.count, 0, "no panel outlives its stage")
        let after = pumpCost()
        XCTAssertLessThan(after, max(0.5, baseline * 2), "thirty dead stages must not slow the run loop")
    }

    func testAStagesPanelsStayOffEveryRealDisplay() {
        let stage = Stage()
        var shown: [NSWindow] = []
        func look() {
            Stage.pump()
            shown += NSApplication.shared.windows.filter {
                $0.isVisible && !Self.systemWindows.contains(String(describing: type(of: $0))) && !shown.contains($0)
            }
        }
        stage.lode("space")
        stage.pump(until: { stage.searcher.isVisible })
        look()
        stage.press("escape")
        _ = stage.openStrip()
        look()
        stage.press("escape")
        stage.lode(".")
        look()
        let screens = NSScreen.screens.map(\.frame)
        XCTAssertFalse(shown.isEmpty, "something was shown to check")
        for window in shown {
            XCTAssertFalse(screens.contains { $0.intersects(window.frame) },
                           "\(type(of: window)) at \(window.frame) is on a real display")
        }
    }
}
