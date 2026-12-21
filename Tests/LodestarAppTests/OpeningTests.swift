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

    func testEveryLitKeyIsAStepOfItsScene() {
        for opening in Opening.allCases {
            for scene in opening.scenes(offersApps: true) {
                for cap in scene.caps {
                    switch cap {
                    case let .key(_, step?), let .typed(_, step): XCTAssertLessThan(step, scene.steps.count, scene.say)
                    default: break
                    }
                }
            }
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
        for opening in Opening.allCases where opening.door != nil {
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

    func testAHeadingNeverLeavesAWordAlone() {
        for night in [true, false] {
            let font = BarTheme.Display.say.font(night: night)
            for opening in Opening.allCases {
                for scene in opening.scenes() where scene.picture != .map && scene.picture != .keyboard {
                    let lines = Canvas.balanced(scene.say, in: 530, font: font).split(separator: "\n")
                    XCTAssertLessThanOrEqual(lines.count, 2, scene.say)
                    if lines.count == 2 {
                        XCTAssertGreaterThan(lines[1].split(separator: " ").count, 1, scene.say)
                    }
                }
            }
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
        XCTAssertFalse(run(.lodestar, editor: false).scenes.contains { $0.picture == .fix })
    }

    func testTheOpeningNamesTheKeyTheyChose() {
        XCTAssertTrue(Opening.lodestar.scenes(trigger: .leftCommand)[0].sub.contains("left Command"))
        XCTAssertTrue(Opening.lodestar.scenes(trigger: .rightCommand)[0].sub.contains("right Command"))
    }

    func testEveryPictureDrawsInBothLooks() throws {
        let out = ProcessInfo.processInfo.environment["LODESTAR_OPENINGS"].map { URL(fileURLWithPath: $0) }
        let apps = Dictionary(uniqueKeysWithValues: [("m", "Mail"), ("n", "Notes"), ("c", "Messages"), ("l", "Calendar")].map {
            ($0.0, [StarMap.App(.app($0.1), icon: NSWorkspace.shared.icon(forFile: "/System/Applications/\($0.1).app"))])
        })
        let map = StarMap(names: StarMap.names(disabled: [], editor: true))
        let offered = StarMap(names: map.names, apps: apps)
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            for opening in Opening.allCases {
                var run = run(opening, offersApps: true)
                var now: TimeInterval = 0
                for index in run.scenes.indices {
                    for step in run.scene.steps {
                        now += 5
                        if step == .holdStar {
                            try draw(run, map, offered, look, out, "\(opening.rawValue)-\(index)-before")
                            _ = run.take(.star(down: true), at: now)
                            _ = run.held(1)
                        }
                        try draw(run, map, offered, look, out, "\(opening.rawValue)-\(index)-\(run.step)")
                        if run.wantsStar {
                            var pressed = run
                            _ = pressed.take(.star(down: true), at: now)
                            try draw(pressed, map, offered, look, out, "\(opening.rawValue)-\(index)-star")
                        }
                        if run.scene.waits { break }
                        _ = Self.play(&run, step, at: now)
                    }
                    if !run.scene.waits {
                        try draw(run, map, offered, look, out, "\(opening.rawValue)-\(index)-done")
                    }
                    _ = run.take(.advance, at: now)
                }
            }
        }
    }

    func testTheEditorSceneDrawsBeforeAccessibilityIsAllowed() throws {
        let out = ProcessInfo.processInfo.environment["LODESTAR_OPENINGS"].map { URL(fileURLWithPath: $0) }
        let map = StarMap(names: StarMap.names(disabled: [], editor: true))
        let scenes = Opening.lodestar.scenes(editor: true, readsKeys: true, offersApps: false)
        let editor = try XCTUnwrap(scenes.first { $0.steps == [.press("return")] })
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            var run = OpeningRun(opening: .lodestar, scenes: [editor])
            try draw(run, map, map, look, out, "lodestar-marked-0")
            _ = Self.play(&run, .press("return"), at: 5)
            try draw(run, map, map, look, out, "lodestar-marked-done")
        }
    }

    private func draw(_ run: OpeningRun, _ map: StarMap, _ offered: StarMap, _ look: NSAppearance.Name, _ out: URL?,
                      _ name: String) throws
    {
        let scene = OpeningScene(map: map, offered: offered, editor: true)
        let host = ToneView(fill: BarTheme.groundFill)
        host.frame = scene.frame
        host.addSubview(scene)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: look)
        scene.show(run)
        GalleryHost.settle(window)
        XCTAssertFalse(scene.subviews.isEmpty, name)
        for view in scene.subviews {
            XCTAssertTrue(scene.bounds.insetBy(dx: -1, dy: -1).contains(view.frame), "\(name): \(view) is off the stage")
        }
        if let out {
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try data.write(to: out.appendingPathComponent("\(name)-\(look == .aqua ? "day" : "night").png"))
        }
        window.close()
    }
}
