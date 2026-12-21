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

    package enum Step: Equatable {
        case star
        case holdStar
        case press(String, star: Bool = false, shift: Bool = false, command: Bool = false)
        case type(String)
        case hold(String)
    }

    package enum Cap: Equatable {
        case star
        case key(String, step: Int? = nil)
        case typed(String, step: Int)
        case word(String)
        case then
        case gap
    }

    package enum Picture: Equatable {
        case keyboard
        case windows
        case speak
        case fix
        case paste
        case hints
        case map
        case inbox
        case menu
        case search
        case page
        case jumps
        case aim
        case cards
        case options
        case bring
        case firstWord
        case lastWord
        case panel
        case layout
        case marked
    }

    package struct Scene: Equatable {
        package let say: String
        package var sub = ""
        package var caps: [Cap] = []
        package let steps: [Step]
        package let picture: Picture
        package var waits = false
    }

    package func scenes(trigger: Config.Trigger = .rightCommand, editor: Bool = true, readsKeys: Bool = false,
                        offersApps: Bool = false) -> [Scene]
    {
        switch self {
        case .lodestar: Self.lodestar(trigger: trigger, editor: editor, readsKeys: readsKeys, offersApps: offersApps)
        case .click: Self.clickScenes + [end("Start clicking")]
        case .scroll: Self.scrollScenes + [end("Start scrolling")]
        case .keep: Self.keepScenes + [end("Open Keep")]
        case .select: Self.selectScenes + [end("Start selecting")]
        case .layouts: Self.layoutScenes + [end("Open Layouts")]
        }
    }

    private func end(_ start: String) -> Scene {
        Scene(say: "Forget a key?", sub: "Star and question mark show them all.",
              caps: [.star, .key("?"), .gap, .key("⏎", step: 0), .word(start)],
              steps: [.press("return")], picture: .panel, waits: true)
    }

    private static func lodestar(trigger: Config.Trigger, editor: Bool, readsKeys: Bool, offersApps: Bool) -> [Scene] {
        let hand = trigger == .leftCommand ? "left" : "right"
        var scenes = [
            Scene(say: "This is star", sub: "It is your \(hand) Command key. Press it.", steps: [.star], picture: .keyboard),
            Scene(say: "Star, then a letter", sub: "M opens Mail and fills the screen. Hold Shift too, and N puts Notes beside it.",
                  caps: [.star, .key("m", step: 0), .gap, .star, .key("⇧", step: 1), .key("n", step: 1)],
                  steps: [.press("m", star: true), .press("n", star: true, shift: true)], picture: .windows),
            Scene(say: "Say it instead", sub: "Star, then period, and talk. Return puts your words in.",
                  caps: [.star, .key(".", step: 0), .gap, .key("⏎", step: 1)],
                  steps: [.press(".", star: true), .press("return")], picture: .speak),
        ]
        if editor, readsKeys {
            scenes.append(Scene(say: "The editor fixes what reads wrong", sub: "Star, then Tab, marks it, and Return fixes it.",
                                caps: [.star, .key("⇥"), .gap, .key("⏎", step: 0)], steps: [.press("return")], picture: .marked))
        } else if editor {
            scenes.append(Scene(say: "The editor fixes what reads wrong", sub: "Star, then Tab, marks it, and Return fixes it.",
                                caps: [.star, .key("⇥", step: 0), .gap, .key("⏎", step: 1)],
                                steps: [.press("tab", star: true), .press("return")], picture: .fix))
        }
        scenes += [
            Scene(say: "Paste what you copied", sub: "Lodestar keeps all of it. Each one has a letter.",
                  caps: [.key("⇧", step: 0), .key("⌘", step: 0), .key("v", step: 0), .gap, .key("j", step: 1)],
                  steps: [.press("v", shift: true, command: true), .press("j")], picture: .paste),
            Scene(say: "Click with a letter", sub: "Anything you can click gets one.",
                  caps: [.star, .key(";", step: 0), .gap, .key("F", step: 1)],
                  steps: [.press(";", star: true), .press("f")], picture: .hints),
            Scene(say: "Hold star to see the rest", steps: [.holdStar], picture: .map),
        ]
        if offersApps {
            scenes.append(Scene(say: "Put your apps on these letters?",
                                caps: [.key("⏎", step: 0), .word("Yes"), .gap, .key("esc"), .word("Not now")],
                                steps: [.press("return")], picture: .map, waits: true))
        }
        return scenes
    }

    private static let clickScenes = [
        Scene(say: "Every button gets a letter", sub: "Press it to click. A busy page uses two letters.",
              caps: [.key("F", step: 0)], steps: [.press("f")], picture: .inbox),
        Scene(say: "Chain click",
              sub: "Hold Shift to click and keep going. New letters go up each time.",
              caps: [.key("⇧", step: 0), .key("S", step: 0), .then, .key("D", step: 1)],
              steps: [.press("s", shift: true), .press("d")], picture: .menu),
        Scene(say: "Or type what it says", sub: "Press slash, type a word on it, then Return.",
              caps: [.key("/", step: 0), .then, .typed("table", step: 1), .then, .key("⏎", step: 2)],
              steps: [.press("/"), .type("table"), .press("return")], picture: .search),
    ]

    private static let scrollScenes = [
        Scene(say: "Hold J to scroll down", sub: "Let go and it stops. K goes back up.",
              caps: [.key("j", step: 0), .word("Down"), .key("k"), .word("Up")], steps: [.hold("j")], picture: .page),
        Scene(say: "Jump further", sub: "One press, and you are there.",
              caps: [.key("d", step: 0), .word("Half a page"), .key("g", step: 1), .then, .key("g", step: 2), .word("Top")],
              steps: [.press("d"), .press("g"), .press("g")], picture: .jumps),
        Scene(say: "Scroll a different part",
              sub: "Press slash, type a word in that part, then Return. J and K now scroll it.",
              caps: [.key("/", step: 0), .then, .typed("trains", step: 1), .then, .key("⏎", step: 2)],
              steps: [.press("/"), .type("trains"), .press("return")], picture: .aim),
    ]

    private static let keepScenes = [
        Scene(say: "Everything you copied", sub: "Each card has a letter. Press it to paste. The newest is on J.",
              caps: [.key("j", step: 0)], steps: [.press("j")], picture: .cards),
        Scene(say: "Change a card", sub: "Hold Command and press its letter. Then pick what to do with it.",
              caps: [.key("⌘", step: 0), .key("k", step: 0), .then, .key("d", step: 1)],
              steps: [.press("k", command: true), .press("d")], picture: .options),
        Scene(say: "Bring it from another window",
              sub: "Press equals and type how it starts. Return puts all of it here.",
              caps: [.key("=", step: 0), .then, .typed("hx", step: 1), .then, .key("⏎", step: 2)],
              steps: [.press("="), .type("hx"), .press("return")], picture: .bring),
    ]

    private static let layoutScenes = [
        Scene(say: "Save the windows you have", sub: "Star and quote, then Shift and a letter. W keeps these two side by side.",
              caps: [.star, .key("'", step: 0), .then, .key("⇧", step: 1), .key("w", step: 1)],
              steps: [.press("'", star: true), .press("w", shift: true)], picture: .layout),
        Scene(say: "Put them back", sub: "Windows moved? Star, quote, and W put each one back where it was.",
              caps: [.star, .key("'", step: 0), .then, .key("w", step: 1)],
              steps: [.press("'", star: true), .press("w")], picture: .layout),
    ]

    private static let selectScenes = [
        Scene(say: "Type the first word you want", sub: "Lodestar finds it on the screen. Return starts there.",
              caps: [.typed("place", step: 0), .then, .key("⏎", step: 1)],
              steps: [.type("place"), .press("return")], picture: .firstWord),
        Scene(say: "Then the last word", sub: "Everything between the two is copied.",
              caps: [.typed("station", step: 0), .then, .key("⏎", step: 1)],
              steps: [.type("station"), .press("return")], picture: .lastWord),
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
    static let depth: CGFloat = 560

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

    private var expected: Opening.Step? {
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
            if expected == .hold("j"), travelled >= Self.enough {
                return pass()
            }
            return .changed
        case let .key(key, star, shift, command, repeated):
            if key == "escape" {
                return .left
            }
            guard !repeated || key == "delete" else { return .nothing }
            return strike(key, star: star || starTapped(now), shift: shift, command: command)
        }
    }

    package static let starSeconds: TimeInterval = 1

    private func starTapped(_ now: TimeInterval) -> Bool {
        starAt.map { now - $0 < Self.starSeconds } ?? false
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
            if scene.picture == .panel, key == "/", star, shift {
                accepted = true
                asksForKeys = true
                return pass()
            }
            if key == wanted, !needsStar || star, !needsShift || shift, !needsCommand || command || star {
                if wanted == "return", scene.waits {
                    accepted = true
                }
                react(to: key)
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

    private mutating func react(to key: String) {
        guard scene.picture == .jumps else { return }
        if key == "d" {
            scrolled = Self.half
        } else if step == 2 {
            scrolled = 0
        }
    }

    package mutating func held(_ seconds: TimeInterval) -> Bool {
        guard expected == .holdStar, starDown, !mapUp, seconds >= Self.holdSeconds else { return false }
        mapUp = true
        return true
    }

    package mutating func move(by seconds: TimeInterval) -> Bool {
        guard moving != 0 else { return false }
        let before = scrolled
        scrolled = min(Self.depth, max(0, scrolled + moving * Self.pace * seconds))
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
        scrolled = 0
        mapUp = scene.picture == .map && scenes[index - 1].picture == .map
        return .changed
    }
}
