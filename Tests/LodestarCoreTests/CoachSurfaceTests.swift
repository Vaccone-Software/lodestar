@testable import LodestarCore
@testable import LodestarEngine
@testable import LodestarRecords
@testable import LodestarWindows
import XCTest

final class CoachSurfaceTests: XCTestCase {
    func testHideGuideClaimsTheSurface() {
        XCTAssertTrue(EngineEffect.hideGuide.claimsSurface)
    }

    func testEveryPanelWriterClaimsTheSurface() {
        let writers: [EngineEffect] = [
            .hideGuide,
            .showGuide(kind: .graph, letters: ["b"], deleting: false, note: nil),
            .scrollGuide,
            .hideBars,
            .showSearcher,
            .showWebBar,
            .showCommandsBar,
            .openWindowChooser,
            .enterPaste,
            .toggleCheat,
        ]
        for effect in writers {
            XCTAssertTrue(effect.claimsSurface, "\(effect) writes to the panel")
        }
    }

    func testWindowWorkDoesNotClaimTheSurface() {
        let quiet: [EngineEffect] = [
            .summonGraph(letters: ["b", "x"], beside: false, phrase: .opens(1)),
            .maximizeFocused(beside: false),
            .undoLayout,
            .redoLayout,
            .flipOrientation,
            .indexJump(2),
            .reorder(1),
            .moveDisplay(direction: 1, beside: false),
            .passThrough,
        ]
        for effect in quiet {
            XCTAssertFalse(effect.claimsSurface, "\(effect) leaves the panel alone")
        }
    }

    func testGuideDrawnOverChipDisplacesTheCoach() {
        XCTAssertTrue(Surface.displacesCoach(from: .coach, to: .guide))
    }

    func testHidingTheChipDisplacesTheCoach() {
        XCTAssertTrue(Surface.displacesCoach(from: .coach, to: .none))
    }

    func testFlashOverChipDisplacesTheCoach() {
        XCTAssertTrue(Surface.displacesCoach(from: .coach, to: .flash))
    }

    func testCoachRedrawingItselfIsNotATakeover() {
        XCTAssertFalse(Surface.displacesCoach(from: .coach, to: .coach))
    }

    func testOnlyTheCoachIsDisplaced() {
        for from: SurfaceOwner in [.none, .guide, .flash] {
            for to: SurfaceOwner in [.none, .guide, .flash, .coach] {
                XCTAssertFalse(Surface.displacesCoach(from: from, to: to),
                               "\(from) → \(to) is nobody's loss")
            }
        }
    }

    func testAReadChipCounts() {
        XCTAssertTrue(Coach.offerCounts(stoodFor: Coach.seenSeconds,
                                        ownsSurface: true, present: true))
    }

    func testAnErasedChipDoesNotCount() {
        XCTAssertFalse(Coach.offerCounts(stoodFor: Coach.seenSeconds,
                                         ownsSurface: false, present: true))
    }

    func testAChipNobodyWasThereForDoesNotCount() {
        XCTAssertFalse(Coach.offerCounts(stoodFor: Coach.seenSeconds,
                                         ownsSurface: true, present: false))
    }

    func testAChipTakenDownEarlyDoesNotCount() {
        XCTAssertFalse(Coach.offerCounts(stoodFor: Coach.seenSeconds - 0.1,
                                         ownsSurface: true, present: true))
    }

    func testSettleIsShorterThanTheChipItProtects() {
        XCTAssertGreaterThan(Coach.settleSeconds, 0)
        XCTAssertLessThan(Coach.settleSeconds, Coach.seenSeconds)
        XCTAssertLessThan(Coach.settleSeconds, Coach.chipSeconds)
    }

    func testSettleIsShorterThanTheReshowFloor() {
        XCTAssertLessThan(Coach.settleSeconds, Coach.reshowSeconds)
    }
}
