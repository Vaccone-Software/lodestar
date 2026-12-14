import AppKit
@testable import lodestar
@testable import LodestarCore
@testable import LodestarEditor
@testable import LodestarLanguage
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarShell
@testable import LodestarWindows
import XCTest

final class LensTransitionTests: XCTestCase {
    private final class MarkLens: EditorLens {
        var enabled = true
        var lensMarks: [EditorController.Mark]
        var landing: [() -> Void] = []
        var deferred = false
        init(count: Int) {
            lensMarks = (0 ..< count).map { i in
                EditorController.Mark(
                    issue: EditorIssue(range: NSRange(location: 10 * i, length: 4), original: "wrd\(i)",
                                       replacement: "word\(i)", kind: .spelling),
                    rect: CGRect(x: 10 + 60 * CGFloat(i), y: 300, width: 50, height: 18),
                )
            }
        }

        func fix(_ mark: EditorController.Mark, completion: @escaping (Bool) -> Void) {
            lensMarks.removeAll { $0 == mark }
            if deferred {
                landing.append { completion(true) }
            } else {
                completion(true)
            }
        }

        func fixAll(_ marks: [EditorController.Mark], completion: @escaping (Int) -> Void) {
            lensMarks.removeAll { marks.contains($0) }
            if deferred {
                landing.append { completion(marks.count) }
            } else {
                completion(marks.count)
            }
        }

        func ignore(_ mark: EditorController.Mark) {
            lensMarks.removeAll { $0 == mark }
        }

        func learn(_ mark: EditorController.Mark) {
            lensMarks.removeAll { $0 == mark }
        }

        func refill(_ count: Int) {
            lensMarks = MarkLens(count: count).lensMarks
        }
    }

    private final class App {
        var log: [(pid: pid_t, keys: [SelectController.HeldKey], paced: Bool)] = []
        var owed: [() -> Void] = []
        var keys: [SelectController.HeldKey] {
            log.flatMap(\.keys)
        }
    }

    private final class Sensor {
        var runs = 0
    }

    private func stand(_ stage: Stage, pid: pid_t = 1) {
        stage.model.stand(WindowModel.Window(
            id: 9, element: AXUIElementCreateSystemWide(), pid: pid, appName: "Slack",
            bundleID: "com.tinyspeck.slackmacgap", title: "editor",
            frame: CGRect(x: 0, y: 0, width: 900, height: 700),
            isMinimized: false, isAlive: true, lastFocused: Date(),
        ))
    }

    private func rig(marks: Int = 2) -> (Stage, MarkLens, Sensor) {
        let stage = Stage()
        stand(stage)
        let lens = MarkLens(count: marks)
        stage.engine.appEditor = lens
        stage.engine.select.holdsFix = { _ in false }
        stage.engine.select.observations = stage.observations
        let sensor = Sensor()
        stage.engine.select.sensing = { _ in sensor.runs += 1; return nil }
        return (stage, lens, sensor)
    }

    private func reads(_ stage: Stage, _ sensor: Sensor, _ count: Int,
                       file: StaticString = #filePath, line: UInt = #line)
    {
        stage.pump(until: { sensor.runs >= count }, file: file, line: line)
        stage.settle(turns: Self.afterReading)
    }

    private static let afterReading = 20

    private func scrolls(_ stage: Stage) -> [ObservationEvent] {
        stage.observations.flush()
        return stage.observations.log.recent(days: 30, now: stage.clock.now.addingTimeInterval(1))
            .filter { $0.kind == .scroll }
    }

    private func selects(_ stage: Stage) -> [ObservationEvent] {
        stage.observations.flush()
        return stage.observations.log.recent(days: 30, now: stage.clock.now.addingTimeInterval(1))
            .filter { $0.kind == .select }
    }

    private func state(_ stage: Stage) -> String {
        stage.engine.stateDescription
    }

    func testHintsToSelectLeavesASessionThatReads() {
        let (stage, lens, sensor) = rig()
        withExtendedLifetime(lens) {
            stage.lode("tab")
            XCTAssertTrue(state(stage).contains("hints"))
            stage.settle(turns: Self.afterReading)
            XCTAssertEqual(sensor.runs, 0, "the editor's lens reads no screen")
            stage.lode("/")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "select")
            reads(stage, sensor, 1)
            XCTAssertEqual(sensor.runs, 1, "select's session reads the screen: the old lens ending did not end it")
        }
    }

    func testSelectToHintsLeavesASessionThatReads() {
        let (stage, lens, sensor) = rig()
        withExtendedLifetime(lens) {
            stage.lode("/")
            stage.settle(turns: 5)
            reads(stage, sensor, 1)
            XCTAssertEqual(sensor.runs, 1)
            stage.lode(";")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "hints")
            reads(stage, sensor, 2)
            XCTAssertEqual(sensor.runs, 2, "the click door's session reads the screen: select ending did not end it")
        }
    }

    func testHintsToEditorLeavesALensThatIsDrawn() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.lode("tab")
            XCTAssertTrue(stage.engine.pill.isVisible)
            stage.lode("tab")
            stage.settle(turns: 5)
            XCTAssertTrue(state(stage).contains("hints"))
            XCTAssertFalse(stage.engine.select.shownChips.isEmpty, "the new lens letters its marks")
            XCTAssertTrue(stage.engine.pill.isVisible, "and wears its pill")
        }
    }

    func testScrollAimToSelectLeavesASessionThatReads() {
        let (stage, lens, sensor) = rig()
        withExtendedLifetime(lens) {
            stage.lode("`")
            stage.press("/")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "scroll+aim")
            reads(stage, sensor, 1)
            XCTAssertEqual(sensor.runs, 1)
            stage.lode("/")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "select")
            reads(stage, sensor, 2)
            XCTAssertEqual(sensor.runs, 2, "select's session reads the screen: the aim band ending did not end it")
        }
    }

    func testScrollAimToHintsLeavesASessionThatReads() {
        let (stage, lens, sensor) = rig()
        withExtendedLifetime(lens) {
            stage.lode("`")
            stage.press("/")
            stage.settle(turns: 5)
            reads(stage, sensor, 1)
            XCTAssertEqual(sensor.runs, 1)
            stage.lode(";")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "hints")
            reads(stage, sensor, 2)
            XCTAssertEqual(sensor.runs, 2, "the click door's session reads the screen: the aim band ending did not end it")
        }
    }

    func testScrollAimToEditorLeavesALensThatIsDrawn() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.lode("`")
            stage.press("/")
            stage.settle(turns: 5)
            stage.lode("tab")
            stage.settle(turns: 5)
            XCTAssertTrue(state(stage).contains("hints"))
            XCTAssertFalse(stage.engine.select.shownChips.isEmpty, "the editor's lens letters its marks")
            XCTAssertTrue(stage.engine.pill.isVisible, "and wears its pill")
        }
    }

    func testScrollToEditorLeavesALensThatIsDrawn() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.lode("`")
            XCTAssertTrue(stage.engine.pill.isVisible)
            stage.lode("tab")
            stage.settle(turns: 5)
            XCTAssertTrue(state(stage).contains("hints"))
            XCTAssertTrue(stage.engine.pill.isVisible, "the editor's lens wears its pill")
            XCTAssertFalse(stage.engine.select.shownChips.isEmpty, "and letters its marks")
        }
    }

    func testScrollToSelectLeavesASessionThatReads() {
        let (stage, lens, sensor) = rig()
        withExtendedLifetime(lens) {
            stage.lode("`")
            stage.lode("/")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "select")
            reads(stage, sensor, 1)
            XCTAssertEqual(sensor.runs, 1, "select's session reads the screen")
        }
    }

    func testScrollToHintsLeavesASessionThatReads() {
        let (stage, lens, sensor) = rig()
        withExtendedLifetime(lens) {
            stage.lode("`")
            stage.lode(";")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "hints")
            reads(stage, sensor, 1)
            XCTAssertEqual(sensor.runs, 1, "the click door's session reads the screen")
        }
    }

    func testBacktickInScrollRecordsTheSessionItEndsAndTheOneItBegins() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.lode("`")
            stage.press("d")
            stage.press("k")
            stage.lode("`")
            XCTAssertEqual(state(stage), "scroll")
            stage.press("escape")
            let records = scrolls(stage)
            XCTAssertEqual(records.first?.action, "toggle")
            XCTAssertEqual(records.first?.pages, 1, "the session the toggle ended keeps its page")
            XCTAssertEqual(records.first?.keys, 1, "and its key")
            XCTAssertEqual(records.map(\.action), ["toggle", "escape"], "the session it began is recorded when it ends")
        }
    }

    func testARefusedEditorEntryTouchesNothing() {
        let (stage, lens, _) = rig(marks: 0)
        withExtendedLifetime(lens) {
            stage.lode("tab")
            XCTAssertEqual(state(stage), "idle")
            XCTAssertEqual(stage.engine.select.door, .anchor, "no session began")
            stage.observations.flush()
            let verbs = stage.observations.log.recent(days: 30, now: stage.clock.now.addingTimeInterval(1))
                .filter { $0.kind == .verb }.map(\.verb)
            XCTAssertTrue(verbs.isEmpty, "and no verb was counted: \(verbs)")
        }
    }

    func testScrollsPillNamesTheAppItReads() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.lode("`")
            XCTAssertEqual(stage.engine.pill.state?.app, "Slack")
        }
    }

    func testAToggledScrollSessionDiscoversItsPanes() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            var discovered = 0
            stage.lode("`")
            stage.scroller.onPanesDiscovered = { discovered += 1 }
            stage.lode("`")
            stage.pump(until: { discovered > 0 }, within: 5)
            XCTAssertGreaterThan(discovered, 0, "discovery of the new session was not cut off by the old one's exit")
        }
    }

    func testKeepFromScrollEndsScroll() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.seedClip("kept")
            stage.lode("`")
            stage.press("d")
            XCTAssertTrue(stage.engine.pill.isVisible)
            stage.openStrip()
            XCTAssertTrue(state(stage).hasPrefix("paste"))
            XCTAssertFalse(stage.engine.pill.isVisible, "scroll's pill goes when Keep comes")
            XCTAssertEqual(scrolls(stage).map(\.action).count, 1, "scroll's session is recorded as it ends")
            stage.press("escape")
            XCTAssertEqual(state(stage), "idle")
            XCTAssertFalse(stage.engine.pill.isVisible, "and stays gone when Keep closes")
        }
    }

    func testKeepFromScrollAimEndsBoth() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.seedClip("kept")
            stage.lode("`")
            stage.press("/")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "scroll+aim")
            stage.openStrip()
            XCTAssertTrue(state(stage).hasPrefix("paste"))
            XCTAssertFalse(stage.engine.pill.isVisible, "the aim band's pill goes when Keep comes")
            XCTAssertEqual(scrolls(stage).count, 1, "scroll's session is recorded as it ends")
        }
    }

    func testKeepFromHintsEndsTheLens() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.seedClip("kept")
            stage.lode("tab")
            XCTAssertFalse(stage.engine.select.shownChips.isEmpty)
            stage.openStrip()
            XCTAssertTrue(state(stage).hasPrefix("paste"))
            XCTAssertTrue(stage.engine.select.shownChips.isEmpty, "the lens's chips go when Keep comes")
            XCTAssertFalse(stage.engine.pill.isVisible, "and its pill")
        }
    }

    func testKeepFromSelectEndsTheSession() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.seedClip("kept")
            stage.lode("/")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "select")
            XCTAssertTrue(selects(stage).isEmpty)
            stage.openStrip()
            XCTAssertTrue(state(stage).hasPrefix("paste"))
            XCTAssertEqual(selects(stage).count, 1, "select's session is ended, and recorded as it ends")
        }
    }

    func testKeepFromAChainEndsTheChain() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.seedClip("kept")
            stage.lode("b")
            stage.clock.advance(by: 2)
            XCTAssertTrue(state(stage).hasPrefix("chain"))
            XCTAssertEqual(stage.hud.owner, .guide, "the chain's guide stands")
            stage.openStrip()
            XCTAssertTrue(state(stage).hasPrefix("paste"))
            XCTAssertNotEqual(stage.hud.owner, .guide, "the chain's guide goes when Keep comes")
        }
    }

    func testKeepFromAChainRecordsTheAbandon() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.seedClip("kept")
            stage.lode("b")
            stage.clock.advance(by: 2)
            stage.openStrip()
            stage.observations.flush()
            let abandons = stage.observations.log.recent(days: 30, now: stage.clock.now.addingTimeInterval(1))
                .filter { $0.kind == .abandon }
            XCTAssertEqual(abandons.count, 1, "the chain Keep ended is recorded as abandoned")
            XCTAssertEqual(abandons.first?.chain ?? [], ["b"])
        }
    }

    func testKeepWithNothingToPasteLeavesScrollAlone() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.lode("`")
            stage.openStrip()
            XCTAssertEqual(state(stage), "scroll")
            XCTAssertTrue(stage.engine.pill.isVisible)
            XCTAssertTrue(scrolls(stage).isEmpty, "the session goes on")
            stage.wheel = []
            XCTAssertTrue(stage.press("d"), "scroll's key is still scroll's")
            stage.settle(turns: 5)
            XCTAssertEqual(stage.wheel.count, 1)
        }
    }

    func testKeepWithNothingToPasteLeavesTheEditorLensAlone() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.lode("tab")
            stage.openStrip()
            XCTAssertTrue(state(stage).contains("hints"))
            XCTAssertFalse(stage.engine.select.shownChips.isEmpty)
            XCTAssertTrue(stage.engine.pill.isVisible)
        }
    }

    func testKeepWithNothingToPasteLeavesAChainAlone() {
        let (stage, lens, _) = rig()
        withExtendedLifetime(lens) {
            stage.lode("b")
            stage.clock.advance(by: 2)
            stage.openStrip()
            XCTAssertTrue(state(stage).hasPrefix("chain"))
        }
    }

    private func holding(_ stage: Stage, _ lens: MarkLens, _ app: App, typed: [String] = ["h", "i"]) throws {
        lens.deferred = true
        stage.engine.select.holdsFix = { _ in true }
        stage.engine.select.replay = { pid, keys, paced, done in
            app.log.append((pid, keys, paced))
            app.owed.append(done)
        }
        stage.lode("tab")
        try stage.press(XCTUnwrap(stage.engine.select.shownChips.first?.label))
        for key in typed {
            stage.press(key)
        }
        XCTAssertTrue(app.keys.isEmpty, "held while the fix lands")
    }

    func testEscapeDuringALandingFixStillPutsTheTypingIn() throws {
        let (stage, lens, _) = rig(marks: 1)
        let app = App()
        try withExtendedLifetime(lens) {
            try holding(stage, lens, app)
            stage.press("escape")
            XCTAssertEqual(state(stage), "idle")
            stage.settle(turns: 5)
            XCTAssertTrue(app.keys.isEmpty, "not before the fix has landed")
            lens.landing.forEach { $0() }
            stage.settle(turns: 5)
            XCTAssertEqual(app.keys, [.text("hi")], "what the hand typed reaches the app, once, after esc")
            XCTAssertEqual(app.log.map(\.paced), [true], "behind the fix")
        }
    }

    func testALodeGestureDuringALandingFixStillPutsTheTypingIn() throws {
        let (stage, lens, _) = rig(marks: 1)
        let app = App()
        try withExtendedLifetime(lens) {
            try holding(stage, lens, app)
            stage.lode(";")
            XCTAssertEqual(state(stage), "idle")
            XCTAssertTrue(app.keys.isEmpty, "not before the fix has landed")
            lens.landing.forEach { $0() }
            stage.settle(turns: 5)
            XCTAssertEqual(app.keys, [.text("hi")], "what the hand typed reaches the app, once, after lode ;")
        }
    }

    func testADetachedHoldPutsItsKeysInTheAppItWasMadeFor() throws {
        let (stage, lens, _) = rig(marks: 1)
        let app = App()
        try withExtendedLifetime(lens) {
            try holding(stage, lens, app)
            stage.press("escape")
            stage.settle(turns: 3)
            stand(stage, pid: 7)
            stage.lode(";")
            stage.settle(turns: 3)
            XCTAssertEqual(state(stage), "hints")
            lens.landing.forEach { $0() }
            stage.settle(turns: 5)
            XCTAssertEqual(app.log.map(\.pid), [1], "the app the fix was made in, not the one in front now")
            XCTAssertEqual(app.keys, [.text("hi")])
        }
    }

    func testADetachedHoldIsLiftedByTheLimitToo() throws {
        let (stage, lens, _) = rig(marks: 1)
        let app = App()
        try withExtendedLifetime(lens) {
            try holding(stage, lens, app)
            stage.press("escape")
            stage.pump(until: { !app.keys.isEmpty }, within: SelectController.settleLimit + 2)
            XCTAssertEqual(app.keys, [.text("hi")])
            lens.landing.forEach { $0() }
            stage.settle(turns: 5)
            XCTAssertEqual(app.keys, [.text("hi")], "and the fix reporting after the limit puts nothing in twice")
        }
    }

    func testANewSessionDoesNotFlushOrDropADetachedHold() throws {
        let (stage, lens, _) = rig(marks: 1)
        let app = App()
        try withExtendedLifetime(lens) {
            try holding(stage, lens, app)
            stage.lode("/")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "select")
            XCTAssertTrue(app.keys.isEmpty, "the new session did not flush the old hold")
            lens.landing.forEach { $0() }
            stage.settle(turns: 5)
            XCTAssertEqual(app.keys, [.text("hi")], "and did not drop it")
            app.owed.forEach { $0() }
            stage.settle(turns: 5)
            XCTAssertEqual(app.keys, [.text("hi")], "once")
            XCTAssertEqual(state(stage), "select", "and the old hold finishing did not end the new session")
        }
    }

    func testAnOldReplayCompletingDoesNotEndANewerLens() throws {
        let (stage, lens, _) = rig(marks: 1)
        let app = App()
        try withExtendedLifetime(lens) {
            try holding(stage, lens, app)
            lens.landing.forEach { $0() }
            XCTAssertEqual(app.keys, [.text("hi")], "the fix landed and the typing is going in")
            XCTAssertEqual(app.owed.count, 1)
            stage.press("escape")
            XCTAssertEqual(state(stage), "idle")
            stage.lode(";")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "hints", "a click door session of its own")
            app.owed.forEach { $0() }
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "hints", "the old replay finishing is not this session's ending")
        }
    }

    func testADetachedHoldThatKeptNothingLeavesNothingBehind() throws {
        let (stage, lens, _) = rig(marks: 1)
        let app = App()
        try withExtendedLifetime(lens) {
            try holding(stage, lens, app, typed: [])
            stage.press("escape")
            stage.lode(";")
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "hints")
            lens.landing.forEach { $0() }
            stage.settle(turns: 5)
            XCTAssertEqual(state(stage), "hints", "the fix landing is not this session's ending")
            XCTAssertTrue(app.log.isEmpty, "and nothing was put in")
        }
    }

    func testANewSessionDoesNotInheritTheLastHold() throws {
        let (stage, lens, _) = rig(marks: 1)
        let app = App()
        try withExtendedLifetime(lens) {
            try holding(stage, lens, app, typed: [])
            stage.press("escape")
            lens.refill(2)
            stage.lode("tab")
            XCTAssertTrue(state(stage).contains("hints"))
            stage.press("1")
            lens.landing.forEach { $0() }
            stage.settle(turns: 5)
            XCTAssertTrue(app.log.isEmpty, "the new lens's key was not held for the old fix")
            XCTAssertTrue(state(stage).contains("hints"))
            XCTAssertFalse(stage.engine.select.shownChips.isEmpty, "and its chips stand")
        }
    }

    func testANewSessionsOwnHoldIsIndependentOfTheDetachedOne() throws {
        let (stage, lens, _) = rig(marks: 1)
        let app = App()
        try withExtendedLifetime(lens) {
            try holding(stage, lens, app, typed: ["a"])
            stage.press("escape")
            lens.refill(1)
            stage.lode("tab")
            try stage.press(XCTUnwrap(stage.engine.select.shownChips.first?.label))
            stage.press("b")
            XCTAssertTrue(app.keys.isEmpty)
            XCTAssertEqual(lens.landing.count, 2)
            lens.landing[0]()
            stage.settle(turns: 5)
            XCTAssertEqual(app.keys, [.text("a")], "the old fix's landing puts the old keys in, and only those")
            XCTAssertTrue(state(stage).contains("hints"), "while the new fix is still landing")
            lens.landing[1]()
            stage.settle(turns: 5)
            XCTAssertEqual(app.keys, [.text("a"), .text("b")])
        }
    }

    func testANonTypingKeyEndsALiveHoldAndTheTypingGoesInFirst() throws {
        let (stage, lens, _) = rig(marks: 1)
        let app = App()
        try withExtendedLifetime(lens) {
            try holding(stage, lens, app)
            XCTAssertFalse(stage.press("left"), "the arrow goes on to the app")
            XCTAssertEqual(app.keys, [.text("hi")], "after what was typed")
            XCTAssertEqual(app.log.map(\.paced), [false], "now, so it is in before the key")
            lens.landing.forEach { $0() }
            stage.settle(turns: 5)
            XCTAssertEqual(app.keys, [.text("hi")], "and once")
        }
    }
}
