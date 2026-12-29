import AppKit
@testable import lodestar
@testable import LodestarClipboard
@testable import LodestarConfig
@testable import LodestarCore
@testable import LodestarDraft
@testable import LodestarEditor
@testable import LodestarEngine
@testable import LodestarLanguage
@testable import LodestarNavigator
@testable import LodestarRecords
@testable import LodestarShell
@testable import LodestarText
@testable import LodestarWindows
import XCTest

final class VirtualClock {
    private(set) var now: Date
    private var queue: [(at: Date, seq: Int, work: DispatchWorkItem)] = []
    private var seq = 0

    init(start: Date = Date()) {
        now = start
    }

    var clock: Clock {
        let start = now
        return Clock(now: { [weak self] in self?.now ?? start },
                     after: { [weak self] delay, work in self?.after(delay, work) })
    }

    private func after(_ delay: TimeInterval, _ work: DispatchWorkItem) {
        seq += 1
        queue.append((at: now.addingTimeInterval(delay), seq: seq, work: work))
    }

    func advance(by seconds: TimeInterval) {
        let target = now.addingTimeInterval(seconds)
        while true {
            queue.removeAll { $0.work.isCancelled }
            guard let next = queue.min(by: { ($0.at, $0.seq) < ($1.at, $1.seq) }),
                  next.at <= target else { break }
            queue.removeAll { $0.seq == next.seq }
            now = next.at
            next.work.perform()
            Stage.pump()
        }
        now = target
        Stage.pump()
    }
}

final class FakeActions: EngineActions {
    var summoned: [(target: GraphTarget, beside: Bool)] = []
    var indexJumps: [Int] = []
    var maximized = 0
    var placed: [String] = []
    var focused: (pid: pid_t, name: String)? = (pid: 1, name: "Ghostty")
    var coachBoundary: ((String?) -> Void)?

    func focusedAppInfo() -> (pid: pid_t, name: String)? {
        focused
    }

    private(set) var phrases: [LodePhase.Phrase?] = []
    func summon(_ target: GraphTarget, beside: Bool, via _: Observations.Route,
                phrase: LodePhase.Phrase?)
    {
        summoned.append((target: target, beside: beside))
        phrases.append(phrase)
        coachBoundary?(target.label.lowercased())
    }

    func maximizeFocused(beside _: Bool) {
        maximized += 1
    }

    func flipOrientation() {}
    func undoLayout() {}
    func redoLayout() {}
    func indexJump(_ digit: Int) {
        indexJumps.append(digit)
    }

    func reorderFocused(toDigit _: Int) {}
    func moveFocusedDisplay(direction _: Int, beside _: Bool) {}
    func graphGuideRows(_ node: GraphNode) -> [GuideRow] {
        node.children.keys.sorted().map { GuideRow(key: $0.uppercased(), label: $0) }
    }

    func icon(forAppNamed _: String) -> NSImage? {
        nil
    }

    func graphCheatRows(_: GraphNode, prefix _: [String]) -> [GuideRow] {
        []
    }

    func breathGuide(prefix _: String) -> [GuideRow] {
        []
    }

    var layouts: [StarMap.Layout] = []
    func savedLayouts() -> [StarMap.Layout] {
        layouts
    }

    func placedApps() -> [String] {
        placed
    }

    func indexBadgeItems() -> [(index: Int, frame: CGRect)] {
        []
    }

    func breathChain(_: [String]) -> ChainStep {
        .failed(flash: "✕ no breaths on this stage")
    }

    func bindBreath(_: [String]) -> ChainStep {
        .failed(flash: "✕ no breaths on this stage")
    }

    func deleteBreathStep(_: [String]) -> ChainStep {
        .failed(flash: "✕ no breaths on this stage")
    }

    func updateLatestBreath() -> ChainStep {
        .failed(flash: "✕ no breaths on this stage")
    }
}

final class FakeSpeech: SpeechSession {
    var isAvailable = true
    private(set) var listens = 0
    private(set) var pauses = 0
    private(set) var resumes = 0
    private(set) var stops = 0
    var openSessions: Int {
        listens - stops
    }

    private var onState: ((SpeechState) -> Void)?
    private var onLevel: ((Float, Double) -> Void)?
    private var onAlive: (() -> Void)?
    private var onVolatile: ((String) -> Void)?
    private var onSettled: ((Heard) -> Void)?
    private var previousSettled: ((Heard) -> Void)?
    var settlesOnStop = true
    var finalsOnStop: [Heard] = []
    var slowToListen = false
    var slowToStop = false
    private var pendingStop: (() -> Void)?
    private var stoppingSettled: ((Heard) -> Void)?
    private var ghost: String?

    func warm(input _: String?) {}
    let held = HeldAudio()
    private(set) var lastInput: String?
    func listen(input: String?, onState: @escaping (SpeechState) -> Void,
                onLevel: @escaping (Float, Double) -> Void, onAlive: @escaping () -> Void,
                onVolatile: @escaping (String) -> Void, onSettled: @escaping (Heard) -> Void)
    {
        listens += 1
        lastInput = input
        previousSettled = self.onSettled
        self.onState = onState; self.onLevel = onLevel; self.onAlive = onAlive
        self.onVolatile = onVolatile; self.onSettled = onSettled
        if !slowToListen {
            onState(.listening(input: "Stage Microphone"))
        }
    }

    func ready() {
        onState?(.listening(input: "Stage Microphone"))
    }

    func fail(_ why: String = "the microphone could not start") {
        onState?(.failed(why))
    }

    func wedge() {
        onState?(.wedged)
    }

    func deny() {
        onState?(.denied)
    }

    func pause() {
        pauses += 1
    }

    func resume() {
        resumes += 1
    }

    func stop(completion: @escaping () -> Void) {
        stops += 1
        if slowToStop {
            pendingStop = completion
            stoppingSettled = onSettled
            return
        }
        if settlesOnStop, let ghost {
            onSettled?(Heard(ghost))
        }
        ghost = nil
        drain(to: onSettled)
        completion()
    }

    private func drain(to deliver: ((Heard) -> Void)?) {
        let owed = finalsOnStop
        finalsOnStop = []
        for heard in owed {
            deliver?(heard)
        }
    }

    func finish() {
        let deliver = stoppingSettled ?? onSettled
        stoppingSettled = nil
        if settlesOnStop, let ghost {
            deliver?(Heard(ghost))
        }
        ghost = nil
        drain(to: deliver)
        pendingStop?()
        pendingStop = nil
    }

    func feed(file _: URL) -> Bool {
        false
    }

    func level(_ value: Float, db: Double? = nil) {
        onLevel?(value, db ?? Double(value) * 45 - 55)
    }

    func alive() {
        onAlive?()
    }

    func settleFromPreviousSession(_ text: String) {
        previousSettled?(Heard(text))
    }

    func hear(_ text: String) {
        ghost = text; onVolatile?(text)
    }

    func settle(_ text: String) {
        ghost = nil; onSettled?(Heard(text))
    }

    func settle(_ heard: Heard) {
        ghost = nil; onSettled?(heard)
    }
}

final class FakeBar: SearcherSurface, WebBarSurface {
    private(set) var isVisible = false
    var config = Config()
    private(set) var shows = 0
    func show() {
        isVisible = true; shows += 1
    }

    func hide() {
        isVisible = false
    }

    func showWindowChooser(pid _: pid_t, appName _: String) {
        isVisible = true; shows += 1
    }

    private(set) var asked: (letters: [String], opens: Bool, done: () -> Void)?

    func showLetter(_ letters: [String], opens: Bool, done: @escaping () -> Void) {
        isVisible = true; asked = (letters, opens, done)
    }
}

final class Stage {
    let clock = VirtualClock()
    let hud: HUD
    let engine: HotkeyEngine
    var pulse = HealthPulse()
    private(set) var holds: [Double] = []
    private(set) var presses: [KeyPress] = []
    let health: HealthMonitor
    private(set) var pulses: [ObservationEvent] = []
    let coach: CoachController
    let actions = FakeActions()
    let searcher = FakeBar()
    let webBar = FakeBar()
    let commandsBar = FakeBar()
    let speech = FakeSpeech()
    let model: WindowModel
    let draft: DraftController
    let editorSource = FakeFieldSource()
    let proofreader = FakeProofreader()
    let appEditor: EditorController
    let draftEditor: DraftEditor
    let clipboard: ClipboardController
    private(set) var stripPastes = 0
    var posted: [(key: String, flags: CGEventFlags)] = []
    var pasteboard: [String] = []
    var field: DraftController.Field?
    var target: Draft.Target = .focus(role: "AXTextField", text: true)
    var targetAnswers = true
    private(set) var targetAsks = 0
    var chosenInputs: [String?] = []
    var playing: Set<String> = []
    var sharedRoute = false
    private(set) var pausedPlayers: [String] = []
    private(set) var playedPlayers: [String] = []
    var audibleTabs = 0
    private(set) var playPausePresses = 0
    lazy var onPlayPause: () -> Void = { [unowned self] in
        audibleTabs += audibleTabs > 0 ? -1 : 1
    }

    private var outputRate: Double = 44100
    private var rateWatcher: ((Double) -> Void)?
    func setOutputRate(_ rate: Double) {
        outputRate = rate
        rateWatcher?(rate)
    }

    let observations: ObservationStore
    let scroller: ScrollController
    var clicks: [[SyntheticPointer.Step]] = []
    var wheel: [(dx: Int32, dy: Int32)] = []
    private(set) var edits: [ConfigEdit] = []
    let directory: URL

    static func graph() -> GraphNode {
        let graph = GraphNode()
        let slack = GraphNode()
        slack.target = .app("Slack")
        graph.children["s"] = slack
        let brave = GraphNode()
        let work = GraphNode()
        work.target = .app("Brave Browser")
        let google = GraphNode()
        google.target = .app("Google Chrome")
        brave.children["x"] = work
        brave.children["g"] = google
        graph.children["b"] = brave
        return graph
    }

    static let offer = Recommendation(
        kind: .bind, target: "notes", detail: "bind Notes at lode N",
        secondsPerWeek: 40, probability: 0.9,
        evidence: ["reached 30 times through the launcher"],
        edit: .bindTarget(chain: ["n"], target: "Notes"),
    )

    init(voices: [Voice] = []) {
        _ = NSApplication.shared
        if Self.live == nil {
            Self.before = (ActivePolicy.frameOverride, NSApplication.shared.appearance)
        }
        ActivePolicy.frameOverride = Self.screen
        DisplayScale.pin()
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lodestar-stage-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        observations = ObservationStore(file: directory.appendingPathComponent("observations.json"), vault: SealedFixture.vault(directory.appendingPathComponent("observations.json").deletingLastPathComponent()),
                                        log: SealedFixture.eventLog(directory.appendingPathComponent("events.jsonl")))
        health = HealthMonitor(directory: directory, vault: SealedFixture.vault(directory))

        var config = Config()
        config.graph = Self.graph()

        hud = HUD(clock: clock.clock)
        let model = WindowModel()
        self.model = model
        model.frontmostApp = { nil }
        SystemEvents.pasteboard.clearContents()
        let clipboard = ClipboardController(
            store: SealedFixture.clipboardStore(directory.appendingPathComponent("clipboard")),
        )
        clipboard.frontmost = { (nil, nil) }
        clipboard.secureInput = { false }
        self.clipboard = clipboard
        scroller = ScrollController(model: model)
        draft = DraftController(speech: speech, clock: clock.clock)
        draft.editingStyle = .vim
        draft.secureInput = { false }
        draft.buildMatcher = { build, done in done(build()) }
        appEditor = EditorController(source: editorSource, queue: DispatchQueue(label: "stage-editor"),
                                     proofreader: proofreader, drawing: FakeMarksDrawing(), hover: nil,
                                     clock: clock.clock, polls: false, modelReady: { $0.usesModel })
        appEditor.frontmostApp = { (4242, "com.apple.TextEdit", "TextEdit") }
        draftEditor = DraftEditor(proofreader: proofreader, clock: clock.clock)
        engine = HotkeyEngine(config: config, actions: actions, hud: hud,
                              searcher: searcher, webBar: webBar, commandsBar: commandsBar,
                              scroller: scroller,
                              select: SelectController(model: model),
                              clipboard: clipboard, draft: draft, clock: clock.clock)
        engine.observations = observations
        engine.caretCover = { _, _ in "unknown" }
        engine.bringSecureInput = { false }
        scroller.observations = observations

        coach = CoachController(clock: clock.clock)
        coach.observations = observations
        coach.enabled = true
        coach.cameraRunning = { false }
        coach.present = { _ in true }
        coach.applyEdit = { [unowned self] edit in
            edits.append(edit)
            return nil
        }
        actions.coachBoundary = { [unowned self] app in coach.noteBoundary(app: app) }
        engine.onHumanKey = { [unowned self] backspace, autorepeat, at in
            if let flushed = pulse.key(at: clock.now, backspace: backspace,
                                       autorepeat: autorepeat)
            {
                pulses.append(flushed)
            }
            health.noteKey(backspace: backspace, autorepeat: autorepeat, at: at)
        }
        engine.onHumanPress = { [unowned self] press in
            presses.append(press)
            health.notePress(press)
        }
        engine.onHumanKeyHold = { [unowned self] seconds in
            holds.append(seconds)
            if let flushed = pulse.hold(seconds, at: clock.now) {
                pulses.append(flushed)
            }
            health.noteHold(seconds)
        }
        engine.onStampJitter = { [unowned self] seconds in health.noteJitter(seconds) }
        engine.onTapReset = { [unowned self] in health.noteTapReset() }
        health.observations = observations
        health.listensToTheMouse = false
        health.context = { HealthMonitor.WindowContext(app: "Stage", dictation: false) }
        health.setEnabled(true)
        scroller.sink = { [unowned self] dx, dy in wheel.append((dx, dy)) }
        Pointer.post = { [unowned self] steps in clicks.append(steps) }
        Self.live = ObjectIdentifier(self)
        clipboard.postPaste = { [unowned self] in stripPastes += 1 }
        clipboard.flash = { [unowned self] text in hud.flash(text) }
        draft.observations = observations
        draft.flash = { [unowned self] text in hud.flash(text) }
        draft.frontmost = { [unowned self] in
            actions.focused.map { DraftController.Destination(pid: $0.pid, name: $0.name, bundleID: nil) }
        }
        draft.writePasteboard = { [unowned self] text in pasteboard.append(text) }
        draft.postKey = { [unowned self] key, flags in posted.append((key, flags)) }
        draft.readField = { [unowned self] _, _ in field }
        draft.selectAll = { _ in true }
        draft.probeTarget = { [unowned self] _, done in
            targetAsks += 1
            if targetAnswers {
                done(target)
            }
        }
        draft.readPasteboard = { [unowned self] in pasteboard.last }
        draft.enumerateInputs = { done in done(["Stage Microphone", "Other Microphone"], "Stage Microphone") }
        draft.chooseInput = { [unowned self] name in chosenInputs.append(name) }
        draft.playback = PlaybackPause(world: PlaybackPause.World(
            sharedRoute: { [unowned self] _, done in done(sharedRoute) },
            pausePlaying: { [unowned self] done in
                let playing = playing.sorted()
                pausedPlayers.append(contentsOf: playing)
                self.playing = []
                done(playing)
            },
            resumePlayers: { [unowned self] owed, done in
                let played = owed.filter { !self.playing.contains($0) }
                for id in played {
                    playedPlayers.append(id)
                    playing.insert(id)
                }
                done(played)
            },
            audibleTabs: { [unowned self] done in done(audibleTabs) },
            pressPlayPause: { [unowned self] in
                playPausePresses += 1
                onPlayPause()
            },
            outputRate: { [unowned self] done in done(outputRate) },
            watchRate: { [unowned self] onChange in
                rateWatcher = onChange
                return { [weak self] in self?.rateWatcher = nil }
            },
        ), clock: clock.clock)

        SurfaceWiring.wire(engine: engine, hud: hud, coach: coach,
                           voices: voices, clock: clock.clock)
        appEditor.observations = observations
        draftEditor.observations = observations
        SurfaceWiring.wireEditors(engine: engine, draft: draft, app: appEditor, inDraft: draftEditor) { [weak self] word in
            guard let self else { return }
            var config = engine.config
            config.draftWords = Array(Set(config.draftWords + [word])).sorted()
            engine.config = config
        }
    }

    static let screen = Screens.standIn

    static func screen(_ width: CGFloat, _ height: CGFloat) -> NSRect {
        NSRect(x: screen.minX, y: screen.minY, width: width, height: height)
    }

    private static var live: ObjectIdentifier?
    private static var before: (frame: NSRect?, appearance: NSAppearance?)?

    deinit {
        let last = Self.live == ObjectIdentifier(self)
        if last {
            Pointer.post = Pointer.postToSystem
            ActivePolicy.frameOverride = Self.before?.frame
            Self.live = nil
        }
        health.setEnabled(false)
        clipboard.stop()
        hud.hide()
        if Self.live == nil || Self.live == ObjectIdentifier(self) {
            for window in NSApplication.shared.windows {
                window.close()
            }
        }
        if last, let before = Self.before {
            NSApplication.shared.appearance = before.appearance
            Self.before = nil
        }
        try? FileManager.default.removeItem(at: directory)
    }

    private static let lodeFlags: CGEventFlags =
        [.maskCommand, CGEventFlags(rawValue: EngineCore.rightCommandBit)]
    private static let rightCommandKeycode: CGKeyCode = 54

    private var lodeHeld = false

    static func keycode(_ name: String) -> CGKeyCode {
        guard let code = Keys.ansi.first(where: { $0.value == name })?.key else {
            preconditionFailure("no ANSI keycode is named \(name)")
        }
        return CGKeyCode(code)
    }

    private func event(type: CGEventType, keycode: CGKeyCode, flags: CGEventFlags,
                       posted: Bool) -> CGEvent
    {
        let source = CGEventSource(stateID: .hidSystemState)
        let event = CGEvent(keyboardEventSource: source, virtualKey: keycode,
                            keyDown: type != .keyUp)!
        event.type = type
        event.flags = flags
        event.setIntegerValueField(.eventSourceStateID, value: Coach.hidSystemStateID)
        event.setIntegerValueField(.eventSourceUnixProcessID,
                                   value: posted ? Int64(getpid()) : 0)
        if let stampAgo {
            event.timestamp = Self.machStamp(ago: stampAgo)
        }
        return event
    }

    private var stampAgo: TimeInterval?

    static func machStamp(ago seconds: TimeInterval) -> CGEventTimestamp {
        var info = mach_timebase_info()
        mach_timebase_info(&info)
        let nanos = Double(mach_absolute_time()) * Double(info.numer) / Double(info.denom)
        return CGEventTimestamp(nanos - seconds * 1e9)
    }

    func happened(_ secondsAgo: TimeInterval, _ body: () -> Void) {
        stampAgo = secondsAgo
        defer { stampAgo = nil }
        body()
    }

    private var gate = KeyGate()

    @discardableResult
    private func send(_ event: CGEvent) -> Bool {
        engine.publishQuiet()
        let gated = gate.verdict(event.type, flags: event.flags,
                                 keycode: event.getIntegerValueField(.keyboardEventKeycode),
                                 quiet: engine.keyQuiet.reading)
        let verdict = engine.handle(type: event.type, event: event)
        if gated == .pass, verdict == nil, event.type == .keyDown || event.type == .keyUp {
            XCTFail("the key tap would have passed a key the engine kept: type \(event.type.rawValue) key \(event.getIntegerValueField(.keyboardEventKeycode))")
        }
        Self.pump()
        return verdict == nil
    }

    func tapDisabled(byTimeout: Bool = true, lodeStillDown: Bool = false) {
        guard let event = CGEvent(source: nil) else { return }
        event.type = byTimeout ? .tapDisabledByTimeout : .tapDisabledByUserInput
        lodeHeld = lodeStillDown
        send(event)
    }

    func hold(shift: Bool = false, posted: Bool = false, keycode: CGKeyCode? = nil) {
        lodeHeld = true
        var flags = Self.lodeFlags
        if shift {
            flags.insert(.maskShift)
        }
        send(event(type: .flagsChanged, keycode: keycode ?? Self.rightCommandKeycode,
                   flags: flags, posted: posted))
    }

    func release(posted: Bool = false) {
        lodeHeld = false
        send(event(type: .flagsChanged, keycode: Self.rightCommandKeycode,
                   flags: [], posted: posted))
    }

    func releaseUnheard() {
        lodeHeld = false
    }

    @discardableResult
    func press(_ name: String, shift: Bool = false, option: Bool = false, command: Bool = false,
               posted: Bool = false) -> Bool
    {
        var flags: CGEventFlags = lodeHeld ? Self.lodeFlags : []
        if shift {
            flags.insert(.maskShift)
        }
        if option {
            flags.insert(.maskAlternate)
        }
        if command {
            flags.insert(.maskCommand)
        }
        let code = Self.keycode(name)
        let swallowed = send(event(type: .keyDown, keycode: code, flags: flags, posted: posted))
        send(event(type: .keyUp, keycode: code, flags: flags, posted: posted))
        return swallowed
    }

    @discardableResult
    func pressKeycode(_ code: CGKeyCode, shift: Bool = false) -> Bool {
        let flags: CGEventFlags = shift ? .maskShift : []
        let swallowed = send(event(type: .keyDown, keycode: code, flags: flags, posted: false))
        send(event(type: .keyUp, keycode: code, flags: flags, posted: false))
        return swallowed
    }

    func pressStamped(_ name: String, down: CGEventTimestamp, up: CGEventTimestamp) {
        let code = Self.keycode(name)
        let flags: CGEventFlags = lodeHeld ? Self.lodeFlags : []
        let downEvent = event(type: .keyDown, keycode: code, flags: flags, posted: false)
        downEvent.timestamp = down
        send(downEvent)
        let upEvent = event(type: .keyUp, keycode: code, flags: flags, posted: false)
        upEvent.timestamp = up
        send(upEvent)
    }

    @discardableResult
    func pressHeld(_ name: String, for seconds: Double, shift: Bool = false,
                   posted: Bool = false) -> Bool
    {
        var flags: CGEventFlags = lodeHeld ? Self.lodeFlags : []
        if shift {
            flags.insert(.maskShift)
        }
        let code = Self.keycode(name)
        let swallowed = send(event(type: .keyDown, keycode: code, flags: flags, posted: posted))
        clock.advance(by: seconds)
        send(event(type: .keyUp, keycode: code, flags: flags, posted: posted))
        return swallowed
    }

    func pressRepeatedThenRelease(_ name: String, for seconds: Double) {
        let code = Self.keycode(name)
        send(event(type: .keyDown, keycode: code, flags: [], posted: false))
        let repeated = event(type: .keyDown, keycode: code, flags: [], posted: false)
        repeated.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        send(repeated)
        clock.advance(by: seconds)
        send(event(type: .keyUp, keycode: code, flags: [], posted: false))
    }

    @discardableResult
    func pressRepeat(_ name: String) -> Bool {
        let code = Self.keycode(name)
        let ev = event(type: .keyDown, keycode: code, flags: [], posted: false)
        ev.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        return send(ev)
    }

    @discardableResult
    func controlPress(_ name: String) -> Bool {
        let code = Self.keycode(name)
        let swallowed = send(event(type: .keyDown, keycode: code, flags: .maskControl, posted: false))
        send(event(type: .keyUp, keycode: code, flags: .maskControl, posted: false))
        return swallowed
    }

    @discardableResult
    func optionPress(_ name: String) -> Bool {
        let code = Self.keycode(name)
        let swallowed = send(event(type: .keyDown, keycode: code, flags: .maskAlternate, posted: false))
        send(event(type: .keyUp, keycode: code, flags: .maskAlternate, posted: false))
        return swallowed
    }

    @discardableResult
    func chord(_ name: String, _ flags: CGEventFlags, posted: Bool = false) -> Bool {
        let code = Self.keycode(name)
        let swallowed = send(event(type: .keyDown, keycode: code, flags: flags, posted: posted))
        send(event(type: .keyUp, keycode: code, flags: flags, posted: posted))
        return swallowed
    }

    @discardableResult
    func openStrip() -> Bool {
        let swallowed = chord("v", [.maskShift, .maskCommand])
        modifiers([])
        return swallowed
    }

    @discardableResult
    func seedClip(_ text: String, app: String? = "Example", bundle: String? = "com.example",
                  host: String? = nil, counted: Bool = true) -> Clipboard.Clip
    {
        let data = Data(text.utf8)
        let id = ClipboardStore.identity(for: data)
        let counts = counted ? Clipboard.counts(of: text) : nil
        clipboard.history.record(id: id, kind: .text,
                                 items: [.init(plain: data, natives: [])],
                                 imageData: nil, preview: Clipboard.preview(of: text),
                                 sourceBundleID: bundle, sourceAppName: app, sourceHost: host,
                                 lines: counts?.lines, characters: counts?.characters)
        clipboard.history.flushIO()
        return clipboard.history.clips.first { $0.id == id }!
    }

    @discardableResult
    func seedImageClip(width: Int = 320, height: Int = 200, app: String? = "Brave",
                       bundle: String? = "com.brave.Browser", host: String? = nil) -> Clipboard.Clip
    {
        let png = Stage.pngData(width: width, height: height)
        let id = ClipboardStore.identity(for: png)
        clipboard.history.record(id: id, kind: .image,
                                 items: [.init(plain: nil, natives: [
                                     (type: NSPasteboard.PasteboardType.png.rawValue, data: png),
                                 ])],
                                 imageData: png,
                                 preview: Clipboard.imagePreview(width: width, height: height),
                                 sourceBundleID: bundle, sourceAppName: app, sourceHost: host)
        clipboard.history.flushIO()
        return clipboard.history.clips.first { $0.id == id }!
    }

    static func pngData(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        if let bytes = rep.bitmapData {
            let stride = rep.bytesPerRow
            for y in 0 ..< height {
                let row = bytes + y * stride
                for x in 0 ..< width {
                    let p = row + x * 4
                    p[0] = UInt8((x * 255) / max(1, width - 1))
                    p[1] = UInt8((y * 255) / max(1, height - 1))
                    p[2] = 77
                    p[3] = 255
                }
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }

    var lastPaste: ObservationEvent? {
        engine.settleStripWatch()
        observations.flush()
        return observations.log.recent(days: 30, now: clock.now.addingTimeInterval(1))
            .last { $0.kind == .paste }
    }

    @discardableResult
    func commandPress(_ name: String) -> Bool {
        let code = Self.keycode(name)
        let swallowed = send(event(type: .keyDown, keycode: code, flags: .maskCommand, posted: false))
        send(event(type: .keyUp, keycode: code, flags: .maskCommand, posted: false))
        return swallowed
    }

    @discardableResult
    func keyDown(_ name: String, shift: Bool = false) -> Bool {
        var flags: CGEventFlags = lodeHeld ? Self.lodeFlags : []
        if shift {
            flags.insert(.maskShift)
        }
        return send(event(type: .keyDown, keycode: Self.keycode(name), flags: flags, posted: false))
    }

    func keyUp(_ name: String, shift: Bool = false) {
        var flags: CGEventFlags = lodeHeld ? Self.lodeFlags : []
        if shift {
            flags.insert(.maskShift)
        }
        send(event(type: .keyUp, keycode: Self.keycode(name), flags: flags, posted: false))
    }

    private static let leftShiftKeycode: CGKeyCode = 56

    func modifiers(_ flags: CGEventFlags) {
        send(event(type: .flagsChanged, keycode: Self.leftShiftKeycode, flags: flags, posted: false))
    }

    func shift(_ down: Bool) {
        var flags: CGEventFlags = lodeHeld ? Self.lodeFlags : []
        if down {
            flags.insert(.maskShift)
        }
        send(event(type: .flagsChanged, keycode: Self.leftShiftKeycode, flags: flags, posted: false))
    }

    func pump(until condition: () -> Bool, turns: Int = 200, within seconds: TimeInterval = 5,
              file: StaticString = #filePath, line: UInt = #line)
    {
        let deadline = Date().addingTimeInterval(seconds)
        var turned = 0
        while !condition() {
            if turned >= turns, Date() >= deadline {
                XCTFail("still waiting after \(turned) turns and \(seconds) s of the main queue", file: file, line: line)
                return
            }
            Self.pump()
            turned += 1
        }
    }

    func settle(turns: Int) {
        for _ in 0 ..< turns {
            Self.pump()
        }
    }

    @discardableResult
    func lode(_ name: String, shift: Bool = false, posted: Bool = false) -> Bool {
        hold(shift: shift, posted: posted)
        let swallowed = press(name, shift: shift, posted: posted)
        release(posted: posted)
        return swallowed
    }

    func tapLode(posted: Bool = false) {
        hold(posted: posted)
        clock.advance(by: 0.1)
        release(posted: posted)
    }

    func doubleTapLode(posted: Bool = false) {
        tapLode(posted: posted)
        clock.advance(by: 0.1)
        tapLode(posted: posted)
    }

    func stand() {
        coach.stand(Self.offer, since: .distantPast)
    }

    func boundary(app: String = "slack") {
        coach.noteBoundary(app: app)
    }

    func raiseChip(file: StaticString = #filePath, line: UInt = #line) {
        stand()
        boundary()
        clock.advance(by: Coach.settleSeconds + 0.1)
        XCTAssertEqual(hud.owner, .coach, "the chip should be up", file: file, line: line)
        XCTAssertTrue(coach.chipVisible, "the coach should know it is up", file: file, line: line)
    }

    var lastDraft: ObservationEvent? {
        observations.flush()
        return observations.log.recent(days: 30, now: clock.now.addingTimeInterval(1))
            .last { $0.kind == .draft }
    }

    var lastScroll: ObservationEvent? {
        observations.flush()
        return observations.log.recent(days: 30, now: clock.now.addingTimeInterval(1))
            .last { $0.kind == .scroll }
    }

    var eventsFile: URL {
        observations.flush()
        return directory.appendingPathComponent("events.jsonl")
    }

    var ledger: Observations.LedgerEntry? {
        observations.observations.ledger.first {
            $0.id == "\(Self.offer.kind.rawValue):\(Self.offer.target)"
        }
    }

    static func pump() {
        var drained = false
        DispatchQueue.main.async { drained = true }
        while !drained {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002))
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
    }
}
