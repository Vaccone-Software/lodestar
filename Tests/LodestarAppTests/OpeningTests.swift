import AppKit
@testable import LodestarConfig
@testable import LodestarShell
import XCTest

final class OpeningTests: XCTestCase {
    private func run(_ opening: Opening, editor: Bool = true, offersApps: Bool = false) -> OpeningRun {
        OpeningRun(opening: opening, scenes: opening.scenes(editor: editor, offersApps: offersApps))
    }

    private static func strokes(_ step: Opening.Step) -> [OpeningRun.Input] {
        switch step {
        case .star, .holdStar: [.star(down: true), .star(down: false)]
        case let .press(key, star, shift, command): [.key(key, star: star, shift: shift, command: command)]
        case let .type(word): word.map { .key(String($0)) }
        case let .hold(key): [.key(key), .up(key)]
        }
    }

    static func play(_ run: inout OpeningRun, _ step: Opening.Step, at now: TimeInterval) -> OpeningRun.Answer {
        var answer = OpeningRun.Answer.nothing
        for (index, stroke) in strokes(step).enumerated() {
            if index > 0, step == .holdStar {
                _ = run.held(OpeningRun.holdSeconds)
            }
            if index > 0, case .hold = step {
                _ = run.move(by: 1)
            }
            answer = run.take(stroke, at: now)
        }
        return answer
    }

    func testEveryOpeningCanBePlayedToItsEnd() {
        for opening in Opening.allCases {
            var run = run(opening, offersApps: true)
            var now: TimeInterval = 0
            var last = OpeningRun.Answer.nothing
            for _ in run.scenes.indices {
                let scene = run.scene
                for step in scene.steps {
                    now += 5
                    last = Self.play(&run, step, at: now)
                    XCTAssertNotEqual(last, .nothing, "\(opening) \(scene.say): \(step) is taken")
                }
                if last == .sceneDone {
                    last = run.take(.advance, at: now)
                }
            }
            XCTAssertEqual(last, .finished, "\(opening)")
            XCTAssertTrue(run.accepted, "\(opening) ended on its own key")
        }
    }

    func testEscapeLeavesAtOnceFromAnyScene() {
        for opening in Opening.allCases {
            var run = run(opening)
            XCTAssertEqual(run.take(.key("escape"), at: 0), .left)
            _ = run.take(.advance, at: 0)
            XCTAssertEqual(run.take(.key("escape"), at: 1), .left)
        }
    }

    func testAWrongKeyDoesNothing() {
        var run = run(.click)
        XCTAssertEqual(run.take(.key("q"), at: 0), .nothing)
        XCTAssertEqual(run.step, 0)
    }

    func testStarCountsForASecondAfterATapAndNotLater() {
        for (wait, taken) in [(0.5, true), (3.0, false)] {
            var run = run(.lodestar)
            _ = run.take(.star(down: true), at: 0)
            _ = run.take(.star(down: false), at: 0.1)
            _ = run.take(.advance, at: 0.2)
            let answer = run.take(.key("m"), at: 0.1 + wait)
            XCTAssertEqual(answer != .nothing, taken, "\(wait) s after the tap")
        }
    }

    func testStarIsAskedForUntilItIsPressedAndAgainOnceItsSecondHasPassed() {
        var run = run(.lodestar)
        _ = run.take(.advance, at: 0)
        XCTAssertTrue(run.wantsStar, "star first, then the letter")
        _ = run.take(.star(down: true), at: 10)
        XCTAssertFalse(run.wantsStar, "now the letter")
        XCTAssertFalse(run.lapse(at: 20), "never while it is held")
        _ = run.take(.star(down: false), at: 20)
        _ = run.take(.star(down: true), at: 30)
        _ = run.take(.star(down: false), at: 30.1)
        XCTAssertFalse(run.lapse(at: 30.5))
        XCTAssertTrue(run.lapse(at: 31.1))
        XCTAssertTrue(run.wantsStar)
        XCTAssertEqual(run.take(.key("m"), at: 31.2), .nothing, "and the letter alone does nothing")
    }

    func testTheLastSceneTakesTheKeysItShows() {
        for opening in Opening.allCases where opening != .lodestar {
            var run = run(opening)
            while run.index < run.scenes.count - 1 {
                _ = run.take(.advance, at: 0)
            }
            XCTAssertEqual(run.take(.key("/", shift: true), at: 9), .nothing, "a question mark alone is not star")
            XCTAssertEqual(run.take(.key("/", star: true, shift: true), at: 9), .finished, "\(opening)")
            XCTAssertTrue(run.accepted)
            XCTAssertTrue(run.asksForKeys)
        }
    }

    func testHoldingJScrollsAndLettingGoStops() {
        var run = run(.scroll)
        XCTAssertFalse(run.move(by: 0.1), "still until J is down")
        _ = run.take(.key("j"), at: 0)
        XCTAssertEqual(run.take(.key("j", repeated: true), at: 0.1), .nothing, "a repeat changes nothing")
        XCTAssertTrue(run.move(by: 0.1))
        XCTAssertEqual(run.take(.up("j"), at: 0.2), .changed, "a tap is not enough to move on")
        XCTAssertFalse(run.move(by: 0.1))
        _ = run.take(.key("j"), at: 1)
        _ = run.move(by: 1)
        XCTAssertEqual(run.take(.up("j"), at: 2), .sceneDone)
    }

    func testAMistypedLetterIsIgnoredAndDeleteTakesOneBack() {
        var run = run(.select)
        for key in ["p", "x", "l"] {
            _ = run.take(.key(key), at: 0)
        }
        XCTAssertEqual(run.typed, "pl")
        _ = run.take(.key("delete"), at: 0)
        XCTAssertEqual(run.typed, "p")
    }

    func testTheAppsAreOnlyOfferedWhenThereAreAnyAndOnlyTakenOnReturn() {
        XCTAssertFalse(run(.lodestar).scenes.contains { $0.say.contains("these letters") })
        var run = run(.lodestar, offersApps: true)
        while run.index < run.scenes.count - 1 {
            _ = run.take(.advance, at: 0)
        }
        XCTAssertEqual(run.take(.advance, at: 0), .finished)
        XCTAssertFalse(run.accepted, "a click is not a yes")
    }

    func testTheFixSceneIsOnlyThereWithTheEditor() {
        func beats(_ editor: Bool, readsKeys: Bool = false) -> [Opening.Beat] {
            Opening.lodestar.scenes(editor: editor, readsKeys: readsKeys).compactMap(\.beat)
        }
        XCTAssertTrue(beats(true).contains(.fix))
        XCTAssertTrue(beats(true, readsKeys: true).contains(.marked))
        for beat in [Opening.Beat.mark, .fix, .marked] {
            XCTAssertFalse(beats(false).contains(beat))
            XCTAssertFalse(beats(false, readsKeys: true).contains(beat))
        }
    }

    func testHoldingStarCountsForAsLongAsItIsHeld() {
        var run = run(.lodestar)
        _ = run.take(.advance, at: 0)
        _ = run.take(.star(down: true), at: 1)
        XCTAssertEqual(run.take(.key("m"), at: 30), .sceneDone, "a slow hand holding star is still holding it")
    }

    func testADoorsOpeningIsDueOnceAndClicksIsDueEvenToThoseWhoKnewTheOldOne() {
        let used = ["hints": Date(), "scroll": Date(), "clipboard": Date(), "select": Date()]
        func due(_ used: [String: Date], shown: Set<String> = [], hasLayouts: Bool = false) -> [Opening] {
            Opening.allCases.filter { $0 != .lodestar && $0.isDue(shown: shown, used: used, hasLayouts: hasLayouts) }
        }
        XCTAssertEqual(due([:]), [.click, .scroll, .keep, .select, .layouts])
        XCTAssertEqual(due(used, hasLayouts: true), [.click], "its letters changed")
        XCTAssertEqual(due(used, shown: ["click"], hasLayouts: true), [])
    }

    func testTheOpeningNamesTheKeyTheyChose() {
        XCTAssertTrue(Opening.lodestar.scenes(trigger: .leftCommand)[0].sub.contains("left Command"))
        XCTAssertTrue(Opening.lodestar.scenes(trigger: .rightCommand)[0].sub.contains("right Command"))
        let keepLeft = Opening.lodestar.scenes(trigger: .leftCommand).first { $0.beat == .keep }
        let keepRight = Opening.lodestar.scenes(trigger: .rightCommand).first { $0.beat == .keep }
        XCTAssertTrue(keepLeft?.sub.contains("right Command") == true)
        XCTAssertTrue(keepRight?.sub.contains("left Command") == true)
        let optionsLeft = Opening.keep.scenes(trigger: .leftCommand).first { $0.beat == .options }
        let optionsRight = Opening.keep.scenes(trigger: .rightCommand).first { $0.beat == .options }
        XCTAssertTrue(optionsLeft?.sub.contains("right Command") == true)
        XCTAssertTrue(optionsRight?.sub.contains("left Command") == true)
    }

    func testCommandStepsRejectStarHeldAndStarTapped() {
        let cases: [(Opening, Opening.Beat, String, Bool)] = [
            (.lodestar, .keep, "v", true),
            (.keep, .options, "k", false),
        ]
        for (opening, beat, key, shift) in cases {
            var held = run(opening)
            while held.scene.beat != beat {
                _ = held.take(.advance, at: 0)
            }
            _ = held.take(.star(down: true), at: 1)
            XCTAssertEqual(held.take(.key(key, star: true, shift: shift, command: true), at: 1.1), .nothing,
                           "\(opening) \(beat): holding star must not satisfy Command")
            XCTAssertEqual(held.take(.key(key, shift: shift, command: true), at: 1.2), .nothing,
                           "\(opening) \(beat): starDown must not satisfy Command even when event lacks star flag")
            _ = held.take(.star(down: false), at: 1.3)
            XCTAssertEqual(held.take(.key(key, shift: shift, command: true), at: 1.4), .sceneDone,
                           "\(opening) \(beat): switching to the other Command key works right away")

            var tapped = run(opening)
            while tapped.scene.beat != beat {
                _ = tapped.take(.advance, at: 0)
            }
            _ = tapped.take(.star(down: true), at: 1)
            _ = tapped.take(.star(down: false), at: 1.05)
            XCTAssertEqual(tapped.take(.key(key, shift: shift), at: 1.2), .nothing,
                           "\(opening) \(beat): a star tap must not satisfy Command")
            XCTAssertEqual(tapped.take(.key(key, shift: shift, command: true), at: 1.3), .sceneDone,
                           "\(opening) \(beat): plain Command works right after a star tap was rejected")
        }
    }
}
