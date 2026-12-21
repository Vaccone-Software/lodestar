import AppKit
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarShell
@testable import LodestarWindows
import XCTest

final class OpeningDoorFilmTests: XCTestCase {
    private typealias Player = OpeningFilmTests.Player

    private static let doors = Opening.allCases.filter { $0 != .lodestar }
    private var frameOverride: NSRect?

    override func setUp() {
        super.setUp()
        frameOverride = ActivePolicy.frameOverride
        ActivePolicy.frameOverride = NSRect(x: -20000, y: -20000, width: 1470, height: 956)
        Accessibility.reduceMotion = { false }
    }

    override func tearDown() {
        ActivePolicy.frameOverride = frameOverride
        Accessibility.reset()
        super.tearDown()
    }

    private func play(_ player: Player, _ opening: Opening, rests: TimeInterval) {
        while let run = player.stage.run, run.scene.beat != .keys {
            let beat = run.scene.beat
            player.roll(rests)
            while player.beat == beat, player.stage.run?.expected != nil {
                player.press()
            }
            player.roll(3)
            XCTAssertNotEqual(player.beat, beat, "\(opening) moves on from \(beat)")
            guard player.beat != beat else { return }
        }
    }

    func testEveryDoorIsPlayedByItsOwnKeys() {
        for opening in Self.doors {
            for trigger in [Config.Trigger.rightCommand, .leftCommand] {
                let player = Player(opening, trigger: trigger)
                play(player, opening, rests: 2)
                player.key("return")
                XCTAssertEqual(player.outcome, .finished(accepted: true), "\(opening)")
                XCTAssertFalse(player.stage.askedForKeys)
                XCTAssertFalse(player.stage.window.isVisible)
                XCTAssertNil(player.stage.overlay)
            }
        }
    }

    func testAKeyPressedWhileTheWindowsArriveIsKept() {
        let player = Player(.click)
        player.roll(0.1)
        player.key("f")
        player.roll(4)
        XCTAssertEqual(player.beat, .chain)
    }

    func testAKeyLetGoWhileThePageArrivesDoesNotScrollOnItsOwn() {
        let player = Player(.scroll)
        player.roll(0.1)
        player.key("j")
        player.roll(3)
        XCTAssertEqual(player.beat, .glide)
        XCTAssertEqual(player.stage.run?.scrolled, 0)
    }

    func testClicksPlayEveryDoorToItsEnd() {
        for opening in Self.doors {
            let player = Player(opening)
            for _ in 0 ..< 40 where player.outcome == nil {
                player.stage.take(.advance)
                player.roll(1.5)
            }
            XCTAssertEqual(player.outcome, .finished(accepted: false), "\(opening)")
        }
    }

    func testStarQuestionMarkAsksForTheKeys() {
        let player = Player(.scroll)
        while player.beat != .keys {
            player.stage.take(.advance)
            player.roll(3)
        }
        player.star { player.key("/", star: true, shift: true) }
        XCTAssertEqual(player.outcome, .finished(accepted: true))
        XCTAssertTrue(player.stage.askedForKeys)
    }

    func testEscapeEndsEveryDoorAtOnceFromAnyStep() {
        for opening in Self.doors {
            for steps in opening.scenes().indices {
                let player = Player(opening)
                for _ in 0 ..< steps {
                    player.roll(1.5)
                    player.stage.take(.advance)
                    player.roll(2.5)
                }
                player.stage.take(.key("escape"))
                XCTAssertEqual(player.outcome, .left, "\(opening) \(steps)")
                XCTAssertNil(player.film)
            }
        }
    }

    func testReducedMotionPlaysEveryDoor() {
        Accessibility.reduceMotion = { true }
        for opening in Self.doors {
            let player = Player(opening)
            play(player, opening, rests: 2)
            player.key("return")
            XCTAssertEqual(player.outcome, .finished(accepted: true), "\(opening)")
        }
    }

    func testTheLastPictureNamesEveryKeyOnTheDoorsList() throws {
        let names = ["⇧": "shift", "⌃": "control", "⌘": "command", "⌥": "option", "⌫": "delete", "⏎": "return", "⇥": "tab", "$": "4"]
        let film = OpeningFilm(map: StarMap(names: [:]), offered: StarMap(names: [:]), editor: true)
        for opening in Self.doors {
            let list = try XCTUnwrap(opening.door)
            let door = try XCTUnwrap(FilmDoor.make(opening, film: film))
            XCTAssertEqual(door.name, list.name)
            for part in list.parts {
                let keys: [String] = switch part {
                case let .row(tokens, _, _): tokens.compactMap { if case let .key(key) = $0 { key } else { nil } }
                case let .pair(first, _, second, _): [first, second]
                case .heading, .step: []
                }
                for key in keys {
                    XCTAssertNotNil(door.labels[names[key] ?? key], "\(opening): \(key) is on the list")
                }
            }
        }
    }

    func testAWindowFollowsTheLookWhenItChanges() throws {
        func ground(from: NSAppearance.Name, to: NSAppearance.Name) throws -> NSColor {
            let player = Player(.select)
            player.stage.window.appearance = NSAppearance(named: from)
            player.roll(2)
            player.stage.window.appearance = NSAppearance(named: to)
            defer { player.stage.take(.key("escape")) }
            let picture = try XCTUnwrap(NSBitmapImageRep(data: OpeningFilmTests.picture(player)))
            return try XCTUnwrap(picture.colorAt(x: 1150, y: 380)?.usingColorSpace(.sRGB))
        }
        let day = try ground(from: .aqua, to: .aqua), night = try ground(from: .darkAqua, to: .darkAqua)
        XCTAssertNotEqual(day, night)
        XCTAssertEqual(try ground(from: .darkAqua, to: .aqua), day)
        XCTAssertEqual(try ground(from: .aqua, to: .darkAqua), night)
    }

    func testTheStageFollowsTheDisplayItIsOn() {
        let player = Player(.scroll)
        player.roll(2)
        let other = NSRect(x: -30000, y: -20000, width: 1100, height: 700)
        ActivePolicy.frameOverride = other
        player.stage.displaysChanged()
        XCTAssertEqual(player.stage.window.frame, other)
        XCTAssertEqual(player.film?.frame.size, other.size)
        XCTAssertEqual(player.beat, .glide, "it goes on from where it was")
        player.press()
        player.roll(3)
        XCTAssertEqual(player.beat, .jump)
        player.stage.take(.key("escape"))
    }

    func testLeavingForTheDoorFadesAndThenIsGone() {
        let player = Player(.click)
        player.roll(2)
        let film = OpeningFilm(.click, map: StarMap(names: [:]), offered: StarMap(names: [:]), editor: true)
        let flight = OpeningFlight(film, from: player.stage.window)
        XCTAssertTrue(flight.panel.isVisible)
        flight.fade(film)
        for _ in 0 ..< 20 {
            flight.advance(by: 1.0 / 60)
        }
        XCTAssertTrue(flight.panel.isVisible)
        for _ in 0 ..< 20 {
            flight.advance(by: 1.0 / 60)
        }
        XCTAssertFalse(flight.panel.isVisible)
        player.stage.take(.key("escape"))
    }

    func testEveryStepOfEveryDoorDrawsInBothLooks() throws {
        let out = ProcessInfo.processInfo.environment["LODESTAR_OPENINGS"].map { URL(fileURLWithPath: $0) }
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            for opening in Self.doors {
                let player = Player(opening)
                player.stage.window.appearance = NSAppearance(named: look)
                func keep(_ part: String) throws {
                    let image = try OpeningFilmTests.picture(player)
                    XCTAssertGreaterThan(image.count, 20000, "\(opening) \(part) is not blank")
                    try out.map { try image.write(to: $0.appendingPathComponent("\(opening.rawValue)-\(look == .aqua ? "day" : "night")-\(part).png")) }
                }
                for index in opening.scenes().indices {
                    let beat = try XCTUnwrap(player.beat)
                    player.roll(2)
                    try keep("\(index)-\(beat)")
                    guard beat != .keys else { break }
                    while player.beat == beat, player.stage.run?.expected != nil {
                        player.press()
                    }
                    player.roll(0.25)
                    try keep("\(index)-\(beat)-a")
                    player.roll(0.6)
                    try keep("\(index)-\(beat)-b")
                    player.roll(1)
                }
                player.stage.take(.key("escape"))
            }
        }
    }
}
