import AppKit
import LodestarConfig
import LodestarCore
import LodestarWindows

package final class OpeningStage {
    package enum Outcome: Equatable {
        case finished(accepted: Bool)
        case left
    }

    package static let rest: TimeInterval = 0.9
    private static let beat: TimeInterval = 1 / 60

    private let clock: Clock
    private let panel: OpeningPanel
    private let ground = ToneView(fill: BarTheme.groundFill)
    private var flight: OpeningFlight?
    private var scene: OpeningScene?
    private var film: OpeningFilm?
    private var waiting: [OpeningRun.Input] = []
    private var link: CADisplayLink?
    private var linkedAt: TimeInterval?
    package var landing: () -> StarLanding? = { nil }
    private var ended: ((Outcome) -> Void)?
    private var pending: DispatchWorkItem?
    private var timer: Timer?
    private var starSince: TimeInterval?
    package private(set) var run: OpeningRun?
    package private(set) var askedForKeys = false

    package init(clock: Clock = .live) {
        self.clock = clock
        panel = OpeningPanel()
        panel.contentView = ground
        panel.onInput = { [weak self] in self?.take($0) }
        panel.trigger = { [weak self] in self?.trigger ?? .rightCommand }
    }

    private var trigger = Config.Trigger.rightCommand

    package var isUp: Bool {
        run != nil
    }

    package func show(_ opening: Opening, map: StarMap, offered: StarMap? = nil, editor: Bool = true, readsKeys: Bool = false,
                      icon: (String) -> NSImage? = { _ in nil }, ended: @escaping (Outcome) -> Void)
    {
        guard run == nil else { return }
        trigger = map.trigger
        let scenes = opening.scenes(trigger: map.trigger, editor: editor, readsKeys: readsKeys, offersApps: offered != nil)
        run = OpeningRun(opening: opening, scenes: scenes)
        self.ended = ended
        askedForKeys = false
        let screen = ActivePolicy.presentationScreen
        panel.setFrame(screen.frame, display: false)
        if opening == .lodestar {
            roll(OpeningFilm(map: map, offered: offered ?? map, editor: editor, icon: icon), on: screen)
        } else {
            let scene = OpeningScene()
            place(scene, in: screen.frame.size)
            panel.contentView = ground
            panel.skips = Self.skipsInCorner(of: panel)
            self.scene?.removeFromSuperview()
            ground.addSubview(scene)
            self.scene = scene
            refresh()
        }
        if readsKeys {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    private static func skipsInCorner(of panel: NSPanel) -> (NSPoint) -> Bool {
        { [weak panel] point in
            guard let size = panel?.frame.size else { return false }
            return NSRect(x: size.width - OpeningPanel.skip.width, y: size.height - OpeningPanel.skip.height,
                          width: OpeningPanel.skip.width, height: OpeningPanel.skip.height).contains(point)
        }
    }

    private func roll(_ film: OpeningFilm, on screen: Screens.Screen) {
        panel.contentView = film
        film.frame = NSRect(origin: .zero, size: screen.frame.size)
        let bar = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        film.fill(in: NSRect(x: 0, y: bar, width: screen.frame.width, height: screen.frame.height - bar))
        panel.skips = { [weak film] in film?.skips($0) ?? false }
        film.parting = { [weak self, weak film] in self?.part($0, with: film) }
        self.film = film
        waiting = []
        film.enter(run!)
        guard !TestRun.active else { return }
        linkedAt = nil
        link = film.displayLink(target: self, selector: #selector(frame(_:)))
        link?.add(to: .main, forMode: .common)
    }

    private func part(_ parting: OpeningFilm.Parting, with film: OpeningFilm?) {
        guard let film, film === self.film else { return }
        switch parting {
        case .lifts:
            panel.contentView = ToneView(fill: BarTheme.stageFill)
            let flight = OpeningFlight(film, from: panel)
            film.hang = { [weak flight] in flight?.hang($0) }
            self.flight = flight
        case .uncovers:
            let everywhere = Screens.all.reduce(panel.frame) { $0.union($1.frame) }
            panel.setFrameOrigin(NSPoint(x: everywhere.minX - panel.frame.width * 2, y: panel.frame.minY))
        }
    }

    @objc private func frame(_ link: CADisplayLink) {
        let last = linkedAt ?? link.timestamp
        linkedAt = link.timestamp
        roll(by: link.timestamp - last)
    }

    package func roll(by seconds: TimeInterval) {
        film?.advance(by: seconds)
        guard film != nil, run != nil else { return }
        let now = clock.now().timeIntervalSinceReferenceDate
        let held = run!.held(starSince.map { now - $0 } ?? 0)
        if run!.lapse(at: now) || held {
            refresh()
        }
    }

    private func take(_ input: OpeningRun.Input, on film: OpeningFilm) {
        let accepted = run?.accepted ?? false
        if film.isClosing {
            switch input {
            case .key(_, _, _, _, false), .advance: end(.finished(accepted: accepted))
            default: break
            }
            return
        }
        var answer: OpeningRun.Answer
        let now = clock.now().timeIntervalSinceReferenceDate
        switch input {
        case let .star(down):
            starSince = down ? now : nil
            film.star(down: down)
            answer = run!.take(input, at: now)
        case .up:
            if case let .up(name) = input {
                film.lift(name)
            }
            answer = .nothing
        case let .key(name, star, shift, command, repeated):
            guard name != "escape" else {
                end(.left)
                return
            }
            guard !repeated else { return }
            film.strike(name, shift: shift, command: command)
            if film.isBusy {
                if waiting.count < Self.mostWaiting {
                    waiting.append(.key(name, star: star || run!.starReady, shift: shift, command: command))
                }
                return
            }
            answer = run!.take(input, at: now)
        case .advance:
            guard !film.isBusy else { return }
            film.act(run!.scene.waits ? [] : run!.scene.steps)
            answer = run!.demonstrate()
        }
        settle(answer, on: film)
    }

    private static let mostWaiting = 2

    private func settle(_ answer: OpeningRun.Answer, on film: OpeningFilm) {
        switch answer {
        case .nothing: break
        case .changed: refresh()
        case .sceneDone:
            refresh()
            film.finish(run!) { [weak self] in self?.follow(film) }
        case .finished:
            film.close(landing()) { [weak self] in
                guard let self, self.film === film else { return }
                end(.finished(accepted: run?.accepted ?? false))
            }
        case .left:
            end(.left)
        }
    }

    private func follow(_ film: OpeningFilm) {
        guard self.film === film, run != nil else { return }
        _ = run!.take(.advance, at: clock.now().timeIntervalSinceReferenceDate)
        film.enter(run!)
        let next = waiting
        waiting = []
        next.forEach(take)
    }

    private func place(_ scene: OpeningScene, in screen: NSSize) {
        let whole = OpeningScene.whole
        let scale = min(1, screen.width / 1300, screen.height / 880)
        scene.frame = NSRect(x: ((screen.width - whole.width * scale) / 2).rounded(),
                             y: ((screen.height - whole.height * scale) / 2).rounded(),
                             width: whole.width * scale, height: whole.height * scale)
        scene.bounds = NSRect(origin: .zero, size: whole)
    }

    package func take(_ input: OpeningRun.Input) {
        guard run != nil else { return }
        if let film {
            take(input, on: film)
            return
        }
        let now = clock.now().timeIntervalSinceReferenceDate
        if case let .star(down) = input {
            starSince = down ? now : nil
        }
        let index = run!.index
        let answer = run!.take(input, at: now)
        if run!.index != index {
            pending?.cancel()
            pending = nil
        }
        settle(answer)
    }

    private func settle(_ answer: OpeningRun.Answer) {
        switch answer {
        case .nothing:
            break
        case .changed:
            refresh()
        case .sceneDone:
            refresh()
            let work = DispatchWorkItem { [weak self] in
                self?.pending = nil
                self?.take(.advance)
            }
            pending = work
            clock.after(Self.rest, work)
        case .finished:
            askedForKeys = run?.asksForKeys ?? false
            end(.finished(accepted: run?.accepted ?? false))
        case .left:
            end(.left)
        }
        beatIfNeeded()
    }

    private func beatIfNeeded() {
        let needed = run.map {
            $0.moving != 0 || ($0.starReady && !$0.starDown) || ($0.starDown && !$0.mapUp && $0.scene.steps.contains(.holdStar))
        } ?? false
        guard needed != (timer != nil) else { return }
        timer?.invalidate()
        timer = needed ? Timer.scheduledTimer(withTimeInterval: Self.beat, repeats: true) { [weak self] _ in self?.tick() } : nil
    }

    private func tick() {
        guard run != nil else { return }
        let now = clock.now().timeIntervalSinceReferenceDate
        let held = run!.held(starSince.map { now - $0 } ?? 0)
        let lapsed = run!.lapse(at: now)
        if run!.move(by: Self.beat) || held || lapsed {
            refresh()
        }
        beatIfNeeded()
    }

    private func refresh() {
        guard let run else { return }
        scene?.show(run)
        film?.show(run)
    }

    private func end(_ outcome: Outcome) {
        pending?.cancel()
        pending = nil
        run = nil
        starSince = nil
        panel.orderOut(nil)
        scene?.removeFromSuperview()
        scene = nil
        link?.invalidate()
        link = nil
        film = nil
        flight?.end()
        flight = nil
        panel.contentView = ground
        waiting = []
        let ended = ended
        self.ended = nil
        ended?(outcome)
    }

    #if DEBUG
        var window: NSWindow {
            panel
        }

        var overlay: NSWindow? {
            flight?.panel
        }

        var playing: OpeningFilm? {
            film
        }
    #endif
}

final class OpeningPanel: CeramicPanel {
    static let skip = NSSize(width: 260, height: 120)

    var onInput: ((OpeningRun.Input) -> Void)?
    var trigger: () -> Config.Trigger = { .rightCommand }
    var skips: (NSPoint) -> Bool = { _ in false }

    init() {
        super.init(contentRect: BarTheme.unplaced, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        strike(event)
        return true
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            strike(event)
        case .keyUp:
            if let name = Keys.name(for: Int64(event.keyCode)) {
                onInput?(.up(name))
            }
        case .flagsChanged:
            guard event.keyCode == (trigger() == .leftCommand ? 55 : 54) else { return }
            onInput?(.star(down: event.modifierFlags.contains(.command)))
        case .leftMouseDown:
            onInput?(skips(event.locationInWindow) ? .key("escape") : .advance)
        default:
            super.sendEvent(event)
        }
    }

    private func strike(_ event: NSEvent) {
        guard let name = Keys.name(for: Int64(event.keyCode)) else { return }
        let flags = event.modifierFlags
        onInput?(.key(name, shift: flags.contains(.shift), command: flags.contains(.command), repeated: event.isARepeat))
    }
}
