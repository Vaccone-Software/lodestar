import AppKit
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarShell
@testable import LodestarWindows
import XCTest

final class OpeningFilmTests: XCTestCase {
    private static let screen = NSRect(x: -20000, y: -20000, width: 1470, height: 956)
    private var frameOverride: NSRect?

    override func setUp() {
        super.setUp()
        frameOverride = ActivePolicy.frameOverride
        ActivePolicy.frameOverride = Self.screen
        Accessibility.reduceMotion = { false }
    }

    override func tearDown() {
        ActivePolicy.frameOverride = frameOverride
        Accessibility.reset()
        super.tearDown()
    }

    final class Player {
        private final class Box {
            var now = Date()
        }

        private let time: Box
        let stage: OpeningStage
        private(set) var outcome: OpeningStage.Outcome?
        var onStep: (() -> Void)?

        init(_ opening: Opening = .lodestar, trigger: Config.Trigger = .rightCommand, editor: Bool = true, readsKeys: Bool = false, offers: Bool = false,
             landing: StarLanding? = StarLanding(frame: NSRect(x: -18900, y: -19070, width: 30, height: 24), onDark: true))
        {
            let box = Box()
            time = box
            stage = OpeningStage(clock: Clock(now: { box.now }, after: { _, _ in }))
            stage.landing = { landing }
            func icon(_ name: String) -> NSImage {
                NSWorkspace.shared.icon(forFile: "/System/Applications/\(name).app")
            }
            let map = StarMap(names: StarMap.names(disabled: [], editor: editor), trigger: trigger)
            let apps = Dictionary(uniqueKeysWithValues: [("m", "Mail"), ("n", "Notes"), ("c", "Calendar"), ("r", "Reminders")].map {
                ($0.0, [StarMap.App(.app($0.1), icon: icon($0.1))])
            })
            stage.show(opening, map: map, offered: offers ? StarMap(names: map.names, apps: apps, trigger: trigger) : nil, editor: editor,
                       readsKeys: readsKeys, icon: icon) { [weak self] in self?.outcome = $0 }
        }

        var film: OpeningFilm? {
            stage.playing
        }

        var beat: Opening.Beat? {
            stage.run?.scene.beat
        }

        func roll(_ seconds: TimeInterval) {
            var left = seconds
            while left > 0 {
                let step = min(left, 1.0 / 60)
                time.now.addTimeInterval(step)
                stage.roll(by: step)
                left -= step
            }
            onStep?()
        }

        func star(_ held: TimeInterval = 0.1, _ during: () -> Void = {}) {
            stage.take(.star(down: true))
            roll(held)
            during()
            stage.take(.star(down: false))
        }

        func key(_ name: String, star: Bool = false, shift: Bool = false, command: Bool = false) {
            stage.take(.key(name, star: star, shift: shift, command: command))
            stage.take(.up(name))
        }

        func press() {
            guard let step = stage.run?.scene.steps.first else { return }
            switch step {
            case .star: star()
            case .holdStar: star(1)
            case let .press(name, withStar, shift, command):
                guard withStar else {
                    key(name, shift: shift, command: command)
                    return
                }
                star { key(name, star: true, shift: shift) }
            case let .type(word): word.forEach { key(String($0)) }
            case let .hold(name):
                stage.take(.key(name))
                roll(1)
                stage.take(.up(name))
            }
        }
    }

    private static let every: [Opening.Beat] = [.star, .letter, .beside, .speak, .land, .mark, .fix, .keep, .paste, .click, .send, .hold]

    func testTheOpeningIsPlayedByItsOwnKeysFromStartToFinish() {
        for (offers, last) in [(false, Opening.Beat.end), (true, .apps)] {
            for trigger in [Config.Trigger.rightCommand, .leftCommand] {
                let player = Player(trigger: trigger, offers: offers)
                for beat in Self.every + [last] {
                    XCTAssertEqual(player.beat, beat)
                    player.roll(2)
                    player.press()
                    player.roll(beat == .speak ? 4 : 2)
                }
                XCTAssertEqual(player.film?.isClosing, true, "the star is on its way to the menu bar")
                XCTAssertNil(player.outcome)
                player.roll(6)
                XCTAssertEqual(player.outcome, .finished(accepted: true))
                XCTAssertFalse(player.stage.isUp)
            }
        }
    }

    func testAClickPlaysEachStepAndIsNeverAYesToTheApps() {
        let player = Player(offers: true)
        for beat in Self.every + [.apps] {
            XCTAssertEqual(player.beat, beat)
            player.roll(2)
            player.stage.take(.advance)
            player.stage.take(.advance)
            player.roll(4)
        }
        player.roll(8)
        XCTAssertEqual(player.outcome, .finished(accepted: false))
    }

    func testAFastHandIsNeverLeftBehind() {
        let player = Player()
        player.star()
        player.star { player.key("m", star: true) }
        player.star { player.key("n", star: true, shift: true) }
        player.roll(8)
        XCTAssertEqual(player.beat, .speak, "keys pressed while the film is moving are kept")
    }

    func testItStandsTheRightWayUp() throws {
        let player = Player()
        player.roll(2)
        let film = try XCTUnwrap(player.film)
        XCTAssertEqual(film.layer?.isGeometryFlipped, true, "AppKit decides this from the view, whatever the layer was told")
        XCTAssertTrue(film.skips(NSPoint(x: 1400, y: 40)), "Skip is at the bottom right")
        XCTAssertFalse(film.skips(NSPoint(x: 1400, y: 900)))
    }

    func testAWrongKeyMovesNothingOn() {
        let player = Player()
        player.star()
        player.roll(3)
        player.key("q")
        player.key("m")
        player.roll(3)
        XCTAssertEqual(player.beat, .letter, "a letter without star does nothing")
        player.star { player.key("n", star: true) }
        player.roll(3)
        XCTAssertEqual(player.beat, .letter)
    }

    func testAQuickTapIsNotAHold() {
        let player = Player()
        while player.beat != .hold {
            player.stage.take(.advance)
            player.roll(4)
        }
        player.star(0.1)
        player.roll(2)
        XCTAssertEqual(player.beat, .hold)
        player.star(1)
        player.roll(2)
        XCTAssertEqual(player.beat, .end)
    }

    func testEscapeEndsItAtOnceAndNothingIsLeftRunning() {
        for beats in 0 ..< Self.every.count {
            let player = Player()
            for _ in 0 ..< beats {
                player.stage.take(.advance)
                player.roll(4)
            }
            weak var film = player.film
            autoreleasepool { player.stage.take(.key("escape")) }
            XCTAssertEqual(player.outcome, .left)
            XCTAssertNil(player.film)
            XCTAssertFalse(player.stage.window.isVisible)
            _ = film
        }
    }

    func testAnyKeyEndsTheFlightAndKeepsTheAnswer() {
        let player = Player(offers: true)
        while player.beat != .apps {
            player.stage.take(.advance)
            player.roll(4)
        }
        player.key("return")
        player.roll(0.5)
        XCTAssertNil(player.outcome)
        player.key("escape")
        XCTAssertEqual(player.outcome, .finished(accepted: true), "yes was already said")
    }

    func testTheStageIsSolidAndOnlyTheLastFlightIsClear() throws {
        let player = Player()
        while player.beat != .end {
            XCTAssertNil(player.stage.overlay)
            player.stage.take(.advance)
            player.roll(4)
        }
        XCTAssertTrue(player.stage.window.isOpaque)
        player.key("return")
        player.roll(1.8)
        let overlay = try XCTUnwrap(player.stage.overlay)
        let film = try XCTUnwrap(player.film)
        XCTAssertEqual(overlay.frame.size, player.stage.window.frame.size)
        XCTAssertTrue(overlay.ignoresMouseEvents)
        XCTAssertFalse(overlay.canBecomeKey, "the stage keeps the keys, so any key still ends the flight")
        XCTAssertTrue(film.window === overlay)
        XCTAssertFalse(Screens.all.contains { $0.frame.intersects(player.stage.window.frame) }, "nothing solid is left over the desktop")
        player.roll(1)
        let sign = try XCTUnwrap(film.superview?.subviews.compactMap { $0 as? ObjectSurface }.first)
        XCTAssertTrue(film.bounds.contains(sign.frame))
        player.key("space")
        XCTAssertEqual(player.outcome, .finished(accepted: true))
        XCTAssertFalse(overlay.isVisible)
        XCTAssertNil(player.stage.overlay)
    }

    func testItEndsWithNowhereToLand() {
        for landing in [nil, StarLanding(frame: NSRect(x: 9000, y: 0, width: 20, height: 20), onDark: false)] {
            let player = Player(landing: landing)
            while player.beat != .end {
                player.stage.take(.advance)
                player.roll(4)
            }
            player.key("return")
            player.roll(4)
            XCTAssertEqual(player.outcome, .finished(accepted: true))
        }
    }

    func testReducedMotionPutsEverythingInPlaceAtOnce() throws {
        Accessibility.reduceMotion = { true }
        let player = Player()
        for beat in Self.every {
            XCTAssertEqual(player.beat, beat)
            player.roll(1.0 / 60)
            let before = try Self.picture(player)
            player.roll(1)
            if beat != .mark {
                XCTAssertEqual(before, try Self.picture(player), "\(beat): nothing moves while it waits")
            }
            player.stage.take(.advance)
            player.roll(4)
        }
        XCTAssertEqual(player.beat, .end)
    }

    func testBeforeAccessibilityTheEditorIsShownWithoutStarTab() {
        let player = Player(readsKeys: true)
        while player.beat != .marked {
            XCTAssertNotEqual(player.beat, .mark)
            player.stage.take(.advance)
            player.roll(4)
        }
        player.roll(2)
        player.key("return")
        player.roll(2)
        XCTAssertEqual(player.beat, .keep)
    }

    func testEveryLineSaysTheSameThingAloud() {
        for scene in Opening.allCases.flatMap({ $0.scenes(offersApps: true) }) {
            XCTAssertNil((scene.say + scene.sub).range(of: "[–—;]", options: .regularExpression), "plain sentences: \(scene.say)")
        }
    }

    func testEveryStepDrawsInBothLooksAndFromEitherHand() throws {
        let out = ProcessInfo.processInfo.environment["LODESTAR_OPENINGS"].map { URL(fileURLWithPath: $0) }
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            for trigger in [Config.Trigger.rightCommand, .leftCommand] {
                let player = Player(trigger: trigger, offers: true)
                player.stage.window.appearance = NSAppearance(named: look)
                let name = "\(trigger == .rightCommand ? "film" : "left")-\(look == .aqua ? "day" : "night")"
                func keep(_ part: String) throws {
                    let image = try Self.picture(player)
                    XCTAssertGreaterThan(image.count, 20000, "\(name) \(part) is not blank")
                    try out.map { try image.write(to: $0.appendingPathComponent("\(name)-\(part).png")) }
                }
                for (index, beat) in (Self.every + [.apps]).enumerated() {
                    let place = String(format: "%02d", index)
                    player.roll(2.5)
                    try keep("\(place)-\(beat)")
                    player.press()
                    if out != nil {
                        player.roll(0.2)
                        try keep("\(place)-\(beat)-a")
                        player.roll(0.35)
                        try keep("\(place)-\(beat)-b")
                    }
                    player.roll(beat == .speak ? 2.6 : 0.4)
                    if beat != .apps {
                        try keep("\(place)-\(beat)-c")
                        player.roll(2)
                    }
                }
                if out != nil {
                    for step in 0 ..< 6 {
                        player.roll(0.35)
                        try keep("20-close-\(step)")
                    }
                }
                player.stage.take(.key("escape"))
            }
        }
    }

    static func picture(_ player: Player) throws -> Data {
        let film = try XCTUnwrap(player.film)
        let size = film.bounds.size
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                                 bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)?.cgContext)
        func display(_ layer: CALayer) {
            layer.displayIfNeeded()
            layer.sublayers?.forEach(display)
        }
        let layer = try XCTUnwrap(film.layer)
        display(layer)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        layer.render(in: context)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}
