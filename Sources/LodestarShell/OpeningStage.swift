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
    private var scene: OpeningScene?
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
                      ended: @escaping (Outcome) -> Void)
    {
        guard run == nil else { return }
        trigger = map.trigger
        let scenes = opening.scenes(trigger: map.trigger, editor: editor, offersApps: offered != nil)
        run = OpeningRun(opening: opening, scenes: scenes)
        self.ended = ended
        askedForKeys = false
        let screen = ActivePolicy.presentationScreen.frame
        panel.setFrame(screen, display: false)
        let scene = OpeningScene(map: map, offered: offered ?? map, editor: editor)
        place(scene, in: screen.size)
        self.scene?.removeFromSuperview()
        ground.addSubview(scene)
        self.scene = scene
        refresh()
        if readsKeys {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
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
    }

    private func end(_ outcome: Outcome) {
        pending?.cancel()
        pending = nil
        run = nil
        starSince = nil
        panel.orderOut(nil)
        scene?.removeFromSuperview()
        scene = nil
        let ended = ended
        self.ended = nil
        ended?(outcome)
    }

    package func dismiss() {
        guard run != nil else { return }
        end(.left)
        beatIfNeeded()
    }

    #if DEBUG
        var window: NSWindow {
            panel
        }
    #endif
}

final class OpeningPanel: CeramicPanel {
    static let skip = NSSize(width: 260, height: 120)

    var onInput: ((OpeningRun.Input) -> Void)?
    var trigger: () -> Config.Trigger = { .rightCommand }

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
            let skips = NSRect(x: frame.width - Self.skip.width, y: frame.height - Self.skip.height,
                               width: Self.skip.width, height: Self.skip.height)
            onInput?(skips.contains(event.locationInWindow) ? .key("escape") : .advance)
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
