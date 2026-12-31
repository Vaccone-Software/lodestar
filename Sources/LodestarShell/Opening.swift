import Foundation
import LodestarConfig

package enum Opening: String, CaseIterable, Sendable {
    case lodestar
    case click
    case scroll
    case keep
    case select
    case layouts

    package var door: DoorKeys? {
        switch self {
        case .lodestar: nil
        case .click: .click
        case .scroll: .scroll
        case .keep: .keep
        case .select: .select
        case .layouts: .layouts
        }
    }

    package var name: String {
        door?.name ?? "Lodestar"
    }

    private var verb: String? {
        switch self {
        case .scroll: "scroll"
        case .keep: "clipboard"
        case .select: "select"
        case .click, .layouts, .lodestar: nil
        }
    }

    package func isDue(shown: Set<String>, used: [String: Date], hasLayouts: Bool) -> Bool {
        guard !shown.contains(rawValue) else { return false }
        guard self != .layouts else { return !hasLayouts }
        return verb.flatMap { used[$0] } == nil
    }

    package enum Step: Equatable {
        case star
        case holdStar
        case press(String, star: Bool = false, shift: Bool = false, command: Bool = false)
        case type(String)
        case hold(String)
    }

    package enum Beat: Equatable, Sendable {
        case star
        case letter
        case beside
        case speak
        case land
        case mark
        case fix
        case marked
        case keep
        case paste
        case click
        case send
        case hold
        case apps
        case end
        case letters
        case chain
        case choose
        case search
        case spell
        case reach
        case glide
        case jump
        case top
        case newest
        case options
        case discard
        case seek
        case hunt
        case bring
        case first
        case from
        case last
        case through
        case layouts
        case save
        case moved
        case restore
        case keys
    }

    package struct Scene: Equatable {
        package let say: String
        package var sub = ""
        package let steps: [Step]
        package let beat: Beat
        package var waits = false
    }

    package func scenes(trigger: Config.Trigger = .rightCommand, editor: Bool = true, readsKeys: Bool = false,
                        offersApps: Bool = false) -> [Scene]
    {
        switch self {
        case .lodestar: Self.lodestar(trigger: trigger, editor: editor, readsKeys: readsKeys, offersApps: offersApps)
        case .click: Self.clickScenes + [Self.keys("Start clicking")]
        case .scroll: Self.scrollScenes + [Self.keys("Start scrolling")]
        case .keep: Self.keepScenes(trigger: trigger) + [Self.keys("Open Keep")]
        case .select: Self.selectScenes + [Self.keys("Start selecting")]
        case .layouts: Self.layoutScenes + [Self.keys("Open Layouts")]
        }
    }

    private static func keys(_ start: String) -> Scene {
        Scene(say: "Forgot a key? Star, then question mark.", sub: start, steps: [.press("return")], beat: .keys, waits: true)
    }

    private static func act(_ beat: Beat, _ say: String, _ steps: Step...) -> Scene {
        Scene(say: say, steps: steps, beat: beat)
    }

    private static func lodestar(trigger: Config.Trigger, editor: Bool, readsKeys: Bool, offersApps: Bool) -> [Scene] {
        let hand = trigger == .leftCommand ? "left" : "right"
        let other = trigger == .leftCommand ? "right" : "left"
        func film(_ beat: Beat, _ say: String, sub: String = "", _ step: Step, waits: Bool = false) -> Scene {
            Scene(say: say, sub: sub, steps: [step], beat: beat, waits: waits)
        }
        var scenes = [
            film(.star, "This is star.", sub: "It’s your \(hand) Command key. Press it.", .star),
            film(.letter, "Star, then M for Mail.", .press("m", star: true)),
            film(.beside, "Star, Shift, N puts Notes beside it.", .press("n", star: true, shift: true)),
            film(.speak, "Star, then period, and just talk.", .press(".", star: true)),
            film(.land, "Return puts it in your mail.", .press("return")),
        ]
        if editor, readsKeys {
            scenes.append(film(.marked, "Star, Tab finds a wrong word. Return fixes it.", .press("return")))
        } else if editor {
            scenes += [
                film(.mark, "One word is wrong. Star, then Tab.", .press("tab", star: true)),
                film(.fix, "Return fixes it.", .press("return")),
            ]
        }
        scenes += [
            film(.keep, "Shift, Command, V finds what you copied.", sub: "Use your \(other) Command key.", .press("v", shift: true, command: true)),
            film(.paste, "J is the newest. Press it.", .press("j")),
            film(.click, "Click without the mouse. Star, semicolon.", .press(";", star: true)),
            film(.send, "F is on Send. Press it.", .press("f")),
            film(.hold, "Forgot a key? Hold star.", .holdStar),
            offersApps ? film(.apps, "Put your apps on these letters?", .press("return"), waits: true)
                : film(.end, "Hold star any time to see this.", .press("return"), waits: true),
        ]
        return scenes
    }

    private static let clickScenes = [
        act(.letters, "Every button gets a letter. Press F.", .press("f")),
        act(.chain, "Hold Shift to keep clicking. Shift, S.", .press("s", shift: true)),
        act(.choose, "New letters went up. Press D.", .press("d")),
        act(.search, "Or type what it says. Press slash.", .press("/")),
        act(.spell, "Type photos.", .type("photos")),
        act(.reach, "Return clicks it.", .press("return")),
    ]

    private static let scrollScenes = [
        act(.glide, "Hold J to scroll down.", .hold("j")),
        act(.jump, "D jumps half a page.", .press("d")),
        act(.top, "G twice goes back to the top.", .press("g"), .press("g")),
        act(.search, "To scroll another part, press slash.", .press("/")),
        act(.spell, "Type a word in it. Type trains.", .type("trains")),
        act(.reach, "Return moves you there.", .press("return")),
    ]

    private static func keepScenes(trigger: Config.Trigger) -> [Scene] {
        let other = trigger == .leftCommand ? "right" : "left"
        return [
            act(.newest, "Everything you copied. J is the newest.", .press("j")),
            Scene(say: "To change a card, hold Command. Press K.", sub: "Use your \(other) Command key.",
                  steps: [.press("k", command: true)], beat: .options),
            act(.discard, "D deletes it.", .press("d")),
            act(.seek, "Need a word from another window? Equals.", .press("=")),
            act(.hunt, "Type how it starts. H, then X.", .type("hx")),
            act(.bring, "Return brings all of it here.", .press("return")),
        ]
    }

    private static let selectScenes = [
        act(.first, "Type the first word you want. Type place.", .type("place")),
        act(.from, "Return starts there.", .press("return")),
        act(.last, "Now the last word. Type station.", .type("station")),
        act(.through, "Return copies everything between.", .press("return")),
    ]

    private static let layoutScenes = [
        act(.layouts, "Save these two windows. Star, then quote.", .press("'", star: true)),
        act(.save, "Shift and W saves them on W.", .press("w", shift: true)),
        act(.moved, "Windows moved? Star, then quote.", .press("'", star: true)),
        act(.restore, "W puts them back.", .press("w")),
    ]
}

package struct OpeningRun: Equatable {
    package enum Input: Equatable {
        case star(down: Bool)
        case key(String, star: Bool = false, shift: Bool = false, command: Bool = false, repeated: Bool = false)
        case up(String)
        case advance
    }

    package enum Answer: Equatable {
        case nothing
        case changed
        case sceneDone
        case finished
        case left
    }

    package static let holdSeconds: TimeInterval = 0.45
    static let pace: CGFloat = 420
    static let enough: CGFloat = 160
    static let half: CGFloat = 250
    static let depth: CGFloat = 900

    package let opening: Opening
    package let scenes: [Opening.Scene]
    package private(set) var index = 0
    package private(set) var step = 0
    package private(set) var typed = ""
    package private(set) var starDown = false
    package private(set) var mapUp = false
    package private(set) var scrolled: CGFloat = 0
    package private(set) var moving: CGFloat = 0
    package private(set) var accepted = false
    package private(set) var asksForKeys = false
    package private(set) var starReady = false
    private var starAt: TimeInterval?
    private var travelled: CGFloat = 0

    package init(opening: Opening, scenes: [Opening.Scene]) {
        self.opening = opening
        self.scenes = scenes
    }

    package var scene: Opening.Scene {
        scenes[index]
    }

    package var done: Bool {
        step >= scene.steps.count
    }

    package var expected: Opening.Step? {
        done ? nil : scene.steps[step]
    }

    package mutating func take(_ input: Input, at now: TimeInterval) -> Answer {
        switch input {
        case .advance:
            return next()
        case let .star(down):
            guard down != starDown else { return .nothing }
            starDown = down
            if down {
                starAt = now
                starReady = true
            }
            if expected == .star {
                return down ? .changed : pass()
            }
            if expected == .holdStar, !down, mapUp {
                return pass()
            }
            return .changed
        case let .up(key):
            guard moving != 0, key == "j" || key == "k" else { return .nothing }
            moving = 0
            if expected == .hold("j"), hasTravelled {
                return pass()
            }
            return .changed
        case let .key(key, star, shift, command, repeated):
            if key == "escape" {
                return .left
            }
            guard !repeated || key == "delete" else { return .nothing }
            let hasStar = star || starDown || starTapped(now)
            starAt = nil
            starReady = starDown
            return strike(key, star: hasStar, shift: shift, command: command)
        }
    }

    package static let starSeconds: TimeInterval = 1

    private func starTapped(_ now: TimeInterval) -> Bool {
        starAt.map { now - $0 < Self.starSeconds } ?? false
    }

    package var hasTravelled: Bool {
        travelled >= Self.enough
    }

    package var wantsStar: Bool {
        guard case let .press(_, star, _, _) = expected else { return false }
        return star && !starReady
    }

    package mutating func lapse(at now: TimeInterval) -> Bool {
        guard starReady, !starDown, !starTapped(now) else { return false }
        starReady = false
        return true
    }

    private mutating func strike(_ key: String, star: Bool, shift: Bool, command: Bool) -> Answer {
        switch expected {
        case let .press(wanted, needsStar, needsShift, needsCommand):
            if scene.beat == .keys, key == "/", star, shift {
                accepted = true
                asksForKeys = true
                return pass()
            }
            if key == wanted, !needsStar || star, !needsShift || shift, !needsCommand || (command && !star) {
                if wanted == "return", scene.waits {
                    accepted = true
                }
                react()
                return pass()
            }
        case let .type(word):
            if key == "delete" {
                typed = String(typed.dropLast())
                return .changed
            }
            let wanted = word[word.index(word.startIndex, offsetBy: typed.count)...].first.map(String.init)
            if key == wanted {
                typed += key
                return typed == word ? pass() : .changed
            }
        case .hold:
            if key == "j" || key == "k" {
                moving = key == "j" ? 1 : -1
                return .changed
            }
        case .star, .holdStar:
            break
        case nil:
            if key == "return" || key == "space" || key == "right" {
                return next()
            }
        }
        return .nothing
    }

    private mutating func react() {
        switch scene.beat {
        case .jump: scrolled = min(Self.depth, scrolled + Self.half)
        case .top where step == scene.steps.count - 1: scrolled = 0
        default: break
        }
    }

    package mutating func demonstrate() -> Answer {
        guard !scene.waits, !done else { return next() }
        if scene.steps.contains(.holdStar) {
            mapUp = true
        }
        if scene.beat == .glide {
            scrolled = Self.half
        }
        step = scene.steps.count - 1
        react()
        step += 1
        return .sceneDone
    }

    package mutating func held(_ seconds: TimeInterval) -> Bool {
        guard expected == .holdStar, starDown, !mapUp, seconds >= Self.holdSeconds else { return false }
        mapUp = true
        return true
    }

    package mutating func move(by seconds: TimeInterval) -> Bool {
        guard moving != 0 else { return false }
        let before = scrolled
        scrolled = min(Self.depth - Self.half, max(0, scrolled + moving * Self.pace * seconds))
        travelled += abs(scrolled - before)
        return scrolled != before
    }

    private mutating func pass() -> Answer {
        step += 1
        guard done else { return .changed }
        return scene.waits ? next() : .sceneDone
    }

    private mutating func next() -> Answer {
        guard index + 1 < scenes.count else { return .finished }
        index += 1
        step = 0
        starReady = starDown
        typed = ""
        moving = 0
        travelled = 0
        mapUp = false
        return .changed
    }
}
