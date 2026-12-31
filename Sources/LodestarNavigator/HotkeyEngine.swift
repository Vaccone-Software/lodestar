import AppKit
import Carbon.HIToolbox
import CoreGraphics
import LodestarClipboard
import LodestarConfig
import LodestarCore
import LodestarDraft
import LodestarEditor
import LodestarEngine
import LodestarRecords
import LodestarShell
import LodestarText
import LodestarWindows

package final class HotkeyEngine {
    package weak var appEditor: EditorLens?
    package weak var draftEditor: EditorLens?

    package var onChainActive: ((Bool) -> Void)?
    private var lampLit = false
    package var observations: ObservationStore?
    package var roads: RoadTracker?
    package var walkSignal: ((Walk.Signal) -> Void)?
    package var onOpenSettings: ((String?) -> Void)?
    package var editorAsks: () -> Bool = { false }
    package var onAskEditor: () -> Void = {}
    package var chipScope: () -> String? = { nil }

    private var chainStamps: [Date] = []
    private var chainLetters: [String] = []
    private var chainSawPeek = false
    package var onExcludeApp: ((String) -> Void)?

    package var onLodeDoubleTap: (() -> Void)?
    package var onLodePress: (() -> Void)?
    package var onHumanGesture: (() -> Void)?
    package var coachDelete: (() -> Bool)?
    package var onSurfaceClaimed: (() -> Void)?
    private var coachTaps = LodeTapDetector()

    package var onHumanKey: ((Bool, Bool, Date) -> Void)?

    package var onHumanKeyHold: ((Double) -> Void)?
    var onHumanPress: ((KeyPress) -> Void)?
    package var onHumanPressMatch: ((KeyPress, Int64, Double?) -> Void)?
    package var onStampJitter: ((Double) -> Void)?
    package var onTapReset: (() -> Void)?
    package var onTapOutage: ((Date, Date) -> Void)?
    package var onTapLost: ((BlindKind, Date) -> Void)?
    package var onTapRestored: ((Date) -> Void)?
    private var tapSeenAt: Date?

    private struct Press {
        var down: Date
        var stamp: Double?
        var repeated = false
        var shift = false
        var chord = false
        var lens = false
        var keyboardType = 0
        var swallowed = false
        var armed = false
        var modifiers: Keys.Modifiers = []
        var modifier: Keys.Modifiers = []
        var struck = 0

        func hold(until up: Date, stamp: Double?) -> TimeInterval {
            EventTime.interval(from: (down, self.stamp), to: (up, stamp))
        }

        func keyPress(keycode: Int64, hold: Double?) -> KeyPress {
            KeyPress(down: down, hold: hold, hand: Keys.hand(for: keycode),
                     kind: modifier.isEmpty ? Keys.kind(for: keycode) : .modifier,
                     shift: shift, chord: chord,
                     gesture: swallowed, lens: lens, repeated: repeated,
                     keyboardType: keyboardType, finger: Keys.finger(for: keycode),
                     modifiers: modifier.isEmpty ? modifiers : modifier, struck: struck,
                     armed: armed)
        }
    }

    private static func modifiers(of flags: CGEventFlags) -> Keys.Modifiers {
        var set: Keys.Modifiers = []
        if flags.contains(.maskCommand) {
            set.insert(.command)
        }
        if flags.contains(.maskShift) {
            set.insert(.shift)
        }
        if flags.contains(.maskAlternate) {
            set.insert(.option)
        }
        if flags.contains(.maskControl) {
            set.insert(.control)
        }
        if flags.contains(.maskSecondaryFn) {
            set.insert(.fn)
        }
        return set
    }

    private var pressedAt: [Int64: Press] = [:]

    private var core = EngineCore()
    private var tap: CFMachPort?
    private var keyTap: KeyTap?
    let keyQuiet = KeyQuiet()
    private var quietObserver: CFRunLoopObserver?
    private var peekWork: DispatchWorkItem?
    private(set) var isPeeking = false
    private var guideFade = GuideFade()
    private var guideWork: DispatchWorkItem?
    private var armedAt: Date?
    private var armExpiry: DispatchWorkItem?
    static let armSeconds: TimeInterval = 1.0
    private var draftHoldStart: Date?
    static let draftHoldSeconds: TimeInterval = 0.35
    private let tapWatch = TapWatch()
    private var announcedDead: BlindKind?

    package private(set) var lastActivityAt = Date.distantPast
    package private(set) var lastHumanInputAt = Date.distantPast
    private var lastEventSourceStateID =
        Int64(CGEventSourceStateID.hidSystemState.rawValue)
    private var lastEventPostingPID: Int64 = 0

    private var lastInputWasHuman: Bool {
        Coach.isHumanOrigin(sourceStateID: lastEventSourceStateID,
                            postingPID: lastEventPostingPID)
    }

    package private(set) var actingInputWasHuman = true

    package var isQuiet: Bool {
        core.isIdle && !anyBarVisible && !isPeeking && !cheat.isVisible && !openings.isUp
    }

    package var config: Config {
        didSet { applyGrammarConfig(); applyStripConfig() }
    }

    private let actions: EngineActions
    private let hud: HUD
    private let searcher: SearcherSurface
    private let webBar: WebBarSurface
    private let commandsBar: BarSurface
    private let scroller: ScrollController
    let select: SelectController
    private let clipboard: ClipboardController
    private let draft: DraftController
    let strip = ClipboardStrip()
    private let searchIndex = ClipboardSearchIndex()
    private var stripMemo: (generation: Int, source: String?, query: String?, clips: [Clipboard.Clip])?
    private(set) var stripSearches = 0
    var grammarState: EngineCore.State {
        core.state
    }

    private var pasteQuery: String?
    private struct StripSession {
        var openedAt: Date
        var firstKeyAt: Date?
        var typed = 0
        var outcome: (action: String, source: String?, row: String?, rank: Int?)?
        var matches: Int?
        var visible = 0
        var recents = 0
        var depth: Int?
        var handedToBringAt: Date?
    }

    private var stripSession: StripSession?
    private var stripClosing: String?
    private struct StripWatch {
        var record: StripRecord
        var pasted: Bool
        var until: Date
        var expiry: DispatchWorkItem
    }

    private struct StripRecord {
        var app: String
        var action: String
        var source: String?
        var row: String?
        var rank: Int?
        var typed: Int
        var seconds: TimeInterval
        var firstKey: TimeInterval?
        var matches: Int?
        var visible: Int
        var recents: Int
        var depth: Int?
        var closed: String?
        var at: Date
    }

    private var stripWatch: StripWatch?
    static let watchSecondsAfterNothing: TimeInterval = 10
    package static let watchSecondsAfterPaste: TimeInterval = 5
    private var pasteSelection = 0
    private var panelClip: Clipboard.Clip?
    private var doorClip: Clipboard.Clip?
    private var imageDoorClip: Clipboard.Clip?
    private var saveClip: Clipboard.Clip?
    private var saveName = ""
    private var pasteSource: String?
    private var sourceTyped: String?
    private var sourceSelection = 0
    private struct Naming {
        let id: String
        var text: String
        var selected: Bool
        let fresh: Bool
        var placed = true
        var keepsakesBefore: [String: (slot: Int, name: String?)] = [:]
    }

    private var naming: Naming?
    private var heldOverStrip: ClipboardStrip.Held = .none
    private var carriedIntoKeep: CGEventFlags = []

    private func keepReads(_ flags: CGEventFlags) -> CGEventFlags {
        guard !carriedIntoKeep.isEmpty else { return flags }
        if core.isIdle {
            carriedIntoKeep = []; return flags
        }
        if case .pasteDoor = core.state {
            return flags
        }
        carriedIntoKeep.formIntersection(flags)
        return flags.subtracting(carriedIntoKeep)
    }

    let bringReader = BringReader()
    private var bringQuery = ""
    private var bringSource: String?
    private var bringSourceTyped: String?
    private var bringSourceSelection = 0
    private var bringTarget: pid_t = 0
    private var bringOpenedAt: ContinuousClock.Instant?
    private var bringIndex: (key: String, sources: [Bring.Source], lines: [Bring.Line])?
    private var bringFound: (key: String, matches: [Bring.Match], total: Int)?
    private var bringRedrawPending = false
    private var returningToKeep = false
    var bringWindows: (() -> [BringReader.Window])?
    var bringTypes: (String, pid_t) -> Void = { BringTyping.land($0, into: $1) }
    var bringSecureInput: () -> Bool = { IsSecureEventInputEnabled() }
    var bringFront: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var caretCover: (NSRect, CGFloat) -> String = CaretCover.verdict
    let imageDoor = ImageDoor()
    private var clickMonitor: Any?
    private let badges = IndexBadges()
    private let cheat = CheatSheet()
    let doorPanel = DoorPanel()
    let letters = LettersBoard()
    package let openings: OpeningStage
    private var keyThatEndedOpening: String?
    package var openingDue: (Opening) -> Bool = { _ in false }
    package var openingShown: (Opening) -> Void = { _ in }
    package let pill = ModePill()
    let clock: Clock

    static var traceTap = ProcessInfo.processInfo.environment["LODESTAR_TRACE"] != nil

    package init(config: Config, actions: EngineActions, hud: HUD, searcher: SearcherSurface,
                 webBar: WebBarSurface, commandsBar: BarSurface,
                 scroller: ScrollController,
                 select: SelectController, clipboard: ClipboardController,
                 draft: DraftController,
                 clock: Clock = .live)
    {
        self.clock = clock
        openings = OpeningStage(clock: clock)
        self.draft = draft
        self.config = config
        self.actions = actions
        self.hud = hud
        self.searcher = searcher
        self.webBar = webBar
        self.commandsBar = commandsBar
        self.scroller = scroller
        self.select = select
        self.clipboard = clipboard
        letters.map = { [weak self] in self?.starMap() ?? StarMap(names: [:]) }
        letters.graph = { [weak self] in self?.config.graph ?? GraphNode() }
        letters.choose = { [weak self] chosen in
            self?.searcher.showLetter(chosen, opens: false) { self?.letters.show() }
        }
        clipboard.onCapture = { [weak self] in self?.refreshStripIfOpen() }
        clipboard.history.removalsHeld = { [weak self] in self?.stripIsUp ?? false }
        draft.onActivity = { [weak self] in
            guard let self else { return }
            lastActivityAt = self.clock.now()
        }
        draft.replaceClip = { [weak self] clip, text in self?.clipboard.replaceText(of: clip, with: text) }
        draft.fileClip = { [weak self] clip, text in self?.clipboard.fileEdit(of: clip, text: text) }
        draft.onClipDoorClosed = { [weak self] in self?.clipDoorClosed() }
        select.pill = pill
        select.aim = { [weak self] point, label in
            self?.scroller.aimed(at: point, label: label)
        }
        scroller.onAimed = { [weak self] in
            guard let self, case .scroll = self.core.state else { return }
            showScrollPill()
        }
        select.onAimLanded = { [weak self] in
            guard let self else { return }
            _ = apply(core.aimLanded(), event: nil)
        }
        select.onLensDone = { [weak self] in
            guard let self else { return }
            _ = apply(core.lensDone(), event: nil)
        }
        applyGrammarConfig()
        applyStripConfig()
    }

    private func applyGrammarConfig() {
        core.disabledGestures = config.disabledGestures
    }

    private func applyStripConfig() {
        strip.units = .chosen(config.units)
    }

    private var anyKeyBarVisible: Bool {
        searcher.isVisible || webBar.isVisible || commandsBar.isVisible || letters.isVisible
    }

    private var anyBarVisible: Bool {
        anyKeyBarVisible || draft.isOpen
    }

    private func hideBars() {
        searcher.hide()
        webBar.hide()
        commandsBar.hide()
        letters.hide()
    }

    package func start() -> Bool {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        startTapWatchdog()
        publishQuiet()
        observeQuiet()
        let keyTap = KeyTap(quiet: keyQuiet) { [weak self] type, event in
            guard let self else { return Unmanaged.passUnretained(event) }
            return handle(type: type, event: event)
        }
        guard let tap = keyTap.start(mask: CGEventMask(mask)) else {
            keyTap.stop()
            Log.error("hotkeys: could not create event tap (accessibility?)")
            return false
        }
        self.keyTap = keyTap
        self.tap = tap
        tapWatch.watch(tap)
        scroller.onPanesDiscovered = { [weak self] in
            guard let self, core.state == .scroll else { return }
            showScrollPill()
        }
        Log.info("hotkeys: tap active (trigger: \(config.trigger.rawValue), sticky chains, peek)")
        return true
    }

    private func startTapWatchdog() {
        tapWatch.start(every: 5, now: clock.now) { [weak self] port, alive in
            self?.checkTapAlive(port: port, alive: alive)
        }
    }

    private func checkTapAlive(port: CFMachPort?, alive: Bool?) {
        guard port === tap else { return }
        if let seen = tapWatch.seenAlive, seen > tapSeenAt ?? .distantPast {
            tapSeenAt = seen
        }
        watchTap(alive: alive,
                 revive: { [self] in
                     guard let tap else { return false }
                     CGEvent.tapEnable(tap: tap, enable: true)
                     return CGEvent.tapIsEnabled(tap: tap)
                 },
                 drop: { [self] in
                     keyTap?.stop()
                     keyTap = nil
                     tap = nil
                     tapWatch.watch(nil)
                 },
                 trusted: { Permissions.isTrusted },
                 rebuild: { [self] in start() })
    }

    func watchTap(alive: Bool?, revive: () -> Bool, drop: () -> Void, trusted: () -> Bool,
                  rebuild: () -> Bool)
    {
        if let alive {
            if alive {
                announcedDead = nil
                tapSeenAt = clock.now()
                return
            }
            if revive() {
                Log.error("hotkeys: tap had stopped — re-enabled")
                let now = clock.now()
                onTapOutage?(tapSeenAt ?? now, now)
                tapSeenAt = now
                recover(reason: "tap revived")
                announcedDead = nil
                return
            }
            Log.error("hotkeys: tap would not re-enable — rebuilding")
            drop()
        }
        guard trusted() else {
            announceDeadTap(.untrusted)
            return
        }
        guard rebuild() else {
            announceDeadTap(.tapOff)
            return
        }
        announcedDead = nil
        tapSeenAt = clock.now()
        recover(reason: "tap rebuilt")
        onTapRestored?(clock.now())
        Log.error("hotkeys: tap rebuilt after being lost")
        hud.flash("✓ Lodestar’s keys work again")
    }

    private func announceDeadTap(_ kind: BlindKind) {
        guard announcedDead != kind else { return }
        let first = announcedDead == nil
        announcedDead = kind
        onTapLost?(kind, tapSeenAt ?? clock.now())
        Log.error("hotkeys: no event tap — gestures are inert until accessibility is granted", ["kind": kind.rawValue])
        guard first else { return }
        hud.flash("⚠ Lodestar lost its keyboard access\nTurn it back on in Privacy & Security, under Accessibility")
    }

    private func recover(reason: String) {
        draftHoldStart = nil
        resetToIdle(reason: reason)
        strand(all: true, now: clock.now())
        onTapReset?()
    }

    private func resetToIdle(reason: String) {
        core.lodeLost()
        disarm()
        guard !core.isIdle || isPeeking || peekWork != nil else { return }
        Log.info("hotkeys: engine reset", ["reason": reason])
        cancelPeek(hideGuide: true)
        _ = apply(core.reset().filter { $0 != .hideGuide }, event: nil)
        guideWork?.cancel()
        guideWork = nil
        hud.hide(.guide)
    }

    private var coreTrigger: EngineCore.Trigger {
        config.trigger == .leftCommand ? .leftCommand : .rightCommand
    }

    private func classify(_ flags: CGEventFlags) -> (held: Bool, shift: Bool) {
        EngineCore.classify(flags, trigger: coreTrigger)
    }

    private func chainShift(_ flags: CGEventFlags) -> Bool {
        EngineCore.chainShift(flags)
    }

    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .keyDown {
            Attention.key()
        }
        let verdict = route(type: type, event: event)
        if type == .keyDown, verdict == nil {
            pressedAt[event.getIntegerValueField(.keyboardEventKeycode)]?.swallowed = true
        }
        publishQuiet()
        return verdict
    }

    package var onTakingKeys: () -> Void = {}
    private var tookKeys = false

    func publishQuiet() {
        let takesKeys = anyKeyBarVisible || !core.isIdle
        if takesKeys != tookKeys {
            tookKeys = takesKeys
            if takesKeys {
                onTakingKeys()
            }
        }
        keyQuiet.publish(.init(quiet: isQuiet && armedAt == nil && peekWork == nil && !select.holdsKeys,
                               trigger: coreTrigger, keepsShortcut: config.clipboardEnabled))
    }

    private func observeQuiet() {
        guard quietObserver == nil else { return }
        let activities = CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, activities, true, 0) { [weak self] _, _ in
            self?.publishQuiet()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        quietObserver = observer
    }

    private func strand(all: Bool = false, olderThan: TimeInterval = 5, sparing: Int64? = nil, now: Date) {
        for (keycode, press) in pressedAt where keycode != sparing {
            let ceiling = press.modifier.isEmpty ? olderThan : Self.modifierStrandSeconds
            guard all || now.timeIntervalSince(press.down) > ceiling else { continue }
            emitPress(press, keycode: keycode, hold: nil)
            pressedAt.removeValue(forKey: keycode)
        }
    }

    static let modifierStrandSeconds: TimeInterval = 60

    private func emitPress(_ press: Press, keycode: Int64, hold: Double?) {
        let record = press.keyPress(keycode: keycode, hold: hold)
        onHumanPress?(record)
        onHumanPressMatch?(record, keycode, press.stamp)
    }

    private func noteModifier(_ event: CGEvent, at: Date, stamp: Double?) {
        let keycode = event.getIntegerValueField(.keyboardEventKeycode)
        guard let modifier = Keys.modifier(for: keycode) else { return }
        if let press = pressedAt.removeValue(forKey: keycode) {
            emitPress(press, keycode: keycode, hold: press.hold(until: at, stamp: stamp))
        } else {
            strand(now: at)
            var press = Press(down: at, stamp: stamp, lens: core.state != .idle,
                              keyboardType: Int(event.getIntegerValueField(.keyboardEventKeyboardType)))
            press.modifiers = Self.modifiers(of: event.flags).subtracting(modifier)
            press.modifier = modifier
            pressedAt[keycode] = press
        }
    }

    private func route(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if Self.traceTap {
            let keycode = event.getIntegerValueField(.keyboardEventKeycode)
            Log.info("tap: type=\(type.rawValue) key=\(keycode) flags=\(String(event.flags.rawValue, radix: 16))")
        }
        if event.getIntegerValueField(.eventSourceUserData) == SystemEvents.ownMark {
            return Unmanaged.passUnretained(event)
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            recover(reason: type == .tapDisabledByTimeout ? "tap timed out" : "tap interrupted")
            let now = clock.now()
            onTapOutage?(tapSeenAt ?? now, now)
            tapSeenAt = now
            guard let tap else { return Unmanaged.passUnretained(event) }
            CGEvent.tapEnable(tap: tap, enable: true)
            Log.info("hotkeys: tap re-enabled", ["alive": CGEvent.tapIsEnabled(tap: tap)])
            return Unmanaged.passUnretained(event)
        }
        tapSeenAt = clock.now()
        lastEventSourceStateID = event.getIntegerValueField(.eventSourceStateID)
        lastEventPostingPID = event.getIntegerValueField(.eventSourceUnixProcessID)
        actingInputWasHuman = lastInputWasHuman
        if actingInputWasHuman {
            lastHumanInputAt = clock.now()
        }
        let at = EventTime.date(of: event) ?? clock.now()
        let stamp = EventTime.monotonic(of: event)
        let happened = clock.now().addingTimeInterval(-max(0, EventTime.age(of: event) ?? 0))
        if openings.isUp {
            return routeToOpening(type: type, event: event)
        }
        if let key = keyThatEndedOpening, type == .keyDown || type == .keyUp,
           Keys.name(for: event.getIntegerValueField(.keyboardEventKeycode)) == key
        {
            if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                return nil
            }
            keyThatEndedOpening = nil
        }
        if type == .flagsChanged {
            let (lodeHeld, _) = classify(event.flags)
            let doubled = coachTaps.lodeChanged(held: lodeHeld,
                                                at: happened.timeIntervalSinceReferenceDate)
            if doubled {
                disarm()
                if actingInputWasHuman {
                    onLodeDoubleTap?()
                }
            } else if coachTaps.justTapped, config.lodeTap, core.isIdle, !anyBarVisible,
                      actingInputWasHuman
            {
                arm(at: happened)
            }
            if actingInputWasHuman {
                noteModifier(event, at: at, stamp: stamp)
            }
            handleFlagsChanged(event)
            return Unmanaged.passUnretained(event)
        }
        if type == .keyUp {
            let keycode = event.getIntegerValueField(.keyboardEventKeycode)
            if let press = pressedAt.removeValue(forKey: keycode), actingInputWasHuman {
                let hold = press.hold(until: at, stamp: stamp)
                if !press.repeated {
                    onHumanKeyHold?(hold)
                }
                emitPress(press, keycode: keycode, hold: hold)
                if event.timestamp != 0 {
                    onStampJitter?(clock.now().timeIntervalSince(at))
                }
            }
            guard let key = Keys.name(for: keycode) else { return Unmanaged.passUnretained(event) }
            if key == ".", let began = draftHoldStart {
                draftHoldStart = nil
                if draft.isOpen, clock.now().timeIntervalSince(began) >= Self.draftHoldSeconds {
                    draft.releaseHold()
                }
                return nil
            }
            return dispatch(core.keyUp(key: key), event: event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }

        let armed = armedAt.map { happened.timeIntervalSince($0) < Self.armSeconds } ?? false
        disarm()
        core.lode(held: classify(event.flags).held)
        coachTaps.keyDown()
        if isPeeking {
            chainSawPeek = true
        }

        let keycode = event.getIntegerValueField(.keyboardEventKeycode)
        let named = Keys.name(for: keycode)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if !isRepeat, draftHoldStart != nil {
            draftHoldStart = nil
        }
        if stripWatch != nil, actingInputWasHuman,
           event.getIntegerValueField(.keyboardEventAutorepeat) == 0
        {
            watchHand(keycode: keycode, flags: event.flags,
                      lode: armed || classify(event.flags).held)
        }
        if actingInputWasHuman {
            let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            onHumanKey?(named == "delete", repeated, at)
            strand(sparing: repeated ? keycode : nil, now: at)
            if repeated {
                pressedAt[keycode]?.repeated = true
            } else if pressedAt[keycode] == nil {
                var press = Press(
                    down: at,
                    stamp: stamp,
                    shift: event.flags.contains(.maskShift),
                    chord: !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty,
                    lens: core.state != .idle,
                    keyboardType: Int(event.getIntegerValueField(.keyboardEventKeyboardType)),
                )
                press.modifiers = Self.modifiers(of: event.flags)
                press.armed = armed
                pressedAt[keycode] = press
                for (held, open) in pressedAt where !open.modifier.isEmpty {
                    pressedAt[held]?.struck += 1
                }
            }
        }
        if Self.traceTap, event.flags.contains([.maskCommand, .maskAlternate, .maskControl]) {
            Log.info("chord", ["keycode": keycode, "key": named ?? "?",
                               "flags": String(event.flags.rawValue, radix: 16)])
        }

        var dismissedChip = false
        if classify(event.flags).held || armed, named == "delete", core.isIdle,
           event.getIntegerValueField(.keyboardEventAutorepeat) == 0
        {
            dismissedChip = coachDelete?() == true
            if !dismissedChip {
                Log.info("lode-delete", ["acted": false, "reason": "nothing standing"])
            }
        }
        cancelPeek(hideGuide: isPeeking)
        if dismissedChip {
            return nil
        }

        guard let key = named else {
            _ = select.ghostHandleKey(key: "", held: false, flags: event.flags)
            return readsUnnamedKey(keycode, event: event) ? nil : Unmanaged.passUnretained(event)
        }
        let keepFlags = keepReads(event.flags)
        let (physicallyHeld, _) = classify(event.flags)
        let shift = keepFlags.contains(.maskShift)
        let held = physicallyHeld || armed
        if armed, key == "escape" {
            return nil
        }

        if !held, key == "tab", event.flags.contains(.maskCommand) {
            roads?.cmdTabbed(at: clock.now())
        }

        if held, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return nil
        }
        if Self.traceTap, held {
            Log.info("lode", ["key": key, "shift": shift,
                              "flags": String(event.flags.rawValue, radix: 16)])
        }

        if select.ghostHandleKey(key: key, held: held, flags: event.flags) {
            return nil
        }

        if !held, key == "v", config.clipboardEnabled,
           event.flags.contains(.maskShift), event.flags.contains(.maskCommand)
        {
            lastActivityAt = clock.now()
            clipboard.capture()
            if core.isIdle, !clipboard.history.clips.isEmpty, teaches(.keep) {
                return nil
            }
            stripClosing = "toggle"
            defer { stripClosing = nil }
            let effects = core.openPaste(world: self)
            let arrived = clock.now()
            let verdict = dispatch(effects, event: event)
            observeChain(effects, key: key, at: arrived)
            return verdict
        }
        if case .pasteDoor = core.state, !held {
            guard draft.isOpen else {
                clipDoorClosed()
                return nil
            }
            lastActivityAt = clock.now()
            let taken = draft.handleKey(key, shift: shift,
                                        command: event.flags.contains(.maskCommand),
                                        option: event.flags.contains(.maskAlternate),
                                        control: event.flags.contains(.maskControl),
                                        keycode: keycode)
            if !taken, event.flags.contains(.maskCommand) {
                _ = apply(core.leaveDoor(reason: "command"), event: nil)
            }
            return nil
        }
        if draft.isOpen, !held, !anyKeyBarVisible, !cheat.isVisible,
           core.isIdle || core.isChain
        {
            if !core.isIdle {
                _ = apply(core.reset(), event: nil); hud.hide(.guide)
            }
            if isRepeat, (key == "." && draftHoldStart != nil) || draft.justOpened(clock.now()) {
                return nil
            }
            lastActivityAt = clock.now()
            let taken = draft.handleKey(key, shift: shift,
                                        command: event.flags.contains(.maskCommand),
                                        option: event.flags.contains(.maskAlternate),
                                        control: event.flags.contains(.maskControl),
                                        keycode: keycode,
                                        repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
            return taken ? nil : Unmanaged.passUnretained(event)
        }
        let effectiveShift = core.isIdle ? shift : chainShift(keepFlags)
        if held || !core.isIdle {
            lastActivityAt = clock.now()
            if actingInputWasHuman {
                onHumanGesture?()
            }
        }

        if held, !shift, core.isIdle, !anyBarVisible, !draft.isOpen, !cheat.isVisible,
           let opening = Self.doorKeysByOpening.first(where: { $0.value == key })?.key,
           !config.disabledGestures.contains(key), teaches(opening)
        {
            return nil
        }

        select.keyFlags = keepFlags
        stripClosing = held ? "lode" : key == "escape" ? "escape" : nil
        defer { stripClosing = nil }
        pendingEntry = nil
        let effects = core.keyDown(key: key, held: held, shift: effectiveShift,
                                   command: keepFlags.contains(.maskCommand),
                                   option: keepFlags.contains(.maskAlternate),
                                   control: keepFlags.contains(.maskControl), world: self)
        let arrived = clock.now()
        let verdict = dispatch(effects, event: event)
        if armed, !physicallyHeld {
            core.lode(held: false)
        }
        observeChain(effects, key: key, at: arrived)
        return verdict
    }

    private static let inputSourceKeycodes: Set<Int64> = [102, 104]

    private func readsUnnamedKey(_ keycode: Int64, event: CGEvent) -> Bool {
        guard !Self.inputSourceKeycodes.contains(keycode), event.flags.intersection([.maskCommand, .maskControl]).isEmpty, !event.flags.contains(.maskSecondaryFn) else { return false }
        if draft.isOpen, !anyKeyBarVisible, core.isIdle {
            return draft.handleUnnamedKey(keycode, shift: event.flags.contains(.maskShift), option: event.flags.contains(.maskAlternate))
        }
        return !core.isIdle
    }

    private static let doorKeysByOpening: [Opening: String] = [.click: ";", .scroll: "`", .select: "/", .layouts: "'"]

    private func teaches(_ opening: Opening) -> Bool {
        guard actingInputWasHuman, !openings.isUp, !anyBarVisible, openingDue(opening) else { return false }
        play(opening) { [weak self] _ in
            OffTap.run {
                guard let self else { return }
                let keys = self.openings.askedForKeys
                self.enter(opening)
                if keys, let door = self.doorKeys {
                    self.doorPanel.show(door)
                    self.settleLayouts()
                }
            }
        }
        return true
    }

    package var starLanding: () -> StarLanding? {
        get { openings.landing }
        set { openings.landing = newValue }
    }

    package var openingUp: Bool {
        openings.isUp
    }

    package func play(_ opening: Opening, offered: StarMap? = nil, readsKeys: Bool = false,
                      ended: @escaping (OpeningStage.Outcome) -> Void = { _ in })
    {
        guard !openings.isUp else { return }
        resetToIdle(reason: "opening")
        dismissKeys()
        hud.hide()
        onSurfaceClaimed?()
        openingShown(opening)
        Log.info("opening", ["shows": opening.rawValue])
        openings.show(opening, map: starMap(), offered: offered, editor: config.editorEnabled,
                      readsKeys: readsKeys, icon: actions.icon(forAppNamed:))
        { [weak self] outcome in
            Log.info("opening", ["ended": opening.rawValue, "how": "\(outcome)"])
            self?.publishQuiet()
            ended(outcome)
        }
        publishQuiet()
    }

    private func enter(_ opening: Opening) {
        guard core.isIdle, !openings.isUp else { return }
        let effects: [EngineEffect]
        if let key = Self.doorKeysByOpening[opening] {
            effects = core.keyDown(key: key, held: true, shift: false, command: false, option: false, control: false,
                                   world: self)
            core.lode(held: false)
            observeChain(effects, key: key, at: clock.now())
        } else if opening == .keep {
            effects = core.openPaste(world: self)
            observeChain(effects, key: "v", at: clock.now())
        } else {
            return
        }
        lastActivityAt = clock.now()
        _ = dispatch(effects, event: nil)
    }

    private func routeToOpening(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let (held, _) = classify(event.flags)
        let name = Keys.name(for: event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .flagsChanged:
            core.lode(held: held)
            openings.take(.star(down: held))
            return Unmanaged.passUnretained(event)
        case .keyDown:
            guard let name else { return Unmanaged.passUnretained(event) }
            openings.take(.key(name, star: held, shift: event.flags.contains(.maskShift),
                               command: event.flags.contains(.maskCommand),
                               repeated: event.getIntegerValueField(.keyboardEventAutorepeat) != 0))
            keyThatEndedOpening = openings.isUp ? nil : name
            return nil
        case .keyUp:
            name.map { openings.take(.up($0)) }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private static func verb(for effect: EngineEffect) -> String? {
        switch effect {
        case .showSearcher, .openWindowChooser: "launcher"
        case .showWebBar: "web"
        case .showCommandsBar: "menu"
        case .showDraft: "draft"
        case .enterPaste: "clipboard"
        case .enterScroll: "scroll"
        case .toggleCheat: "cheat"
        case .summonGraph: "graph"
        case .indexJump, .reorder: "index"
        case .showLetters: "letters"
        case .showGuide(kind: .breath, _, _, _): "layouts"
        case .maximizeFocused: "maximize"
        case .flipOrientation: "orientation"
        case .undoLayout, .redoLayout: "undo"
        case .moveDisplay: "displays"
        default: nil
        }
    }

    private func observeChain(_ effects: [EngineEffect], key: String, at now: Date) {
        guard let observations else { return }
        let completed = effects.contains {
            if case .summonGraph = $0 {
                return true
            }
            return false
        }
        for effect in effects {
            if let verb = Self.verb(for: effect) {
                observations.verbUsed(verb, at: now)
            }
            if case .summonGraph(_, beside: true, _) = effect {
                observations.verbUsed("beside", at: now)
            }
            switch effect {
            case let .summonGraph(letters, _, _):
                chainStamps.append(now)
                var gaps: [TimeInterval] = []
                for (index, stamp) in chainStamps.enumerated() where index > 0 {
                    gaps.append(stamp.timeIntervalSince(chainStamps[index - 1]))
                }
                if chainStamps.count < 2 {
                    Log.info("observations", ["untimed-chain-keys": letters.count,
                                              "stamps": chainStamps.count])
                }
                observations.chainCompleted(letters, gaps: gaps, peeked: chainSawPeek, at: now)
                chainStamps = []
                chainLetters = []
                chainSawPeek = false
            case let .showGuide(kind, letters, _, note):
                guard kind == .graph else { continue }
                if note != nil {
                    observations.wrongKey(after: chainLetters, pressed: key, at: now)
                } else if letters.count > chainLetters.count {
                    chainStamps.append(now)
                }
                chainLetters = letters
            case .hideGuide:
                if !completed, !chainLetters.isEmpty {
                    let hover = chainStamps.last.map { now.timeIntervalSince($0) } ?? 0
                    observations.chainAbandoned(chainLetters, hover: hover, at: now)
                    guideFade.stumbled(prefix: chainLetters, at: now)
                }
                if !completed {
                    chainStamps = []; chainLetters = []; chainSawPeek = false
                }
            default:
                continue
            }
        }
    }

    private static func mutatesWindows(_ effect: EngineEffect) -> Bool {
        switch effect {
        case .summonGraph, .maximizeFocused, .indexJump, .reorder,
             .moveDisplay, .flipOrientation, .undoLayout, .redoLayout:
            true
        default:
            false
        }
    }

    private func dispatch(_ effects: [EngineEffect], event: CGEvent?) -> Unmanaged<CGEvent>? {
        let deferred = effects.filter(Self.mutatesWindows)
        guard !deferred.isEmpty else { return apply(effects, event: event) }
        let immediate = effects.filter { !Self.mutatesWindows($0) }
        let verdict = apply(immediate, event: event)
        let human = lastInputWasHuman
        DispatchQueue.main.async { [weak self] in
            self?.actingInputWasHuman = human
            _ = self?.apply(deferred, event: nil)
        }
        return verdict
    }

    private var pendingEntry: (() -> Void)?
    private var applyDepth = 0

    private func showLamp() {
        let lit = !core.isIdle
        guard lit != lampLit else { return }
        lampLit = lit
        onChainActive?(lit)
    }

    private func runPendingEntry() {
        guard let entry = pendingEntry else { return }
        pendingEntry = nil
        entry()
    }

    private var settingsScope: String? {
        if draft.isOpen {
            return "Speak"
        }
        if strip.isVisible {
            return "Keep"
        }
        if case .hints = core.state, select.door == .editor {
            return "Write"
        }
        if let chip = chipScope() {
            return chip
        }
        if webBar.isVisible {
            return "Routing"
        }
        if searcher.isVisible {
            return "Switch"
        }
        if commandsBar.isVisible {
            return "Operate"
        }
        return nil
    }

    private func recordStripSession() {
        guard let session = stripSession else { return }
        stripSession = nil
        let closing = stripClosing
        stripClosing = nil
        guard observations != nil else { return }
        let now = clock.now()
        var ended = now
        if session.outcome?.row == "bring", session.outcome?.action == "acted",
           let turned = session.handedToBringAt
        {
            ended = turned
        }
        let action = session.outcome?.action ?? "abandoned"
        let record = StripRecord(
            app: NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown",
            action: action,
            source: session.outcome?.source, row: session.outcome?.row,
            rank: session.outcome?.rank, typed: session.typed,
            seconds: ended.timeIntervalSince(session.openedAt),
            firstKey: session.firstKeyAt.map { $0.timeIntervalSince(session.openedAt) },
            matches: session.matches, visible: session.visible,
            recents: session.recents, depth: session.depth,
            closed: action == "pasted" || action == "acted" ? nil : (closing ?? "other"),
            at: now,
        )
        endStripWatch(after: nil)
        let pasted = action == "pasted"
        let seconds = pasted ? Self.watchSecondsAfterPaste : Self.watchSecondsAfterNothing
        let expiry = DispatchWorkItem { [weak self] in self?.endStripWatch(after: nil) }
        stripWatch = StripWatch(record: record, pasted: pasted,
                                until: now.addingTimeInterval(seconds), expiry: expiry)
        clock.after(seconds, expiry)
    }

    private func endStripWatch(after: String?) {
        guard let watch = stripWatch else { return }
        stripWatch = nil
        watch.expiry.cancel()
        let record = watch.record
        observations?.pasted(
            app: record.app, action: record.action, source: record.source, row: record.row,
            rank: record.rank, typed: record.typed, seconds: record.seconds,
            firstKey: record.firstKey, matches: record.matches, visible: record.visible,
            recents: record.recents, depth: record.depth,
            closed: record.closed, after: after, at: record.at,
        )
    }

    func settleStripWatch() {
        endStripWatch(after: nil)
    }

    static func nextWord(key: String?, flags: CGEventFlags, lode: Bool,
                         pasted: Bool, keepOpens: Bool) -> String
    {
        guard !lode, let key else { return "typed" }
        let held = flags.intersection([.maskShift, .maskCommand, .maskAlternate, .maskControl])
        let command: CGEventFlags = .maskCommand
        switch key {
        case "v":
            if held == command || held == [.maskCommand, .maskShift, .maskAlternate] {
                return "paste"
            }
            if held == [.maskCommand, .maskShift], keepOpens {
                return "reopen"
            }
        case "c", "x":
            if held == command {
                return "copy"
            }
        case "z":
            if held == command, pasted {
                return "undo"
            }
        default:
            break
        }
        return "typed"
    }

    private func watchHand(keycode: Int64, flags: CGEventFlags, lode: Bool) {
        guard let watch = stripWatch else { return }
        guard clock.now() < watch.until else { endStripWatch(after: nil); return }
        endStripWatch(after: Self.nextWord(
            key: Keys.name(for: keycode), flags: flags, lode: lode,
            pasted: watch.pasted, keepOpens: config.clipboardEnabled,
        ))
    }

    private func apply(_ effects: [EngineEffect], event: CGEvent?) -> Unmanaged<CGEvent>? {
        applyDepth += 1
        defer {
            applyDepth -= 1
            if applyDepth == 0 {
                runPendingEntry()
                showLamp()
                settleDoorPanel()
            }
        }
        let scopeAtKey = effects.contains(where: {
            if case .openSettings = $0 { return true }
            return false
        }) ? settingsScope : nil
        var pass = false
        for effect in effects {
            if effect.claimsSurface {
                onSurfaceClaimed?()
            }
            switch effect {
            case .passThrough:
                pass = true
            case .enterPaste:
                if returningToKeep {
                    returningToKeep = false
                    if stripSession == nil {
                        stripSession = StripSession(openedAt: clock.now())
                    }
                    renderStrip()
                    break
                }
                endStripWatch(after: "reopen")
                stripSession = StripSession(openedAt: clock.now())
                carriedIntoKeep = (event?.flags ?? CGEventSource.flagsState(.combinedSessionState))
                    .intersection([.maskShift, .maskCommand, .maskAlternate, .maskControl])
                let began = ContinuousClock.now
                renderStrip()
                recordCaretCover()
                observations?.latency(surface: "strip",
                                      seconds: began.secondsElapsed)
                walkSignal?(.clipboardOpened)
            case .exitPaste:
                if case .bring = core.state {
                    stripSession?.handedToBringAt = clock.now()
                } else {
                    recordStripSession()
                }
                pasteQuery = nil
                panelClip = nil
                imageDoorClip = nil
                saveClip = nil
                saveName = ""
                pasteSource = nil
                sourceTyped = nil
                naming = nil
                heldOverStrip = .none
                imageDoor.hide()
                if case .bring = core.state {} else {
                    carriedIntoKeep = []
                    stopWatchingClicks()
                    strip.hide()
                }
                clipboard.history.pruneGoneFilesSoon()
            case let .bringType(text):
                bringQuery += text
                renderBring()
            case .bringPaste:
                let pasted = Clipboard.pastedQuery(SystemEvents.pasteboard.string(forType: .string) ?? "")
                guard !pasted.isEmpty else { break }
                bringQuery += pasted
                renderBring()
            case let .bringDelete(scope):
                switch scope {
                case .character: bringQuery = String(bringQuery.dropLast())
                case .word: bringQuery = Clipboard.droppingLastWord(bringQuery)
                case .all: bringQuery = ""
                }
                renderBring()
            case let .bringPick(label, line):
                let index = ClipboardStrip.labels.firstIndex(of: label) ?? 0
                landBring(strip.shownBring.indices.contains(index) ? strip.shownBring[index] : nil,
                          line: line, rank: index)
            case let .bringCommit(line):
                landBring(strip.shownBring.first, line: line, rank: 0)
            case .bringSourceShow:
                bringSourceTyped = ""
                bringSourceSelection = 0
                renderBring()
            case let .bringSourceType(text):
                bringSourceTyped = (bringSourceTyped ?? "") + text
                bringSourceSelection = 0
                renderBring()
            case let .bringSourceDelete(scope):
                let typed = bringSourceTyped ?? ""
                switch scope {
                case .character: bringSourceTyped = String(typed.dropLast())
                case .word: bringSourceTyped = Clipboard.droppingLastWord(typed)
                case .all: bringSourceTyped = ""
                }
                bringSourceSelection = 0
                renderBring()
            case let .bringSourceMove(delta):
                bringSourceSelection = max(0, min(bringSourceRows().count - 1, bringSourceSelection + delta))
                renderBring()
            case .bringSourcePick:
                let rows = bringSourceRows()
                if rows.indices.contains(bringSourceSelection) {
                    let chosen = rows[bringSourceSelection].name
                    bringSource = chosen == Self.allApps ? nil : chosen
                }
                bringSourceTyped = nil
                renderBring()
            case .bringSourceClose:
                bringSourceTyped = nil
                renderBring()
            case .exitBring:
                if let bringOpenedAt {
                    Log.info("bring", ["seconds": Int(bringOpenedAt.secondsElapsed * 10) / 10,
                                       "windows": bringReader.windows.count, "typed": bringQuery.count])
                }
                bringOpenedAt = nil
                bringReader.stop()
                bringIndex = nil
                bringFound = nil
                bringQuery = ""
                bringSource = nil
                bringSourceTyped = nil
                heldOverStrip = .none
                if case .paste = core.state {
                    returningToKeep = true
                } else {
                    recordStripSession()
                    carriedIntoKeep = []
                    stopWatchingClicks()
                    strip.hide()
                }
            case let .pasteRecent(label, action):
                noteStripKey()
                let index = ClipboardStrip.labels.firstIndex(of: label)
                let clip = index.flatMap { index in
                    strip.shownRecents.indices.contains(index) ? strip.shownRecents[index] : nil
                }
                actOnClip(clip, action: action,
                          source: pasteQuery == nil ? "label" : "search", rank: index)
            case let .pastePinned(slot, action):
                noteStripKey()
                actOnClip(strip.shownPins[slot], action: action, source: "pin", rank: slot)
            case .pasteSearchBegin:
                noteStripKey()
                pasteQuery = ""
                pasteSelection = 0
                renderStrip()
            case let .pasteSearchType(text):
                noteStripKey()
                stripSession?.typed += text.count
                pasteQuery = (pasteQuery ?? "") + text
                pasteSelection = 0
                renderStrip()
            case .pasteSearchPaste:
                noteStripKey()
                let pasted = Clipboard.pastedQuery(
                    SystemEvents.pasteboard.string(forType: .string) ?? "",
                )
                guard !pasted.isEmpty else { break }
                stripSession?.typed += pasted.count
                pasteQuery = (pasteQuery ?? "") + pasted
                pasteSelection = 0
                renderStrip()
            case .selectPaste:
                select.paste(SystemEvents.pasteboard.string(forType: .string) ?? "")
            case let .pasteSearchDelete(scope):
                noteStripKey()
                let query = pasteQuery ?? ""
                switch scope {
                case .character: pasteQuery = String(query.dropLast())
                case .word: pasteQuery = Clipboard.droppingLastWord(query)
                case .all: pasteQuery = ""
                }
                pasteSelection = 0
                renderStrip()
            case let .pasteSearchMove(delta):
                noteStripKey()
                pasteSelection = max(0, min(strip.shownRecents.count - 1, pasteSelection + delta))
                renderStrip()
            case let .pasteSearchCommit(action):
                noteStripKey()
                let target = strip.shownRecents.indices.contains(pasteSelection)
                    ? strip.shownRecents[pasteSelection] : nil
                actOnClip(target, action: action, source: "search", rank: pasteSelection)
            case .pastePanelShow:
                noteStripKey()
                showClipPanel()
            case .pastePanelDismiss:
                panelClip = nil
                if case .paste = core.state {
                    renderStrip()
                }
            case let .pastePanelAct(panelAction):
                performPanel(panelAction)
            case let .pasteDoorClose(reason):
                draft.cancel(reason: reason)
            case .pasteImageShow:
                noteStripKey()
                if let clip = panelClip {
                    openImageDoor(clip)
                } else {
                    imageDoorClosed()
                }
            case let .pasteImageClose(reason):
                closeImageDoor(reason: reason)
            case let .pasteImageMove(key, fast):
                imageDoor.move(key, fast: fast)
            case let .pasteImageZoom(zoomIn):
                imageDoor.zoom(in: zoomIn)
            case .pasteSourceShow:
                noteStripKey()
                sourceTyped = ""
                sourceSelection = 0
                renderStrip()
            case let .pasteSourceType(text):
                noteStripKey()
                sourceTyped = (sourceTyped ?? "") + text
                sourceSelection = 0
                renderStrip()
            case let .pasteSourceDelete(scope):
                noteStripKey()
                let typed = sourceTyped ?? ""
                switch scope {
                case .character: sourceTyped = String(typed.dropLast())
                case .word: sourceTyped = Clipboard.droppingLastWord(typed)
                case .all: sourceTyped = ""
                }
                sourceSelection = 0
                renderStrip()
            case let .pasteSourceMove(delta):
                noteStripKey()
                let count = sourceRows().count
                sourceSelection = max(0, min(count - 1, sourceSelection + delta))
                renderStrip()
            case .pasteSourcePick:
                noteStripKey()
                let rows = sourceRows()
                if rows.indices.contains(sourceSelection) {
                    let chosen = rows[sourceSelection].name
                    pasteSource = chosen == Self.allApps ? nil : chosen
                }
                sourceTyped = nil
                if pasteQuery == nil {
                    pasteQuery = ""
                }
                pasteSelection = 0
                renderStrip()
            case .pasteSourceClose:
                sourceTyped = nil
                if case .paste = core.state {
                    renderStrip()
                }
            case let .pasteNameBegin(fresh):
                beginNaming(fresh: fresh)
            case let .pasteNameType(text):
                noteStripKey()
                guard var current = naming else { break }
                current.text = current.selected ? text : current.text + text
                current.selected = false
                naming = current
                renderStrip()
            case .pasteNamePaste:
                noteStripKey()
                guard var current = naming else { break }
                let pasted = Clipboard.pastedQuery(SystemEvents.pasteboard.string(forType: .string) ?? "")
                guard !pasted.isEmpty else { break }
                current.text = current.selected ? pasted : current.text + pasted
                current.selected = false
                naming = current
                renderStrip()
            case let .pasteNameDelete(scope):
                noteStripKey()
                guard var current = naming else { break }
                switch scope {
                case .character: current.text = current.selected ? "" : String(current.text.dropLast())
                case .word: current.text = current.selected ? "" : Clipboard.droppingLastWord(current.text)
                case .all: current.text = ""
                }
                current.selected = false
                naming = current
                renderStrip()
            case let .pasteNameMove(slot):
                noteStripKey()
                guard var current = naming else { break }
                if current.placed {
                    clipboard.history.move(current.id, to: slot)
                } else {
                    clipboard.history.place(current.id, at: slot)
                    current.placed = true
                    naming = current
                }
                renderStrip()
            case .pasteNameCommit:
                commitNaming()
            case .pasteNameCancel:
                cancelNaming()
            case .pasteSaveBegin:
                beginSave()
            case let .pasteSaveType(text):
                noteStripKey()
                stripSession?.typed += text.count
                saveName += text
                renderStrip()
            case .pasteSavePaste:
                noteStripKey()
                let pasted = Clipboard.pastedQuery(
                    SystemEvents.pasteboard.string(forType: .string) ?? "",
                )
                guard !pasted.isEmpty else { break }
                stripSession?.typed += pasted.count
                saveName += pasted
                renderStrip()
            case let .pasteSaveDelete(scope):
                noteStripKey()
                switch scope {
                case .character: saveName = String(saveName.dropLast())
                case .word: saveName = Clipboard.droppingLastWord(saveName)
                case .all: saveName = ""
                }
                renderStrip()
            case .pasteSaveCommit:
                noteStripKey()
                commitSave()
            case .pasteSaveEnd:
                endSave()
            case .exitHints:
                select.exit()
                walkSignal?(.hintsEnded)
            case .exitSelect:
                select.exit()
                walkSignal?(.selectEnded)
            case .selectBackspace:
                select.backspace()
            case .hintBackspace:
                select.backspace()
            case .hintRescan:
                select.rescanClick()
            case .dismissCheat:
                dismissKeys()
            case .openSettings:
                onOpenSettings?(scopeAtKey)
            case .askEditor:
                onAskEditor()
            case .toggleCheat:
                toggleKeys()
                walkSignal?(.cheatOpened)
            case .hideBars:
                hideBars()
            case .showSearcher:
                searcher.show()
            case .showWebBar:
                webBar.config = config
                webBar.show()
                walkSignal?(.webBarOpened)
            case .showCommandsBar:
                commandsBar.show()
                walkSignal?(.commandsOpened)
            case let .showDraft(door):
                draft.open(door: door)
                if door == .speak, actingInputWasHuman {
                    draftHoldStart = clock.now()
                }
                walkSignal?(.draftOpened)
            case let .draftPosture(door):
                draft.posture(door: door)
            case .openWindowChooser:
                if let app = actions.focusedAppInfo() {
                    searcher.showWindowChooser(pid: app.pid, appName: app.name)
                }
            case let .offerLetter(free):
                searcher.showLetter(free, opens: true) {}
            case .showLetters:
                letters.show()
                walkSignal?(.lettersOpened)
            case let .maximizeFocused(beside):
                actions.maximizeFocused(beside: beside)
            case .enterScroll:
                runPendingEntry()
                watchScrollInterrupts()
            case .scrollGuide:
                showScrollPill()
            case let .scrollExit(reason):
                select.clearAimMark()
                stopWatchingScrollInterrupts()
                scroller.exit(reason: reason)
                pill.hide()
                walkSignal?(.scrollEnded)
            case let .scrollDirectionDown(key, fast):
                scroller.directionKeyDown(key, fast: fast)
            case let .scrollDirectionUp(key):
                scroller.directionKeyUp(key)
            case let .scrollHalfPage(down):
                scroller.page(down: down, fraction: 0.5)
            case let .scrollFullPage(down):
                scroller.page(down: down, fraction: 1)
            case .scrollTapG:
                scroller.tapG()
            case .scrollToBottom:
                scroller.toEnd(bottom: true)
            case let .scrollToSide(left):
                scroller.toSide(left: left)
            case .scrollCancelPendingG:
                scroller.cancelPendingG()
            case .scrollAimEnd:
                select.exit()
            case .flipOrientation:
                actions.flipOrientation()
            case .undoLayout:
                actions.undoLayout()
            case .redoLayout:
                actions.redoLayout()
            case let .indexJump(digit):
                actions.indexJump(digit)
                walkSignal?(.placeJumped)
            case let .reorder(digit):
                actions.reorderFocused(toDigit: digit)
            case let .moveDisplay(direction, beside):
                actions.moveFocusedDisplay(direction: direction, beside: beside)
            case let .summonGraph(letters, beside, phrase):
                if case let .leaf(target) = config.graph.resolve(letters) {
                    if phrase.joins {
                        observations?.verbUsed("chord", at: clock.now())
                        Log.info("chord", ["letters": letters.joined()])
                    }
                    actions.summon(target, beside: beside, via: .graph, phrase: phrase)
                    walkSignal?(.graphSummon)
                    if beside {
                        walkSignal?(.besideSummon)
                    }
                }
            case let .flash(text):
                hud.flash(text)
            case let .showGuide(kind, letters, deleting, note):
                guideWork?.cancel()
                guideWork = nil
                if kind == .breath, letters.isEmpty {
                    walkSignal?(.layoutsOpened)
                }
                if note != nil, kind == .graph {
                    guideFade.stumbled(prefix: letters, at: clock.now())
                }
                let delay = guideDelay(kind: kind, letters: letters,
                                       deleting: deleting, note: note)
                if delay <= 0 {
                    showGuide(kind: kind, letters: letters, deleting: deleting, note: note)
                } else {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        guideWork = nil
                        guard case let .chain(k, l, d) = core.state,
                              k == kind, l == letters, d == deleting else { return }
                        showGuide(kind: kind, letters: letters,
                                  deleting: deleting, note: note)
                    }
                    guideWork = work
                    clock.after(delay, work)
                }
            case .hideGuide:
                guideWork?.cancel()
                guideWork = nil
                hud.hide(.guide)
            }
        }
        return pass ? event.map { Unmanaged.passUnretained($0) } : nil
    }

    private func handleFlagsChanged(_ event: CGEvent) {
        let (held, _) = classify(event.flags)
        let keycode = event.getIntegerValueField(.keyboardEventKeycode)
        let freshHold = LodePhase.isFreshHold(from: core.lode, held: held,
                                              shiftChanged: Keys.modifier(for: keycode) == .shift)
        core.lode(held: held)
        if freshHold {
            disarm()
            if actingInputWasHuman {
                onLodePress?()
            }
        }
        if case .scroll = core.state {
            scroller.shiftChanged(event.flags.contains(.maskShift))
        }
        let keepFlags = keepReads(event.flags)
        if case .bring = core.state, !held {
            let next: ClipboardStrip.Held = keepFlags.contains(.maskShift) ? .shift : .none
            if next != heldOverStrip {
                heldOverStrip = next
                renderBring()
            }
        }
        if !held, Self.isKeepState(core.state) {
            let flags = keepFlags
            let next: ClipboardStrip.Held = flags.contains(.maskControl) ? .control
                : flags.contains(.maskAlternate) ? .option
                : flags.contains(.maskShift) && !flags.contains(.maskCommand) ? .shift : .none
            if next != heldOverStrip {
                heldOverStrip = next
                renderStrip()
            }
        }
        guard core.isIdle else {
            let chaining = if case .chain = core.state {
                true
            } else {
                false
            }
            if freshHold, !chaining {
                chainStamps = []
                chainLetters = []
                chainSawPeek = false
            }
            return
        }
        if held {
            if freshHold {
                chainStamps = [clock.now()]
                chainLetters = []
                chainSawPeek = false
            }
            guard peekWork == nil, !isPeeking, !anyBarVisible else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self, core.isIdle, !self.anyBarVisible else { return }
                isPeeking = true
                lastActivityAt = clock.now()
                onSurfaceClaimed?()
                hud.showMap(starMap())
                badges.show(actions.indexBadgeItems())
            }
            peekWork = work
            clock.after(Self.mapWait, work)
        } else {
            cancelPeek(hideGuide: isPeeking)
        }
    }

    static let mapWait: TimeInterval = 0.45

    var displayCount: () -> Int = { Screens.all.count }

    package func starMap() -> StarMap {
        var names = StarMap.names(disabled: config.disabledGestures, editor: config.editorEnabled)
        names.merge(StarMap.windowPlaces(actions.placedApps(), disabled: config.disabledGestures)) { kept, _ in kept }
        names.merge(StarMap.displayPlaces(displayCount(), disabled: config.disabledGestures)) { kept, _ in kept }
        var apps: [String: [StarMap.App]] = [:]
        for (chain, target) in config.graph.leaves() {
            apps[chain[0], default: []].append(StarMap.App(target, icon: icon(for: target)))
        }
        return StarMap(names: names, apps: apps, trigger: config.trigger, keep: config.clipboardEnabled)
    }

    private func icon(for target: GraphTarget) -> NSImage? {
        switch target {
        case let .app(name): actions.icon(forAppNamed: name)
        case let .browserProfile(profile): actions.icon(forAppNamed: profile.browser.appName)
        }
    }

    private func cancelPeek(hideGuide: Bool) {
        peekWork?.cancel()
        peekWork = nil
        if isPeeking {
            isPeeking = false
            badges.hide()
            if hideGuide {
                hud.hide(.guide)
            }
        }
    }

    private func arm(at tapped: Date) {
        armedAt = tapped
        armExpiry?.cancel()
        let expire = DispatchWorkItem { [weak self] in self?.disarm() }
        armExpiry = expire
        clock.after(max(0, Self.armSeconds - clock.now().timeIntervalSince(tapped)), expire)
    }

    private func disarm() {
        guard armedAt != nil else { return }
        armedAt = nil
        armExpiry?.cancel()
        armExpiry = nil
    }

    private var scrollClickMonitor: Any?
    private var scrollWheelMonitor: Any?

    private func watchScrollInterrupts() {
        if scrollClickMonitor == nil {
            scrollClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            ) { [weak self] _ in
                DispatchQueue.main.async { self?.pointerInterrupted(.click) }
            }
        }
        if scrollWheelMonitor == nil {
            scrollWheelMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) {
                [weak self] event in
                guard let cg = event.cgEvent, Coach.isHumanOrigin(
                    sourceStateID: cg.getIntegerValueField(.eventSourceStateID),
                    postingPID: cg.getIntegerValueField(.eventSourceUnixProcessID),
                ) else { return }
                DispatchQueue.main.async { self?.pointerInterrupted(.wheel) }
            }
        }
    }

    private func stopWatchingScrollInterrupts() {
        if let scrollClickMonitor {
            NSEvent.removeMonitor(scrollClickMonitor)
        }
        if let scrollWheelMonitor {
            NSEvent.removeMonitor(scrollWheelMonitor)
        }
        scrollClickMonitor = nil
        scrollWheelMonitor = nil
    }

    func pointerInterrupted(_ reason: ScrollExit) {
        _ = apply(core.leaveScroll(reason: reason), event: nil)
    }

    private func showScrollPill() {
        pill.show(ModePill.State(mode: .scroll, app: scroller.appName, icon: scroller.appIcon,
                                 listening: false, text: scroller.aimLabel.map { String($0.prefix(24)) }))
    }

    func cheatSections(for state: EngineCore.State) -> [CheatSheet.Section] {
        let leaving = GuideRow(key: "esc", label: "Close · any other star key works from here")
        switch state {
        case .scroll:
            return [.init(header: "Scroll", rows: [
                GuideRow(key: "J K", label: "Down · up · ⇧ three times the distance"),
                GuideRow(key: "H L", label: "Left · right · ⇧ three times the distance"),
                GuideRow(key: "D U", label: "Half a page down · up · ⇧ a whole page"),
                GuideRow(key: "G G", label: "Top · ⇧G bottom"),
                GuideRow(key: "0 $", label: "Left edge · right edge"),
                GuideRow(key: "/", label: "Aim: type a word you can see, the wheel follows"),
                GuideRow(key: "?", label: "This sheet"),
                leaving,
            ])]
        case .scrollAim:
            return [.init(header: "Aim", rows: [
                GuideRow(key: "a…z", label: "Type a word you can see · a unique match lands on its own"),
                GuideRow(key: "⏎", label: "Land on the best match · ⌥ and a letter another"),
                GuideRow(key: "⌫", label: "Back one letter"),
                GuideRow(key: "⌘V", label: "Search for what the pasteboard says"),
                GuideRow(key: "?", label: "This sheet"),
                GuideRow(key: "esc", label: "Leave scroll"),
            ])]
        case .hints where select.door == .editor:
            return [.init(header: "Editor", rows: [
                GuideRow(key: "⏎", label: "Fix every mark"),
                GuideRow(key: "a…z", label: "Fix the mark with this letter"),
                GuideRow(key: "⇧A…Z", label: "Leave it as written"),
                GuideRow(key: "⌥A…Z", label: "Learn the word"),
                GuideRow(key: "⌫", label: "Back one letter"),
                GuideRow(key: "?", label: "This sheet"),
                leaving,
            ])]
        case .hints:
            return [.init(header: "Click", rows: [
                GuideRow(key: "A…Z", label: "Click what wears that letter"),
                GuideRow(key: "⇧A…Z", label: "Click it and stay for another"),
                GuideRow(key: "⌃A…Z", label: "Right click it"),
                GuideRow(key: "⌘A…Z", label: "Command click it: a link opens in a new tab"),
                GuideRow(key: "/", label: "Search for a word · ⏎ clicks the best match · ⌥ and a letter another"),
                GuideRow(key: "⌫", label: "Back one letter"),
                GuideRow(key: "⌘V", label: "Search for what the pasteboard says"),
                GuideRow(key: "?", label: "This sheet"),
                leaving,
            ])]
        case let .paste(searching) where !searching:
            return [.init(header: "Keep", rows: [
                GuideRow(key: "⏎", label: "Paste the lit card, the latest"),
                GuideRow(key: "J…A", label: "Paste the card over that key · ⇧ as copied · ⌃ its reading"),
                GuideRow(key: "1…4", label: "Paste the keepsake in that place"),
                GuideRow(key: "⌘J…A", label: "The card's actions: keep, edit, delete, save"),
                GuideRow(key: "/", label: "Search the cards · ⌥ and a letter pastes a match · ⏎ the best"),
                GuideRow(key: "⇥", label: "Only the cards from one app"),
                GuideRow(key: "=", label: "Text from your other windows"),
                GuideRow(key: "E", label: "Open a text card in the draft · an image across the display"),
                GuideRow(key: "?", label: "This sheet"),
                GuideRow(key: "esc", label: "Close Keep"),
            ])]
        case .bring:
            return [.init(header: "Bring", rows: [
                GuideRow(key: "a…z", label: "Type what you saw in another window"),
                GuideRow(key: "⏎", label: "Bring the best match to where you are typing · ⇧ the whole line"),
                GuideRow(key: "⌥J…A", label: "Bring that card's match · ⌥⇧ its whole line"),
                GuideRow(key: "⇥", label: "Only the windows of one app"),
                GuideRow(key: "?", label: "This sheet"),
                GuideRow(key: "esc", label: "Back to Keep"),
            ])]
        case .select:
            return [.init(header: "Select", rows: [
                GuideRow(key: "a…z", label: "Type what you see · a unique match anchors on its own"),
                GuideRow(key: "⏎", label: "Start at the best match · again for the far end"),
                GuideRow(key: "⌥A…Z", label: "Take another match"),
                GuideRow(key: "⌘C", label: "Take the anchored word and leave"),
                GuideRow(key: "⌫", label: "Back one letter"),
                GuideRow(key: "⌘V", label: "Search for what the pasteboard says"),
                GuideRow(key: "?", label: "This sheet"),
                leaving,
            ])]
        default:
            return cheatSections()
        }
    }

    private func guideDelay(kind: ChainKind, letters: [String],
                            deleting: Bool, note: String?) -> TimeInterval
    {
        if kind == .breath {
            return note != nil || deleting || chainSawPeek || hud.owner == .guide ? 0 : Self.mapWait
        }
        guard note == nil, !deleting, config.guideFade,
              hud.owner != .guide, let observations,
              case let .deeper(node) = config.graph.resolve(letters) else { return 0 }
        let leaves = node.leaves().map { letters + $0.chain }
        return guideFade.delay(prefix: letters, leaves: leaves,
                               observations: observations.observations, now: clock.now())
    }

    private func showGuide(kind: ChainKind, letters: [String], deleting: Bool, note: String?) {
        let typed = letters
        switch kind {
        case .graph:
            var rows: [GuideRow] = []
            if case let .deeper(node) = config.graph.resolve(letters) {
                rows = actions.graphGuideRows(node)
            } else if letters.isEmpty {
                rows = actions.graphGuideRows(config.graph)
            }
            hud.showGuide(keys: ["lode"] + typed, rows: rows, footer: note)
        case .breath:
            let saved = actions.savedLayouts()
            let map = StarMap.layouts(saved, after: letters, deleting: deleting, trigger: config.trigger,
                                      icon: actions.icon(forAppNamed:))
            hud.showLayouts(map, sentence: StarMap.layoutsSentence(any: !saved.isEmpty, after: letters, deleting: deleting, note: note),
                            clear: doorPanel.frame)
        }
    }

    private func settleLayouts() {
        guard case let .chain(.breath, letters, deleting) = core.state else { return }
        showGuide(kind: .breath, letters: letters, deleting: deleting, note: nil)
    }

    private func cheatSections() -> [CheatSheet.Section] {
        let disabled = Set(Gestures.roster
            .filter { !$0.keys.isEmpty && Set($0.keys).isSubset(of: config.disabledGestures) }
            .map(\.name))
        let dormant = observations.map {
            Dictionary(uniqueKeysWithValues: Advisor.dormantGestures(
                $0.observations, disabled: disabled, now: clock.now(),
            ).map { ($0.name, $0.days) })
        } ?? [:]
        return Self.everyKey(disabled: disabled, dormant: dormant, editor: config.editorEnabled,
                             apps: actions.graphCheatRows(config.graph, prefix: []), layouts: actions.breathGuide(prefix: ""))
    }

    static func everyKey(disabled: Set<String> = [], dormant: [String: Int] = [:], editor: Bool = true,
                         apps: [GuideRow], layouts: [GuideRow] = []) -> [CheatSheet.Section]
    {
        func row(_ key: String, _ label: String, _ detail: String? = nil, gesture: String? = nil) -> GuideRow? {
            guard let gesture else { return GuideRow(key: key, label: label, detail: detail) }
            guard !disabled.contains(gesture) else { return nil }
            guard let days = dormant[gesture] else { return GuideRow(key: key, label: label, detail: detail) }
            return GuideRow(key: key, label: label + " · not used in \(days) days",
                            dimmed: true)
        }
        let star = [
            row("␣", "Launcher", "Open any app", gesture: "launcher"),
            row("⏎", "Ask", "Links, sites, and search", gesture: "web-bar"),
            row(".", "Speak", "Talk, then Return pastes it", gesture: "draft"),
            row("⇧.", "Rewrite", "Edit the text already there", gesture: "draft"),
            row(";", "Click", "Press the letter on a button", gesture: "hints"),
            row("/", "Select", "Copy text by typing it", gesture: "select"),
            row("`", "Scroll", "Hold J or K", gesture: "scroll"),
            editor ? row("⇥", "Editor", "Fix what is underlined") : nil,
            row("-", "Commands", "What this app can do", gesture: "commands"),
            row("=", "Letters", "Choose what each one opens", gesture: "graph"),
            row("'", "Layouts", "Open one, or save this one", gesture: "breaths"),
            row(",", "Settings", "Everything you can change", gesture: "settings"),
            row("?", "Every key", "Wherever you are"),
        ]
        let windows = [
            row("1…9", "Go to", "The window in that place", gesture: "index-jump"),
            row("⇧1…9", "Move", "This window to that place", gesture: "index-jump"),
            row("0", "Fill", "The display with this window", gesture: "maximize"),
            row("⇧A…Z", "Beside", "Open an app next to this one"),
            row("\\", "Flip", "Columns into rows, and back", gesture: "flip-orientation"),
            row("[ ]", "Display", "Move this window to another", gesture: "display-move"),
            row("← →", "Undo, redo", "The last window change", gesture: "layout-undo"),
            row("⇧⇥", "Windows", "The others of this app"),
        ]
        let anywhere = [
            GuideRow(key: "⇧⌘V", label: "Keep", detail: "Everything you copied"),
            GuideRow(key: "esc", label: "Close", detail: "What is open"),
        ]
        return [
            .init(header: "Star, then", rows: star.compactMap(\.self)),
            .init(header: "Star, for windows", rows: windows.compactMap(\.self)),
            .init(header: "Without star", rows: anywhere, beneath: true),
            .init(header: "Your apps", rows: apps),
            .init(header: "Your layouts", rows: layouts, beneath: !apps.isEmpty),
        ]
    }

    package var settingsUp: () -> Bool = { false }

    func sheetSections() -> [CheatSheet.Section] {
        if draft.isOpen {
            return DraftPanel.draftSections(style: draft.sessionStyle, editor: draft.vim.mode, card: draft.editingClip != nil)
        }
        if settingsUp() {
            return Self.settingsSections
        }
        if searcher.isVisible {
            return Self.launcherSections
        }
        if webBar.isVisible {
            return Self.askSections
        }
        if commandsBar.isVisible {
            return Self.commandsSections
        }
        return cheatSections(for: core.state)
    }

    var doorKeys: DoorKeys? {
        switch core.state {
        case .scroll, .scrollAim: .scroll
        case .hints: select.door == .editor ? nil : .click
        case .select: .select
        case .bring: .keep
        case .chain(kind: .breath, _, _): .layouts
        case .idle, .chain: nil
        default: Self.isKeepState(core.state) ? .keep : nil
        }
    }

    private func settleDoorPanel() {
        guard doorPanel.isVisible else { return }
        if let doorKeys {
            doorPanel.show(doorKeys)
        } else {
            doorPanel.hide()
        }
    }

    private func toggleKeys() {
        if draft.isOpen {
            draft.toggleKeys(sheetSections())
            return
        }
        for bar in [searcher, webBar, commandsBar] as [BarSurface] where bar.isVisible {
            bar.toggleKeys(sheetSections())
            return
        }
        if let door = doorKeys {
            doorPanel.isVisible ? doorPanel.hide() : doorPanel.show(door)
            settleLayouts()
            return
        }
        if pill.isVisible {
            pill.toggleKeys(sheetSections())
            return
        }
        cheat.toggle(sections: { self.sheetSections() })
    }

    private func dismissKeys() {
        cheat.hide()
        draft.hideKeys()
        for bar in [searcher, webBar, commandsBar] as [BarSurface] {
            bar.hideKeys()
        }
        pill.hideKeys()
    }

    package static let everywhereSection = CheatSheet.Section(header: "Everywhere", rows: [
        GuideRow(keys: ["lode", "?"], label: "The keys of wherever you are"),
        GuideRow(keys: ["lode", ","], label: "Settings"),
        GuideRow(key: "esc", label: "Close what is open"),
    ])

    static let settingsSections: [CheatSheet.Section] = [
        .init(header: "Settings", rows: [
            GuideRow(key: "0…9", label: "The place with that number, from anywhere"),
            GuideRow(key: "a…z", label: "The setting wearing that letter"),
            GuideRow(key: "/", label: "Search every setting"),
            GuideRow(key: "⏎", label: "Commit an edit"),
            GuideRow(key: "esc", label: "Back one level: a page, a place, then closed"),
        ]), everywhereSection,
    ]

    static let launcherSections: [CheatSheet.Section] = [
        .init(header: "Launcher", rows: [
            GuideRow(key: "⏎", label: "Open"),
            GuideRow(key: "⇧⏎", label: "Open beside"),
            GuideRow(key: "⇥", label: "The app's windows"),
            GuideRow(key: "⌘K", label: "Give the app a letter, or change it"),
            GuideRow(key: "⌫", label: "Erase"),
            GuideRow(key: "esc", label: "Close"),
        ]), everywhereSection,
    ]

    package static let askSections: [CheatSheet.Section] = [
        .init(header: "Ask", rows: [
            GuideRow(key: "⏎", label: "Open"),
            GuideRow(key: "⇧⏎", label: "Open beside"),
            GuideRow(key: "⌘K", label: "Open somewhere else once, link, or route"),
            GuideRow(key: "esc", label: "Close"),
        ]), everywhereSection,
    ]

    static let commandsSections: [CheatSheet.Section] = [
        .init(header: "Commands", rows: [
            GuideRow(key: "⏎", label: "Run"),
            GuideRow(key: "esc", label: "Close"),
        ]), everywhereSection,
    ]

    package func dismissSheet() -> Bool {
        guard cheatVisible else { return false }
        dismissKeys()
        return true
    }

    package var stateDescription: String {
        switch core.state {
        case .idle: "idle\(isPeeking ? "+peek" : "")"
        case let .chain(kind, letters, deleting):
            "chain(\(kind), '\(letters.joined())'\(deleting ? ", deleting" : ""))"
        case .scroll:
            "scroll"
        case .scrollAim:
            "scroll+aim"
        case .hints:
            "hints"
        case .select:
            "select"
        case let .paste(searching):
            "paste\(searching ? "(searching)" : "")"
        case .pastePanel:
            "paste(panel)"
        case .pasteDoor:
            "paste(door)"
        case .pasteImage:
            "paste(image)"
        case .pasteSave:
            "paste(save)"
        case .pasteSource:
            "paste(source)"
        case .pasteName:
            "paste(name)"
        case let .bring(listing):
            listing ? "bring(listing)" : "bring"
        }
    }
}

extension HotkeyEngine: EngineWorld {
    package func resolveGraph(_ letters: [String]) -> GraphResolution {
        switch config.graph.resolve(letters) {
        case .leaf: .leaf
        case .deeper: .deeper
        case .miss: .miss
        }
    }

    package func supersededBy(_ letters: [String]) -> String? {
        observations.map { Coach.supersededBy(observations: $0.observations, letters: letters) } ?? nil
    }

    package func breathGo(_ letters: [String]) -> ChainStep {
        actions.breathChain(letters)
    }

    package func breathBind(_ letters: [String]) -> ChainStep {
        actions.bindBreath(letters)
    }

    package func breathDelete(_ letters: [String]) -> ChainStep {
        actions.deleteBreathStep(letters)
    }

    package func breathUpdateLatest() -> ChainStep {
        actions.updateLatestBreath()
    }

    private func refreshStripIfOpen() {
        switch core.state {
        case .paste, .pastePanel, .pasteDoor, .pasteImage, .pasteSave, .pasteSource, .pasteName: renderStrip()
        default: break
        }
    }

    private func renderStrip() {
        guard imageDoorClip == nil else { return }
        let history = clipboard.history
        let recents = stripClips(history)
        pasteSelection = max(0, min(pasteSelection, max(0, min(recents.count, ClipboardStrip.labels.count) - 1)))

        let band: ClipboardStrip.Band = if let clip = panelClip {
            .actions(Self.panelActions(for: clip, finderInFront: Self.finderInFront))
        } else if let clip = saveClip {
            .save(name: saveName, offered: clipboard.offeredImageName(for: clip),
                  folder: clipboard.saveFolder)
        } else if let query = pasteQuery {
            .search(query)
        } else {
            .none
        }
        let menu = sourceTyped.map { _ in
            ClipboardStrip.SourceMenu(typed: sourceTyped ?? "",
                                      rows: sourceRows().map { .init(name: $0.name, count: $0.count) },
                                      selection: sourceSelection)
        }
        let named = naming.map { ClipboardStrip.Naming(id: $0.id, text: $0.text, selected: $0.selected) }
        strip.show(recents: recents, pins: history.pins,
                   thumbnail: { [clipboard] id in clipboard.history.thumbnail(for: id) },
                   fileThumbnail: { [clipboard] id, index in clipboard.history.thumbnail(for: id, index: index) },
                   filesPresent: { [clipboard] id in clipboard.history.filesPresent(id) },
                   filePaths: { [clipboard] id in clipboard.history.filePaths(id) },
                   band: band, selection: pasteSelection,
                   actingOn: panelClip?.id ?? doorClip?.id ?? saveClip?.id,
                   pinsHidden: doorClip != nil, held: heldOverStrip,
                   source: pasteSource, matches: pasteQuery == nil ? nil : recents.count,
                   sourceMenu: menu, naming: named)
        if pasteQuery != nil {
            stripSession?.matches = recents.count
        }
        stripSession?.visible = strip.shownRecents.count
        stripSession?.recents = history.recents.count
    }

    private func stripClips(_ history: ClipboardStore) -> [Clipboard.Clip] {
        if let memo = stripMemo, memo.generation == history.generation,
           memo.source == pasteSource, memo.query == pasteQuery
        {
            return memo.clips
        }
        stripSearches += 1
        let clips: [Clipboard.Clip]
        if let query = pasteQuery {
            let pool = pasteSource.map { name in history.recents.filter { $0.sourceAppName == name } }
                ?? history.recents
            clips = searchIndex.search(recents: pool, query: query)
        } else {
            clips = history.recents
        }
        stripMemo = (history.generation, pasteSource, pasteQuery, clips)
        return clips
    }

    static let allApps = "All apps"

    static func isKeepState(_ state: EngineCore.State) -> Bool {
        switch state {
        case .paste, .pastePanel, .pasteName, .pasteSource: true
        default: false
        }
    }

    package func enterBring(carryingQuery: Bool) -> Bool {
        guard let front = bringFront(), front != getpid() else { return false }
        bringTarget = front
        if stripSession != nil {
            let named = stripSession?.outcome
            stripSession?.outcome = ("acted", "bring", "bring", named?.rank)
        }
        bringQuery = carryingQuery ? (pasteQuery ?? "") : ""
        bringSource = nil
        bringSourceTyped = nil
        bringOpenedAt = ContinuousClock.now
        if carryingQuery {
            strip.hide()
        }
        if bringWindows == nil {
            bringReader.onUpdate = { [weak self] in
                guard let self, !self.bringRedrawPending else { return }
                bringRedrawPending = true
                onMain(after: .milliseconds(60)) { [weak self] in
                    guard let self else { return }
                    bringRedrawPending = false
                    guard case .bring = core.state else { return }
                    renderBring()
                }
            }
            bringReader.start(front: bringTarget, excluded: clipboard.excludedApps,
                              patterns: clipboard.excludedPatterns)
        }
        watchClicks()
        renderBring(opening: true)
        return true
    }

    private var bringRead: [BringReader.Window] {
        bringWindows?() ?? bringReader.windows
    }

    private func bringCorpus() -> (sources: [Bring.Source], lines: [Bring.Line]) {
        let windows = bringRead
        let key = "\(windows.count)|\(bringSource ?? "")"
        if let index = bringIndex, index.key == key {
            return (index.sources, index.lines)
        }
        var sources: [Bring.Source] = []
        var lines: [Bring.Line] = []
        for window in windows where bringSource == nil || window.source.app == bringSource {
            let at = sources.count
            sources.append(window.source)
            lines += zip(window.lines, window.folded).map { Bring.Line(source: at, text: $0, folded: $1) }
        }
        bringIndex = (key, sources, lines)
        return (sources, lines)
    }

    private func bringSourceRows() -> [(name: String, count: Int)] {
        let windows = bringRead
        var counts: [String: Int] = [:]
        let needle = Bring.fold(bringQuery.trimmingCharacters(in: .whitespaces))
        for window in windows {
            let found = needle.count >= Bring.minimumQuery
                ? window.folded.filter { $0.contains(needle) }.count
                : 1
            counts[window.source.app, default: 0] += found
        }
        var rows = [(name: Self.allApps, count: counts.values.reduce(0, +))]
        rows += counts.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { ($0, counts[$0] ?? 0) }
        let typed = (bringSourceTyped ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard !typed.isEmpty else { return rows }
        return rows.filter { $0.name.lowercased().hasPrefix(typed)
            || $0.name.lowercased().split(separator: " ").contains { $0.hasPrefix(typed) }
        }
    }

    private func renderBring(opening: Bool = false) {
        if !opening {
            guard case .bring = core.state else { return }
        }
        let corpus = bringCorpus()
        let key = "\(bringRead.count)|\(bringSource ?? "")|\(bringQuery)"
        let found: (matches: [Bring.Match], total: Int)
        if let kept = bringFound, kept.key == key {
            found = (kept.matches, kept.total)
        } else {
            found = Bring.search(corpus.lines, sources: corpus.sources, query: bringQuery)
            bringFound = (key, found.matches, found.total)
        }
        let menu = bringSourceTyped.map { typed in
            ClipboardStrip.SourceMenu(typed: typed,
                                      rows: bringSourceRows().map { .init(name: $0.name, count: $0.count) },
                                      selection: bringSourceSelection)
        }
        strip.showBring(query: bringQuery, matches: found.matches, total: found.total,
                        sources: corpus.sources, reading: bringWindows == nil && bringReader.reading,
                        source: bringSource, sourceMenu: menu, held: heldOverStrip)
    }

    private func landBring(_ match: Bring.Match?, line: Bool, rank: Int) {
        guard let match else {
            hud.flash(bringQuery.count < Bring.minimumQuery ? "✕ Type what you saw first" : "✕ Nothing there to bring")
            return
        }
        let text = line ? match.lineText : match.tokenText
        let target = bringTarget
        strip.hide()
        guard bringFront() == target else {
            Log.info("bring", ["outcome": "refused", "why": "front changed"])
            hud.flash("✕ The app you were typing in is no longer in front")
            return
        }
        guard !bringSecureInput() else {
            Log.info("bring", ["outcome": "refused", "why": "secure input"])
            hud.flash("✕ This field takes no typing")
            return
        }
        Log.info("bring", ["outcome": "brought", "chars": (text as NSString).length,
                           "form": line ? "line" : "token", "rank": rank])
        onMain(after: .milliseconds(50)) { [weak self] in
            self?.bringTypes(text, target)
        }
    }

    private func recordCaretCover() {
        guard let layout = strip.lastLayout else { return }
        let block = layout.places.values.reduce(layout.bar) { $0.union($1) }
        let primary = Screens.primary?.frame.height ?? 0
        let read = caretCover
        DispatchQueue.global(qos: .utility).async {
            let verdict = read(block, primary)
            DispatchQueue.main.async { Log.info("strip", ["caret": verdict]) }
        }
    }

    private func sourceRows() -> [(name: String, count: Int)] {
        let counts = clipboard.history.sourceCounts
        let total = counts.values.reduce(0, +)
        var rows = [(name: Self.allApps, count: total)]
        rows += counts.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { ($0, counts[$0] ?? 0) }
        let typed = (sourceTyped ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard !typed.isEmpty else { return rows }
        return rows.filter { row in
            row.name.lowercased().split(separator: " ").contains { $0.hasPrefix(typed) }
                || row.name.lowercased().hasPrefix(typed)
        }
    }

    private func beginNaming(fresh: Bool) {
        noteStripKey()
        guard let clip = panelClip else { core.doorClosed(); return }
        panelClip = nil
        let snapshot = clipboard.history.keepsakes()
        var placed = true
        if fresh {
            if !clipboard.history.pin(clip.id) {
                placed = false
                hud.flash("⌂ All four keepsake places are full\n[⌘][1] to [⌘][4] replaces one")
            }
            let named = stripSession?.outcome
            stripSession?.outcome = ("acted", named?.source, "keep", named?.rank)
        } else {
            let named = stripSession?.outcome
            stripSession?.outcome = ("acted", named?.source, "rename", named?.rank)
        }
        let live = clipboard.history.clips.first { $0.id == clip.id } ?? clip
        naming = Naming(id: clip.id, text: Clipboard.name(of: live), selected: true, fresh: fresh,
                        placed: placed, keepsakesBefore: snapshot)
        renderStrip()
    }

    private func commitNaming() {
        guard let current = naming else { return }
        naming = nil
        guard current.placed else {
            hud.flash("✕ Nothing kept, all four places are full")
            if case .paste = core.state {
                renderStrip()
            }
            return
        }
        clipboard.history.name(current.id, current.text)
        if case .paste = core.state {
            renderStrip()
        }
    }

    private func cancelNaming() {
        guard let current = naming else { return }
        naming = nil
        clipboard.history.restoreKeepsakes(current.keepsakesBefore)
        if case .paste = core.state {
            renderStrip()
        }
    }

    package static func panelActions(for clip: Clipboard.Clip, finderInFront: Bool = false) -> [ClipboardStrip.Action] {
        var actions = [ClipboardStrip.Action(
            key: "k",
            label: clip.isPinned ? "Let go" : "Keep",
            symbol: clip.isPinned ? .unpin : .pin,
        )]
        if clip.isPinned {
            actions.append(.init(key: "r", label: "Rename", symbol: .rename))
        }
        if clip.isEditable {
            actions.append(.init(key: "e", label: "Edit", symbol: .edit))
        }
        if clip.kind == .image {
            actions.append(.init(key: "e", label: "View",
                                 symbol: .expand))
            actions.append(.init(key: "s", label: "Save as",
                                 symbol: .save))
        }
        if clip.pastesAsFiles, clip.itemCount == 1 {
            actions.append(.init(key: "e", label: "View",
                                 symbol: .expand))
        }
        if clip.pastesAsFiles {
            actions.append(.init(key: "f", label: "Show in Finder", symbol: .showInFinder))
            if clip.itemCount == 1 {
                actions.append(.init(key: "o", label: "Open", symbol: .open))
            }
            if finderInFront {
                actions.append(.init(key: "m", label: "Move here", symbol: .moveHere))
            }
        }
        actions.append(.init(key: "d", label: "Delete", symbol: .delete,
                             isDestructive: true))
        if clip.sourceAppName != nil {
            actions.append(.init(key: "x", label: "Never save from this app",
                                 symbol: .neverSave, isDestructive: true))
        }
        return actions
    }

    private func showClipPanel() {
        renderStrip()
    }

    private func noteStripKey() {
        guard stripSession != nil, stripSession?.firstKeyAt == nil else { return }
        stripSession?.firstKeyAt = clock.now()
    }

    private func performPanel(_ action: PanelAction) {
        guard let clip = panelClip else { return }
        let verb: String = switch action {
        case .pin: clip.isPinned ? "unpin" : "pin"
        case .delete: "delete"
        case .excludeApp: "exclude"
        case .edit: "edit"
        case .reveal: "reveal"
        case .open: "open"
        case .moveHere: "move"
        }
        let named = stripSession?.outcome
        stripSession?.outcome = ("acted", named?.source, verb, named?.rank)
        switch action {
        case .pin: clipboard.togglePin(clip)
        case .delete: clipboard.history.delete(clip.id)
        case .excludeApp:
            if let bundleID = clipboard.excludeApp(of: clip) {
                clipboard.excludedApps.insert(bundleID)
                OffTap.run { [weak self] in self?.onExcludeApp?(bundleID) }
            }
        case .edit:
            openClipDoor(clip)
        case .reveal: clipboard.reveal(clip)
        case .open: clipboard.open(clip)
        case .moveHere: clipboard.paste(clip, action: .plain, moving: true)
        }
        panelClip = nil
    }

    private func openClipDoor(_ clip: Clipboard.Clip) {
        panelClip = nil
        guard !draft.isOpen else {
            hud.flash("✕ The draft is already open")
            clipDoorClosed(); return
        }
        guard clip.isEditable, let text = clipboard.plainText(of: clip) else {
            hud.flash("✕ That card cannot be opened here")
            clipDoorClosed(); return
        }
        guard text.count <= DraftController.clipCap else {
            hud.flash("✕ Too much text to open in the draft")
            clipDoorClosed(); return
        }
        doorClip = clip
        renderStrip()
        draft.openClip(clip, text: text, standsAbove: strip.doorFloor)
        Log.info("strip", ["door": "clip", "characters": text.count])
    }

    private func clipDoorClosed() {
        doorClip = nil
        core.doorClosed()
        if case .paste = core.state {
            renderStrip()
        }
    }

    private func openImageDoor(_ clip: Clipboard.Clip) {
        if clip.pastesAsFiles {
            return openFileDoor(clip)
        }
        panelClip = nil
        guard let (data, pixels) = clipboard.imageBytes(of: clip) else {
            hud.flash("✕ That image cannot be opened")
            imageDoorClosed(); return
        }
        imageDoorClip = clip
        let named = stripSession?.outcome
        stripSession?.outcome = ("acted", named?.source, "view", named?.rank)
        strip.hide()
        let caption = [
            "\(Int(pixels.width))×\(Int(pixels.height))",
            clip.sourceAppName, clip.sourceHost, Clipboard.age(of: clip, now: clock.now()),
        ].compactMap(\.self).joined(separator: " · ")
        OffTap.run { [weak self] in
            guard let self, imageDoorClip?.id == clip.id else { return }
            guard let image = NSImage(data: data) else {
                hud.flash("✕ That image cannot be opened")
                imageDoorClosed(); return
            }
            imageDoor.show(image: image, pixels: pixels, caption: caption)
            Log.info("strip", ["door": "image", "width": Int(pixels.width),
                               "height": Int(pixels.height)])
        }
    }

    private func openFileDoor(_ clip: Clipboard.Clip) {
        panelClip = nil
        imageDoorClip = clip
        let named = stripSession?.outcome
        stripSession?.outcome = ("acted", named?.source, "view", named?.rank)
        strip.hide()
        let caption = Clipboard.fileDoorCaption(of: clip)
        OffTap.run { [weak self] in
            guard let self, imageDoorClip?.id == clip.id else { return }
            guard let places = clipboard.places(of: clip) else {
                hud.flash("✕ That disk did not answer in time")
                imageDoorClosed(); return
            }
            guard let url = places.first?.url else {
                hud.flash(ClipboardController.unreachable(places, count: 1))
                imageDoorClosed(); return
            }
            let shown = imageDoor.show(file: url, kind: clip.fileFacts?.first?.type, caption: caption)
            Log.info("strip", ["door": "file", "kind": shown.logName])
        }
    }

    private func imageDoorClosed() {
        imageDoorClip = nil
        core.doorClosed()
        if case .paste = core.state {
            renderStrip()
        }
    }

    private func closeImageDoor(reason: String) {
        guard imageDoorClip != nil || imageDoor.isVisible else { return }
        let ofFile = imageDoorClip?.pastesAsFiles == true
        imageDoor.hide()
        imageDoorClip = nil
        Log.info("strip", ["door": ofFile ? "file" : "image", "close": reason])
        switch core.state {
        case .paste, .pasteSave: renderStrip()
        default: break
        }
    }

    private func beginSave() {
        guard let clip = panelClip ?? imageDoorClip ?? saveClip else {
            core.doorClosed()
            if case .paste = core.state {
                renderStrip()
            }
            return
        }
        noteStripKey()
        saveClip = clip
        saveName = clipboard.offeredImageName(for: clip)
        panelClip = nil
        renderStrip()
    }

    private func commitSave() {
        guard let clip = saveClip else { renderStrip(); return }
        let typed = saveName
        saveClip = nil
        saveName = ""
        let named = stripSession?.outcome
        stripSession?.outcome = ("acted", named?.source, "save", named?.rank)
        renderStrip()
        OffTap.run { [clipboard] in clipboard.saveImage(clip, as: typed) }
    }

    private func endSave() {
        saveClip = nil
        saveName = ""
        if case .paste = core.state {
            renderStrip()
        }
    }

    private func actOnClip(_ clip: Clipboard.Clip?, action: PasteAction,
                           source: String, rank: Int?)
    {
        guard let clip else {
            if action == .panel {
                core.dismissPastePanel()
            } else {
                strip.hide()
            }
            return
        }
        switch action {
        case .plain, .native:
            stripSession?.outcome = ("pasted", source,
                                     action == .native ? "native" : "plain", rank)
            if source == "search" {
                stripSession?.depth = clipboard.history.recents.firstIndex { $0.id == clip.id }
            }
            strip.hide()
            clipboard.paste(clip, action: action)
        case .reading:
            strip.hide()
            if clip.pastesAsFiles {
                stripSession?.outcome = ("pasted", source, "reading", rank)
                clipboard.pastePaths(of: clip)
                return
            }
            guard let reading = Clipboard.reading(of: clip, units: strip.units) else {
                stripSession?.outcome = ("abandoned", source, nil, rank)
                hud.flash("✕ That card has no reading")
                return
            }
            stripSession?.outcome = ("pasted", source, "reading", rank)
            clipboard.pasteText(reading)
        case .panel:
            stripSession?.outcome = ("abandoned", source, nil, rank)
            panelClip = clip
        }
    }

    package var historyNotice: String? {
        clipboard.history.statusLine
    }

    private var stripIsUp: Bool {
        switch core.state {
        case .paste, .pastePanel, .pasteDoor, .pasteImage, .pasteSave, .pasteSource, .pasteName, .bring: true
        default: false
        }
    }

    package func enterPaste() -> Bool {
        guard !clipboard.history.clips.isEmpty else { return false }
        pasteQuery = nil
        pasteSelection = 0
        panelClip = nil
        clipboard.history.forgetFilePresence()
        watchClicks()
        renderStrip()
        return true
    }

    package func pasteCardExists(address: String) -> Bool {
        if let slot = Int(address) {
            return strip.shownPins[slot] != nil
        }
        guard let index = ClipboardStrip.labels.firstIndex(of: address) else { return false }
        return strip.shownRecents.indices.contains(index)
    }

    package func pastePanelIsImage() -> Bool {
        panelClip?.kind == .image
    }

    package func pastePanelIsKept() -> Bool {
        panelClip?.isPinned == true
    }

    package func pastePanelIsFiles() -> Bool {
        panelClip?.pastesAsFiles == true
    }

    package func pastePanelOpens() -> Bool {
        pastePanelIsFiles() && panelClip?.itemCount == 1
    }

    package func pasteDoorIsFile() -> Bool {
        imageDoorClip?.pastesAsFiles == true
    }

    package func pastePanelMovesHere() -> Bool {
        pastePanelIsFiles() && Self.finderInFront
    }

    static var finderInFront: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    }

    package func pasteQueryIsEmpty() -> Bool {
        (pasteQuery ?? "").isEmpty
    }

    package func pasteBestMatchExists() -> Bool {
        strip.shownRecents.indices.contains(pasteSelection)
    }

    package func bringCardExists(_ label: String) -> Bool {
        guard let index = ClipboardStrip.labels.firstIndex(of: label) else { return false }
        return strip.shownBring.indices.contains(index)
    }

    package func pasteReadingExists(address: String?) -> Bool {
        let clip: Clipboard.Clip?
        if let address, let slot = Int(address) {
            clip = strip.shownPins[slot]
        } else {
            let index = address.flatMap { ClipboardStrip.labels.firstIndex(of: $0) } ?? pasteSelection
            clip = strip.shownRecents.indices.contains(index) ? strip.shownRecents[index] : nil
        }
        return clip.map { $0.pastesAsFiles || Clipboard.reading(of: $0, units: strip.units) != nil } ?? false
    }

    private func watchClicks() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.clickedAway() }
        }
    }

    func clickedAway() {
        stripClosing = "click"
        defer { stripClosing = nil }
        _ = apply(core.leavePaste(), event: nil)
    }

    private func stopWatchingClicks() {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
        }
        clickMonitor = nil
    }

    package func enterHints() -> Bool {
        guard let opening = select.opening(door: .click) else { return false }
        pendingEntry = { [weak self] in
            guard let self else { return }
            select.letters = KeyboardLayout.chipAlphabet()
            select.start(opening)
        }
        return true
    }

    package func hintType(_ letter: String, shift: Bool, control: Bool) -> HintStep {
        select.clickKey(letter, shift: shift, control: control)
    }

    package func hintType(_ letter: String, shift: Bool, control: Bool, option: Bool) -> HintStep {
        select.clickKey(letter, shift: shift, control: control, option: option)
    }

    private var currentEditor: EditorLens? {
        draft.isOpen ? (draftEditor ?? appEditor ?? select.editor) : (appEditor ?? select.editor)
    }

    package var editorActive: Bool {
        currentEditor?.enabled == true
    }

    package var editorAwaitsAnswer: Bool {
        editorAsks()
    }

    package func enterEditor() -> Bool {
        guard let opening = select.opening(door: .editor, editor: currentEditor) else {
            return false
        }
        pendingEntry = { [weak self] in
            guard let self else { return }
            select.letters = KeyboardLayout.chipAlphabet()
            select.start(opening)
        }
        return true
    }

    package func enterSelect() -> Bool {
        guard let opening = select.opening() else { return false }
        pendingEntry = { [weak self] in
            guard let self else { return }
            select.letters = KeyboardLayout.chipAlphabet()
            select.commitOnUnique = config.selectCommitOnUnique
            select.start(opening)
        }
        return true
    }

    package func selectCopy() -> SelectStep {
        select.copySelection()
    }

    package var selectEscapeCopies: Bool {
        select.escapeCopies
    }

    package func selectEscapeCopy() {
        select.copyOnEscape()
    }

    package func selectKey(_ key: String, shift: Bool, option: Bool) -> SelectStep {
        select.key(key, shift: shift, option: option)
    }

    package func enterScroll() -> Bool {
        guard let opening = scroller.opening() else { return false }
        pendingEntry = { [weak self] in
            guard let self else { return }
            scroller.speed = config.scrollSpeed
            scroller.start(opening)
        }
        return true
    }

    package func enterScrollAim() -> Bool {
        guard let opening = select.opening(door: .aim) else { return false }
        pendingEntry = { [weak self] in
            guard let self else { return }
            select.letters = KeyboardLayout.chipAlphabet()
            select.commitOnUnique = config.selectCommitOnUnique
            select.start(opening)
            scroller.noteAimOpened()
        }
        return true
    }

    package var searcherVisible: Bool {
        searcher.isVisible
    }

    package func showLetters() {
        hideBars()
        letters.show()
    }

    package var lettersVisible: Bool {
        letters.isVisible
    }

    package var webBarVisible: Bool {
        webBar.isVisible
    }

    package var commandsBarVisible: Bool {
        commandsBar.isVisible
    }

    package var cheatVisible: Bool {
        cheat.isVisible || pill.keysShown
            || ([searcher, webBar, commandsBar] as [BarSurface]).contains { $0.keysShown }
    }

    package var hasFocusedApp: Bool {
        actions.focusedAppInfo() != nil
    }

    package var draftVisible: Bool {
        draft.isOpen
    }
}
