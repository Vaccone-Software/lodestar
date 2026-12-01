import AppKit
import Carbon.HIToolbox
import CoreGraphics
import LodestarCore

/// The event tap and the chain state machine.
///
/// Chains are deliberately sticky: once a traversal starts (`lode W`,
/// `lode M`, …) it waits — for as long as it takes — until a letter
/// completes it or Escape clears it. No timeout, so the gesture is identical
/// every single time; the persistent guide panel is the state made visible.
/// Holding lode alone peeks the top-level guide: the system teaches itself.
final class HotkeyEngine {
    /// The editor for the app's field, and the one inside the draft: with
    /// the draft open, lode ⇥ letters the draft's marks.
    weak var appEditor: EditorLens?
    weak var draftEditor: EditorLens?

    /// Fires when the engine leaves idle or comes back to it — the menu
    /// bar wears the state. Sent from one place, the end of the outermost
    /// `apply`, read off the grammar itself, and only on a change.
    var onChainActive: ((Bool) -> Void)?
    /// What the lamp was last told.
    private var lampLit = false
    /// Where observations land. Nil until the app wires one, so the engine
    /// works identically with nobody watching.
    var observations: ObservationStore?
    /// ⌘⇥ is the system's own road to a window; the tap sees it go by and
    /// says so, so the focus change that follows is charged to it.
    var roads: RoadTracker?
    /// The walk listens here for the real gestures its steps wait on. One
    /// closure, fed at the same seams observations are — the walk's card is
    /// never key and swallows nothing, so this is its only sense. (The old
    /// deck's keyboard interceptor is gone with the deck: a surface that
    /// owns no keys needs no machinery for owning them safely.)
    var walkSignal: ((Walk.Signal) -> Void)?
    /// lode , — the settings window, opened by the app delegate.
    /// `lode ,`: the place for the surface that was up when it was pressed.
    var onOpenSettings: ((String?) -> Void)?
    /// The chips the shell owns (the coach's, the meeting's), named by
    /// the place that configures them.
    var chipScope: () -> String? = { nil }

    /// Chain timing, for the one measurement that says whether an address has
    /// compiled into muscle memory: the pauses inside it. The first stamp is
    /// the trigger itself, because the gap between lode and the first letter
    /// is the recall, and single letter addresses have no other gap to offer.
    private var chainStamps: [Date] = []
    private var chainLetters: [String] = []
    /// The map was up when a letter landed: a labeled "reconstruction, not
    /// recall" that the mixture model builds on. Captured before the peek
    /// tears down, because by observation time it is already gone.
    private var chainSawPeek = false
    /// An app excluded from the clipboard from inside the panel; the app
    /// delegate writes it to the config so the choice survives a restart.
    var onExcludeApp: ((String) -> Void)?

    /// The coach's two gestures. Double-tap lode = assent to the standing
    /// offer; lode ⌫ answers "not this one" only while a chip is up (the
    /// closure returns whether it acted, and only then is the key
    /// swallowed). And whenever the engine claims a surface — a chain
    /// guide, a bar, the peek — the chip yields first.
    var onLodeDoubleTap: (() -> Void)?
    /// A key struck under lode, or inside a chain, by a hand rather than a
    /// posted event: the daily count's use. Called from the tap.
    var onHumanGesture: (() -> Void)?
    var coachDelete: (() -> Bool)?
    var onSurfaceClaimed: (() -> Void)?
    private var coachTaps = LodeTapDetector()

    /// A hardware keystroke passed through the tap; true when it was the
    /// correction key, and whether the OS repeated it. The health pulse
    /// counts these — a count and one anonymous flag, never the key
    /// itself — at the moment the event says it happened, not the
    /// moment the tap got around to it.
    var onHumanKey: ((Bool, Bool, Date) -> Void)?

    /// A hardware press released, and how long it was held. Hold time is
    /// the psychomotor channel of the health pulse; the key itself never
    /// leaves this method, and a press the OS repeated never arrives at
    /// all — a held key's release is seconds after its press and would
    /// read as one impossibly slow keystroke.
    var onHumanKeyHold: ((Double) -> Void)?
    /// Every hardware press, at its release (or when the release is
    /// known never to come), as the raw record keeps it: stamps, hand,
    /// kind and circumstances. The keycode is read here to name the hand
    /// and the kind and goes no further.
    var onHumanPress: ((KeyPress) -> Void)?
    /// The same press, with its keycode and keydown stamp for the health
    /// record's exact keyboard attribution, which compares them in memory
    /// and keeps neither.
    var onHumanPressMatch: ((KeyPress, Int64, Double?) -> Void)?
    /// How late this callback ran after the event's own stamp.
    var onStampJitter: ((Double) -> Void)?
    /// The tap was disabled and re-enabled.
    var onTapReset: (() -> Void)?
    /// The tap was off from (at the latest) the first date to the second,
    /// learned when it came back: a notice from macOS, or the watchdog
    /// finding it off. The start is a bound, the last moment the tap was
    /// known to see (an event it handled, or the watchdog's last look).
    var onTapOutage: ((Date, Date) -> Void)?
    /// No tap at all, since (at the latest) the date: `untrusted` when
    /// accessibility is gone, `tapOff` when the tap would not come back.
    var onTapLost: ((BlindKind, Date) -> Void)?
    /// The watchdog has a tap again.
    var onTapRestored: ((Date) -> Void)?
    /// The last moment the tap was known to see: an event it handled, or
    /// the watchdog finding it on. Five seconds is the watchdog's grain.
    private var tapSeenAt: Date?

    /// A press in flight, everything its release will need.
    private struct Press {
        var down: Date
        /// The keydown's own stamp on the monotonic clock, for the hold;
        /// nil for an event with none (the scenario harness's).
        var stamp: Double?
        var repeated = false
        var shift = false
        var chord = false
        var lens = false
        var keyboardType = 0
        var swallowed = false
        /// The key arrived under a tapped lode, not a held one.
        var armed = false
        /// The modifiers that were down when the key was struck.
        var modifiers: Keys.Modifiers = []
        /// For a modifier's own press: which one it is. Empty for a key.
        var modifier: Keys.Modifiers = []
        /// For a modifier's own press: keys struck while it was held.
        var struck = 0

        /// Down to `up`, from the stamps when both have one.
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

    /// The modifier set an event's flags describe.
    private static func modifiers(of flags: CGEventFlags) -> Keys.Modifiers {
        var set: Keys.Modifiers = []
        if flags.contains(.maskCommand) { set.insert(.command) }
        if flags.contains(.maskShift) { set.insert(.shift) }
        if flags.contains(.maskAlternate) { set.insert(.option) }
        if flags.contains(.maskControl) { set.insert(.control) }
        if flags.contains(.maskSecondaryFn) { set.insert(.fn) }
        return set
    }
    /// Presses in flight, by keycode: when each went down, and whether
    /// the OS repeated it. Bounded by the hand — at most a few keys are
    /// down at once — and cleared on every release and on every reset,
    /// so a release the tap never saw (a key held through a tap
    /// re-enable) cannot strand an entry that later times a press at
    /// minutes.
    private var pressedAt: [Int64: Press] = [:]

    /// The grammar lives in LodestarCore, pure and tested; this class is
    /// the AppKit shell that feeds it keys and executes its effects.
    private var core = EngineCore()
    private var tap: CFMachPort?
    private var peekWork: DispatchWorkItem?
    private(set) var isPeeking = false
    /// The guide's training wheels (GuideFade, core): the paint of a
    /// chain guide waits longer as its subtree is learned, so recall gets
    /// its chance before reading does. A stumble brings it back at once.
    private var guideFade = GuideFade()
    private var guideWork: DispatchWorkItem?
    /// A tapped lode, waiting for the key it arms: when it was tapped,
    /// and the expiry that ends it in silence.
    private var armedAt: Date?
    private var armExpiry: DispatchWorkItem?
    /// How long a tap keeps the next key. Past it the arm expires
    /// silently, so a tap followed by nothing costs nothing.
    static let armSeconds: TimeInterval = 1.0
    private var tapWatchdog: Timer?
    /// Latched so a tap we cannot revive is reported once, not every tick.
    private var tapWasDead = false

    /// The last moment the engine acted on the user's behalf; the update
    /// gate reads this to find a quiet stretch.
    private(set) var lastActivityAt = Date.distantPast
    /// The last moment hardware input came through the tap — the only
    /// honest answer to "is a person here". Stamped by every real key
    /// anywhere on the machine and never by a posted one, which is exactly
    /// what the system's own idle clock cannot promise. A timestamp only:
    /// no keycode, no content.
    private(set) var lastHumanInputAt = Date.distantPast
    /// The provenance of the last event through the tap, as the system
    /// reported it. What these two mean, and which of them is load-bearing,
    /// is written down once in `Coach.isHumanOrigin` — read it there rather
    /// than keeping a second account here that can drift out of step.
    private var lastEventSourceStateID =
        Int64(CGEventSourceStateID.hidSystemState.rawValue)
    private var lastEventPostingPID: Int64 = 0

    /// The rule and its measurements live in `Coach.isHumanOrigin`.
    private var lastInputWasHuman: Bool {
        Coach.isHumanOrigin(sourceStateID: lastEventSourceStateID,
                            postingPID: lastEventPostingPID)
    }

    /// Whose keystroke the effect now running is acting on. The coach asks
    /// before spending an offer: a navigation an agent drove is a boundary
    /// with nobody in the chair.
    ///
    /// Deliberately not "the last event seen". Window-moving effects run a
    /// main-queue turn after the tap has returned, and in that gap another
    /// process's key can arrive — so an agent's navigation would borrow the
    /// presence of whoever happened to type next, which is the one reading
    /// that must never be wrong. `dispatch` freezes the value with the key
    /// that caused the effect and restores it immediately before the effect
    /// lands; the tap runs on the main run loop, so nothing can interleave
    /// between the two.
    private(set) var actingInputWasHuman = true

    /// Nothing in flight: no chain, no scroll, no hints, no panel, no
    /// peek, no cheat sheet — a restart right now would be invisible.
    var isQuiet: Bool {
        core.isIdle && !anyBarVisible && !isPeeking && !cheat.isVisible
    }

    var config: Config {
        didSet { applyGrammarConfig(); applyStripConfig() }
    }
    private let actions: EngineActions
    private let hud: HUD
    private let searcher: SearcherSurface
    private let webBar: WebBarSurface
    private let commandsBar: BarSurface
    private let scroller: ScrollController
    /// Internal, not private: the scenarios read its door and its chips.
    let select: SelectController
    private let clipboard: ClipboardController
    private let draft: DraftController
    /// Internal for the tests, which read what the strip shows.
    let strip = ClipboardStrip()
    /// Each clip folded once for the strip's search, kept across searches.
    private let searchIndex = ClipboardSearchIndex()
    /// The last answer `stripClips` gave, and what it was an answer to.
    private var stripMemo: (generation: Int, source: String?, query: String?, clips: [Clipboard.Clip])?
    /// How many times the strip's cards were worked out rather than
    /// remembered, for the tests.
    private(set) var stripSearches = 0
    /// The grammar's state, for the tests.
    var grammarState: EngineCore.State { core.state }
    private var pasteQuery: String?
    /// The strip's own observation: when it opened, when the hand first
    /// moved, what it typed, and how it ended. Counts and timings, never
    /// a clip. The search is measured too: how many cards answered the
    /// last query, how many recents were on show, how many exist, and
    /// how far down the history a card pasted from the search was —
    /// which is what says whether search fails to find or fails to show.
    private struct StripSession {
        var openedAt: Date
        var firstKeyAt: Date?
        var typed = 0
        var outcome: (action: String, source: String?, row: String?, rank: Int?)?
        var matches: Int?
        var visible = 0
        var recents = 0
        var depth: Int?
        /// When Keep was turned to Bring. The session is held, not
        /// closed, while Bring stands, so that stepping back is the same
        /// opening resumed; if it ends still having acted by Bring, this
        /// is when it did.
        var handedToBringAt: Date?
    }
    private var stripSession: StripSession?
    /// Why the opening is ending, set by whoever knows it for the length of
    /// the call that ends it: the key that reached the grammar, the click.
    /// Read once by `recordStripSession` and never left standing, so an
    /// ending nobody named (a reset, a ⌘ chord the door declined) is
    /// `other` and not whatever the last one was.
    private var stripClosing: String?
    /// An opening that has ended and is waiting to be written, until the
    /// hand's next key says what it did with the ending: looked and pasted
    /// by itself, went to copy the clip again, or took back a paste. A
    /// look and a miss are the same record until then.
    ///
    /// Held in memory only. If the app quits inside the window the opening
    /// is lost, which costs one record in a measurement of hundreds.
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
    /// How long the hand is watched after an opening that pasted nothing,
    /// and after one that pasted. A paste is judged sooner because what it
    /// is looked for is a correction, and a correction comes at once.
    static let watchSecondsAfterNothing: TimeInterval = 10
    static let watchSecondsAfterPaste: TimeInterval = 5
    private var pasteSelection = 0
    private var panelClip: Clipboard.Clip?
    /// The card open in the clip door, lit on the strip beneath it.
    private var doorClip: Clipboard.Clip?
    /// The card open large in the image door, while it stands.
    private var imageDoorClip: Clipboard.Clip?
    /// The card the save band is naming a file for, and the name so far.
    private var saveClip: Clipboard.Clip?
    private var saveName = ""
    /// The app the clips are filtered to, by name; nil is All apps.
    private var pasteSource: String?
    /// The list of sources while it is open: what was typed into it and
    /// which row is chosen.
    private var sourceTyped: String?
    private var sourceSelection = 0
    /// The keepsake whose name is being written: the text so far, whether
    /// the offered name still stands selected, whether it was kept just
    /// now (so `esc` lets it go), and its name and place before.
    private struct Naming {
        let id: String
        var text: String
        var selected: Bool
        let fresh: Bool
        /// All four places were full: the clip waits for ⌘1–⌘4 to choose one.
        var placed = true
        /// Every keepsake as it stood before this naming, so `esc` can put
        /// back every place a move or a replacement changed.
        var keepsakesBefore: [String: (slot: Int, name: String?)] = [:]
    }
    private var naming: Naming?
    /// The modifier held over Keep, which changes what the cards show.
    private var heldOverStrip: ClipboardStrip.Held = .none
    /// The ⇧ ⌘ ⌥ ⌃ still down from the gesture that opened Keep. Keep opens
    /// on ⇧⌘V with the hand still on its keys, and a modifier carried in
    /// that way is not a choice made over the cards: it neither shows nor
    /// acts until it has been let go and pressed again. ⌘ is among them
    /// because it is the one the opening always leaves down, and the ⌘
    /// finger is the slowest to lift: the first letter struck before it
    /// had would open that card's actions instead of pasting it, or, on a
    /// key that names no card, close the strip and be swallowed.
    private var carriedIntoKeep: CGEventFlags = []

    /// The flags Keep reads. A modifier carried in from the opening is
    /// dropped from them while it is still down, and forgotten the moment
    /// an event shows it up. Outside Keep, and in the draft Keep's door
    /// opens (where shift is typing), the flags are the event's own.
    private func keepReads(_ flags: CGEventFlags) -> CGEventFlags {
        guard !carriedIntoKeep.isEmpty else { return flags }
        if core.isIdle { carriedIntoKeep = []; return flags }
        if case .pasteDoor = core.state { return flags }
        carriedIntoKeep.formIntersection(flags)
        return flags.subtracting(carriedIntoKeep)
    }
    /// Bring: the reader of every other window, the words typed, the app
    /// the answers are filtered to, its list while open, and the app the
    /// text is typed into, taken at the moment Bring opened.
    let bringReader = BringReader()
    private var bringQuery = ""
    private var bringSource: String?
    private var bringSourceTyped: String?
    private var bringSourceSelection = 0
    private var bringTarget: pid_t = 0
    private var bringOpenedAt: ContinuousClock.Instant?
    /// The lines Bring searches, rebuilt only when the windows or the
    /// source change, not on every keystroke.
    private var bringIndex: (key: String, sources: [Bring.Source], lines: [Bring.Line])?
    /// The last answer, kept while the words, the source and the windows
    /// stand: a held ⇧ only relabels the cards, and never searches again.
    private var bringFound: (key: String, matches: [Bring.Match], total: Int)?
    private var bringRedrawPending = false
    /// `esc` in Bring steps back to Keep: a return, not a new open, so it
    /// is not counted as one.
    private var returningToKeep = false
    /// The windows Bring reads, and how its text lands: the machine's in
    /// the app, the stage's in the tests.
    var bringWindows: (() -> [BringReader.Window])?
    var bringTypes: (String, pid_t) -> Void = { BringTyping.land($0, into: $1) }
    /// Whether a field holds Secure Keyboard Entry: typed input is refused.
    var bringSecureInput: () -> Bool = { IsSecureEventInputEnabled() }
    var bringFront: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    /// Whether Keep covers where the hand will paste, read once per open
    /// off the main thread. The stage answers for itself.
    var caretCover: (NSRect, CGFloat) -> String = CaretCover.verdict
    let imageDoor = ImageDoor()
    /// Live only while the strip is up; see `watchClicks`.
    private var clickMonitor: Any?
    private let badges = IndexBadges()
    private let cheat = CheatSheet()
    /// The one object every lens wears. Scroll drives it from here;
    /// select's machine drives it for its three doors.
    let pill = ModePill()
    /// Every wait and every stamp; the harness owns it, the app runs live.
    let clock: Clock

    /// Verbose tap tracing for E2E runs.
    static var traceTap = ProcessInfo.processInfo.environment["LODESTAR_TRACE"] != nil

    init(config: Config, actions: EngineActions, hud: HUD, searcher: SearcherSurface,
         webBar: WebBarSurface, commandsBar: BarSurface,
         scroller: ScrollController,
         select: SelectController, clipboard: ClipboardController,
         draft: DraftController,
         clock: Clock = .live) {
        self.clock = clock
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
        clipboard.onCapture = { [weak self] in self?.refreshStripIfOpen() }
        // No card leaves the history while the strip or a door of it is up:
        // the letters under the hand would shift to other cards.
        clipboard.history.removalsHeld = { [weak self] in self?.stripIsUp ?? false }
        draft.onActivity = { [weak self] in
            guard let self else { return }
            self.lastActivityAt = self.clock.now()
        }
        // The clip door's endings land in the history, never the pasteboard.
        draft.replaceClip = { [weak self] clip, text in self?.clipboard.replaceText(of: clip, with: text) }
        draft.fileClip = { [weak self] clip, text in self?.clipboard.fileEdit(of: clip, text: text) }
        draft.onClipDoorClosed = { [weak self] in self?.clipDoorClosed() }
        // The aim door's landing: select names the point, the scroller
        // moves the pointer. A landing off the keystroke steps scroll
        // mode back through the grammar, the way the clip door's closing
        // does.
        select.pill = pill
        select.aim = { [weak self] point, label in
            self?.scroller.aimed(at: point, label: label)
        }
        scroller.onAimed = { [weak self] in
            guard let self, case .scroll = self.core.state else { return }
            self.showScrollPill()
        }
        select.onAimLanded = { [weak self] in
            guard let self else { return }
            _ = self.apply(self.core.aimLanded(), event: nil)
        }
        select.onLensDone = { [weak self] in
            guard let self else { return }
            _ = self.apply(self.core.lensDone(), event: nil)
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
        searcher.isVisible || webBar.isVisible || commandsBar.isVisible
    }

    private var anyBarVisible: Bool { anyKeyBarVisible || draft.isOpen }

    private func hideBars() {
        searcher.hide()
        webBar.hide()
        commandsBar.hide()
        // The draft is not hidden with them: it has exactly two exits, and
        // another bar or mode over it borrows the keys, then gives them
        // back. Pressing `lode ;` to click into the field you mean to
        // paste into is the whole point of that.
    }

    func start() -> Bool {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let engine = Unmanaged<HotkeyEngine>.fromOpaque(refcon).takeUnretainedValue()
            return engine.handle(type: type, event: event)
        }
        // Armed before the attempt, not after it: a tap that could not be
        // created at launch is exactly the case that needs to keep
        // trying, because the grant it is waiting on arrives later.
        startTapWatchdog()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            Log.error("hotkeys: could not create event tap (accessibility?)")
            return false
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        scroller.onPanesDiscovered = { [weak self] in
            guard let self, self.core.state == .scroll else { return }
            self.showScrollPill()
        }
        Log.info("hotkeys: tap active (trigger: \(config.trigger.rawValue), sticky chains, peek)")
        return true
    }

    /// Is the tap still listening?
    ///
    /// macOS announces the disablements it knows about, and those are
    /// handled in `handle`. It does not announce a tap killed out from
    /// under us — revoking and re-granting Accessibility does exactly
    /// that, and it is routine after a self-update swaps the bundle.
    /// Nothing checked afterwards, so Lodestar sat in the menu bar looking
    /// alive and completely inert until the user thought to relaunch it.
    private func startTapWatchdog() {
        tapWatchdog?.invalidate()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.checkTapAlive()
        }
        // The tap is what makes the app an app; keep checking through a
        // menu tracking loop or a resize, not only when the run loop idles.
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        tapWatchdog = timer
    }

    private func checkTapAlive() {
        if let tap {
            if CGEvent.tapIsEnabled(tap: tap) {
                tapWasDead = false
                tapSeenAt = clock.now()
                return
            }
            CGEvent.tapEnable(tap: tap, enable: true)
            if CGEvent.tapIsEnabled(tap: tap) {
                Log.error("hotkeys: tap had stopped — re-enabled")
                let now = clock.now()
                onTapOutage?(tapSeenAt ?? now, now)
                tapSeenAt = now
                // Keys were dropped while it was off, so anything in
                // flight is waiting on a letter that never arrived — the
                // same reason the tapDisabled branch resets.
                resetToIdle(reason: "tap revived")
                tapWasDead = false
                return
            }
            // Re-enabling did not take: the port is gone. Drop it and
            // fall through to the rebuild.
            Log.error("hotkeys: tap would not re-enable — rebuilding")
            CFMachPortInvalidate(tap)
            self.tap = nil
        }
        // No tap at all. Keep trying on every tick rather than latching:
        // the thing that takes a tap away is an accessibility revoke, and
        // the user can undo that at any moment without relaunching us —
        // which is exactly the case this watchdog exists for. Only the
        // announcement is rate-limited, never the retry.
        guard Permissions.isTrusted else {
            announceDeadTap(.untrusted)
            return
        }
        guard start() else {
            announceDeadTap(.tapOff)
            return
        }
        tapWasDead = false
        tapSeenAt = clock.now()
        onTapRestored?(clock.now())
        resetToIdle(reason: "tap rebuilt")
        Log.error("hotkeys: tap rebuilt after being lost")
        hud.flash("✓ Gestures work again")
    }

    /// Said once per outage, not once every five seconds.
    private func announceDeadTap(_ kind: BlindKind) {
        guard !tapWasDead else { return }
        tapWasDead = true
        onTapLost?(kind, tapSeenAt ?? clock.now())
        Log.error("hotkeys: no event tap — gestures are inert until accessibility is granted")
        hud.flash("⚠ Lodestar lost its keyboard access\nTurn it back on in Privacy & Security, under Accessibility")
    }

    /// Drop any chain, peek, or mode in flight and go quiet.
    private func resetToIdle(reason: String) {
        // Whatever lode did while the tap was off is not known: its release
        // may have fallen in the dark, so the phrase is over and the next
        // hold is a new one. Before the early return below, which an idle
        // engine takes, and a phrase stands on an idle engine.
        core.lodeLost()
        // A merely *scheduled* peek counts too: with the release event lost
        // to a tap outage, the pending work would fire into an idle world
        // and stand a phantom guide with lode already up.
        disarm()
        guard !core.isIdle || isPeeking || peekWork != nil else { return }
        Log.info("hotkeys: engine reset", ["reason": reason])
        cancelPeek(hideGuide: true)
        // The guide of what was reset, and nothing else: a flash or a chip
        // standing beside it is not the reset's. So the grammar's own
        // `hideGuide`, which takes the glass from whoever holds it, is
        // done here for the guide alone.
        _ = apply(core.reset().filter { $0 != .hideGuide }, event: nil)
        guideWork?.cancel()
        guideWork = nil
        hud.hide(.guide)
    }

    // MARK: - Trigger classification

    private var coreTrigger: EngineCore.Trigger {
        config.trigger == .leftCommand ? .leftCommand : .rightCommand
    }

    private func classify(_ flags: CGEventFlags) -> (held: Bool, shift: Bool) {
        EngineCore.classify(flags, trigger: coreTrigger)
    }

    private func chainShift(_ flags: CGEventFlags) -> Bool {
        EngineCore.chainShift(flags)
    }

    // MARK: - Event handling

    /// The tap's callback, and the scenario harness's door: a synthesized
    /// event fed here walks exactly the path a hardware one does, verdict
    /// included.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // A key is attention: the pill and the meeting's chip, if they have
        // grown quiet, come back at once (design/06-eye-comfort.md).
        if type == .keyDown { Attention.key() }
        let verdict = route(type: type, event: event)
        // A press the engine kept is a gesture. The verdict is known only
        // once the whole route has run, so it is written back onto the
        // press here and read at its release.
        if type == .keyDown, verdict == nil {
            pressedAt[event.getIntegerValueField(.keyboardEventKeycode)]?.swallowed = true
        }
        return verdict
    }

    /// Presses whose release will never be seen — the tap reset, or a key
    /// that has been down longer than any keystroke — leave as records
    /// with no hold, so the coverage line can count them.
    private func strand(all: Bool = false, olderThan: TimeInterval = 5, now: Date) {
        for (keycode, press) in pressedAt {
            // A modifier held for a minute is a chord being worked, not a
            // release the tap missed; a key held that long is.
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

    /// A modifier went down or came up: its own press record, timed
    /// from the flags transitions the way a key's is from its keydown
    /// and keyup. Its hold is the sustained load the letters' records
    /// cannot show, so it goes to the raw store and the windows and
    /// never into the typing hold channel.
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
        // Lodestar's own drag-and-copy, marked at the post: not input, and
        // it must reach the app untouched.
        if event.getIntegerValueField(.eventSourceUserData) == SelectController.ownMark {
            return Unmanaged.passUnretained(event)
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // The tap dropped events while it was off, so a chain in
            // flight is now missing letters it will wait for forever.
            // Clearing is the honest recovery: the gesture is stateless by
            // design, and a stranded chain swallows every key that follows.
            resetToIdle(reason: type == .tapDisabledByTimeout ? "tap timed out" : "tap interrupted")
            // Releases that fell in the dark would otherwise strand their
            // presses, and a stranded press times at however long the tap
            // was out.
            strand(all: true, now: clock.now())
            onTapReset?()
            let now = clock.now()
            onTapOutage?(tapSeenAt ?? now, now)
            tapSeenAt = now
            guard let tap else { return Unmanaged.passUnretained(event) }
            CGEvent.tapEnable(tap: tap, enable: true)
            Log.info("hotkeys: tap re-enabled", ["alive": CGEvent.tapIsEnabled(tap: tap)])
            return Unmanaged.passUnretained(event)
        }
        tapSeenAt = clock.now()
        // Past the disable notices, everything here is input. Who made it is
        // recorded before it is acted on, so the coach can ask later.
        lastEventSourceStateID = event.getIntegerValueField(.eventSourceStateID)
        lastEventPostingPID = event.getIntegerValueField(.eventSourceUnixProcessID)
        actingInputWasHuman = lastInputWasHuman
        if actingInputWasHuman { lastHumanInputAt = clock.now() }
        // The event's own stamp, for anything that measures the hand: the
        // handler runs on the main run loop and reads the scheduler's
        // delay into every interval it times from its own clock.
        let at = EventTime.date(of: event) ?? clock.now()
        let stamp = EventTime.monotonic(of: event)
        if type == .flagsChanged {
            // The coach's assent gesture watches the classified lode state
            // and consumes nothing — fed first, so no other path can
            // starve it.
            let (lodeHeld, _) = classify(event.flags)
            // Assent writes a config line, so it is the one gesture that
            // must be a hand's. The detector is still fed every transition —
            // it is a state machine, and starving it would desync the
            // gesture — but a posted double-tap agrees to nothing.
            let doubled = coachTaps.lodeChanged(held: lodeHeld,
                                                at: clock.now().timeIntervalSinceReferenceDate)
            if doubled {
                // The second tap is assent or nothing; it never leaves a
                // key armed behind it.
                disarm()
                if actingInputWasHuman { onLodeDoubleTap?() }
            } else if coachTaps.justTapped, config.lodeTap, core.isIdle, !anyBarVisible,
                      actingInputWasHuman {
                // One tap — shorter than a peek, nothing struck inside it —
                // arms the next key as the gesture it would be under the
                // hold. A posted tap arms nothing, for the reason a posted
                // double-tap agrees to nothing.
                arm()
            }
            if actingInputWasHuman { noteModifier(event, at: at, stamp: stamp) }
            handleFlagsChanged(event)
            return Unmanaged.passUnretained(event)
        }
        if type == .keyUp {
            // Only scroll mode cares about releases (smooth velocity stops
            // the instant a direction key lifts). Swallow the key-ups whose
            // key-downs we swallowed; everything else passes untouched.
            let keycode = event.getIntegerValueField(.keyboardEventKeycode)
            // The press is timed here, whatever happens to the event
            // next: a swallowed key was still pressed by a hand, and the
            // pulse measures the hand and not the effect.
            if let press = pressedAt.removeValue(forKey: keycode), actingInputWasHuman {
                let hold = press.hold(until: at, stamp: stamp)
                if !press.repeated { onHumanKeyHold?(hold) }
                emitPress(press, keycode: keycode, hold: hold)
                if event.timestamp != 0 { onStampJitter?(clock.now().timeIntervalSince(at)) }
            }
            guard let key = Keys.name(for: keycode) else { return Unmanaged.passUnretained(event) }
            return dispatch(core.keyUp(key: key), event: event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }

        // A tapped lode spends itself on this key, whatever the key is:
        // the gesture it arms, the escape that cancels it, or a key the
        // table cannot name. One key, then the hand is on its own again.
        let armed = armedAt != nil
        if armed { disarm() }
        // Every key says where lode is, whichever road it takes from here
        // (the draft's, the strip's, one the grammar never sees): a key
        // without lode ends the phrase even when lode's release never
        // reached the tap. The thumb's own state: a tapped lode's key is
        // under lode for the grammar's call alone, and lode is up again
        // after it (below).
        core.lode(held: classify(event.flags).held)
        coachTaps.keyDown()
        if isPeeking { chainSawPeek = true }

        let keycode = event.getIntegerValueField(.keyboardEventKeycode)
        let named = Keys.name(for: keycode)
        // What the hand does after Keep closes is the record's last word on
        // it. Only the hand's own keys: Lodestar's ⌘V from a paste, the
        // draft's, and anything an agent posts are told apart by the
        // posting pid, as the pulse does, so the paste that closed an
        // opening is never mistaken for the hand pasting again.
        if stripWatch != nil, actingInputWasHuman,
           event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            watchHand(keycode: keycode, flags: event.flags,
                      lode: armed || classify(event.flags).held)
        }
        if actingInputWasHuman {
            // Autorepeat keydowns are the OS's, not the hand's: holding a
            // key emits one every ~30ms, and a pulse that counted them
            // would read a held key as typing at the repeat rate. The
            // pulse takes the flag and keeps the press, not the storm.
            let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            onHumanKey?(named == "delete", repeated, at)
            // The press's clock starts here and is read at its release.
            // A repeat marks the press contaminated rather than
            // replacing its stamp: the hold that matters is the one the
            // hand made, and a held key has no measurable one.
            strand(now: at)
            if repeated {
                pressedAt[keycode]?.repeated = true
            } else if pressedAt[keycode] == nil {
                var press = Press(
                    down: at,
                    stamp: stamp,
                    shift: event.flags.contains(.maskShift),
                    chord: !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty,
                    lens: core.state != .idle,
                    keyboardType: Int(event.getIntegerValueField(.keyboardEventKeyboardType)))
                press.modifiers = Self.modifiers(of: event.flags)
                press.armed = armed
                pressedAt[keycode] = press
                // The chord's size, counted on the modifier that holds it.
                for (held, open) in pressedAt where !open.modifier.isEmpty {
                    pressedAt[held]?.struck += 1
                }
            }
        }
        // A chord carrying ⌘⌥⌃ together is a hyper-key shim's, never typing:
        // under LODESTAR_TRACE it is logged as it arrived, name or not, so
        // a chord that "does nothing" can be read back.
        if Self.traceTap, event.flags.contains([.maskCommand, .maskAlternate, .maskControl]) {
            Log.info("chord", ["keycode": keycode, "key": named ?? "?",
                               "flags": String(event.flags.rawValue, radix: 16)])
        }

        // lode ⌫ answers a standing chip, and it is asked *before* the peek
        // comes down.
        //
        // The order used to be the other way, and the teardown answered the
        // gesture first: cancelling a peek hides the glass, hiding the glass
        // is a handover away from `.coach`, and that handover retires the
        // chip. So `coachDelete` arrived to find nothing standing, said it
        // had not acted, and the key was let through — which is not a
        // no-op, because lode is a command key. The dismissal a person
        // asked for became ⌘⌫ delivered to whatever was in front, and in
        // Finder ⌘⌫ is move to trash.
        //
        // `core.isIdle` stays. It is not paranoia: ⌫ inside a breath chain
        // arms that chain's deletion (EngineCore.chainPress), and inside
        // hints, select, and paste search it edits. Only an idle keyboard
        // has a spare ⌫ to give.
        var dismissedChip = false
        if classify(event.flags).held, named == "delete", core.isIdle,
           event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            // Provenance is not asked here, unlike the double tap. Assent
            // writes a config line and must be a hand's; a dismissal writes
            // nothing but its own record, and a gesture that silently does
            // nothing under a keyboard remapper is the worse failure.
            dismissedChip = coachDelete?() == true
            if !dismissedChip {
                // Declined, and silence is what made this hard to report.
                // One line naming it, only ever on a real lode ⌫.
                Log.info("lode-delete", ["acted": false, "reason": "nothing standing"])
            }
        }
        // Always, and exactly once, whichever way that went.
        cancelPeek(hideGuide: isPeeking)
        // Only an answered gesture is swallowed. A declined one falls
        // through the rest of this function untouched, which is what a
        // standing select highlight relies on: it dissolves on any key that
        // is not ⌘C, and an early return here would have kept it alive.
        if dismissedChip { return nil }

        guard let key = named else {
            // Unmapped keys pass through untouched, even mid-chain — but
            // never under a held highlight: Page Down scrolls the page out
            // from beneath the ghost, so a key the table cannot name still
            // dissolves it on the way through (nil ghost costs one check).
            _ = select.ghostHandleKey(key: "", held: false, flags: event.flags)
            return Unmanaged.passUnretained(event)
        }
        // Lode is classified off the event as it came; what Keep reads of
        // ⇧ ⌥ ⌃ is the same flags less any still carried from its opening.
        let keepFlags = keepReads(event.flags)
        let (physicallyHeld, _) = classify(event.flags)
        let shift = keepFlags.contains(.maskShift)
        // Under a tapped lode the key is a gesture, exactly as if the
        // thumb were still down — the same routing, the same effects,
        // and the release stamped right after (below), so a sticky chain
        // finishing later is a plain summon the way it is after a lift.
        let held = physicallyHeld || armed
        // Escape under an arm is the hand changing its mind: the arm is
        // already gone, and the key was aimed at the instrument.
        if armed, key == "escape" { return nil }

        // ⌘⇥ with the ordinary ⌘, not lode: the app switcher's road. Noted
        // and passed through untouched — the switcher is the system's.
        if !held, key == "tab", event.flags.contains(.maskCommand) {
            roads?.cmdTabbed(at: clock.now())
        }

        // A held lode+letter autorepeats like any key, and every repeat
        // used to arrive as a fresh gesture: another summon, another
        // deferred retile, another gap-less completion in the observation
        // log. Repeats die here while lode is down; scroll keeps its
        // repeats because its direction keys ride without lode.
        if held, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return nil
        }
        // One line per lode gesture, with the flags as they arrived: the
        // record that settles "the chord did nothing" without a debugger.
        if Self.traceTap, held {
            Log.info("lode", ["key": key, "shift": shift,
                              "flags": String(event.flags.rawValue, radix: 16)])
        }

        // A held select highlight answers ⌘C and dissolves on anything
        // else. First line inside is a nil-check — this costs nothing on
        // the 99.99% of keystrokes with no highlight standing.
        if select.ghostHandleKey(key: key, held: held, flags: event.flags) {
            return nil
        }

        // ⇧⌘V opens the clipboard strip — but only while lode is *not* the
        // command being held. Right ⌘ is the lode trigger, so lode ⇧V has to
        // stay a beside-summon of the graph's V; the device bit is what
        // tells the two apart.
        if !held, key == "v", config.clipboardEnabled,
           event.flags.contains(.maskShift), event.flags.contains(.maskCommand) {
            lastActivityAt = clock.now()
            // The strip over an open draft feeds it: the clip's ⌘V comes
            // back through this tap and lands in the draft, so the draft
            // stays up rather than being hidden with the other bars.
            // A copy made in the last third of a second has not been polled
            // yet and would land after Keep is drawn, moving every card one
            // place under a hand that has just read which letter is which.
            // So the board is looked at once, now: a changeCount comparison
            // when nothing was copied, the usual capture when something was.
            // It happens out here because a capture tells the strip to
            // redraw, which reads the engine's state while the engine is
            // mid-change. Copies that arrive while Keep is open still
            // refresh it live.
            clipboard.capture()
            stripClosing = "toggle"
            defer { stripClosing = nil }
            let effects = core.openPaste(world: self)
            let arrived = clock.now()
            let verdict = dispatch(effects, event: event)
            observeChain(effects, key: key, at: arrived)
            return verdict
        }
        // The clip door: every unheld key is the draft's, and the strip
        // beneath waits. A ⌘ chord the draft does not take is the strip's
        // rule — the door closes with the edit kept, and the strip goes
        // with it — and anything else it declines is swallowed, since it
        // was aimed at a card under glass.
        if case .pasteDoor = core.state, !held {
            guard draft.isOpen else {
                // The door failed to open and nobody said so: back to the strip.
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
        // The draft reads its keys here, the way the strip does: never key,
        // so the app underneath keeps its cursor. Lode gestures pass on to
        // the engine untouched — `lode s` mid-draft summons Slack and the
        // live destination follows — and ⌘ chords go to the system, which
        // is how ⌘⇥ changes where ⏎ will land.
        // Another bar on top of the draft (the window chooser, the cheat
        // sheet) owns the keys while it stands; the draft waits underneath.
        // And the door key's own autorepeat, arriving after lode lifted a
        // beat before the finger did, is not typing.
        if draft.isOpen, !held, !anyKeyBarVisible, !cheat.isVisible,
           core.isIdle || core.isChain {
            // A graph chain with lode already up, over an open draft, is a
            // chain the hand abandoned: unheld letters here are text, so
            // the chain ends (guide down) and the draft takes the key.
            if !core.isIdle { _ = apply(core.reset(), event: nil); hud.hide(.guide) }
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0, draft.justOpened(clock.now()) {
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
        // Mid-chain and mid-scroll, lode may or may not still be down —
        // shift keeps its meaning either way.
        let effectiveShift = core.isIdle ? shift : chainShift(keepFlags)
        // Ordinary typing is not engine activity; lode gestures and
        // anything mid-chain are.
        if held || !core.isIdle {
            lastActivityAt = clock.now()
            // A gesture from a hand is a use of Lodestar (`DailyCount`); one
            // comparison after the day's first.
            if actingInputWasHuman { onHumanGesture?() }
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
        // The thumb was never down: the phrase a hold would have kept open
        // ends with the key, the way it ends when lode lifts.
        if armed, !physicallyHeld { core.lode(held: false) }
        observeChain(effects, key: key, at: arrived)
        return verdict
    }

    /// Which verb an effect belongs to, for the count that lets a feature
    /// nobody has ever touched say so. These are the report's own short
    /// words, not the gesture roster's — ninety days of recorded events
    /// already speak them, so any future join against roster names (for a
    /// "disable X?" suggestion) maps here rather than renaming the data.
    private static func verb(for effect: EngineEffect) -> String? {
        switch effect {
        case .showSearcher, .openWindowChooser: return "launcher"
        case .showWebBar: return "web"
        case .showCommandsBar: return "menu"
        case .showDraft: return "draft"
        case .enterPaste: return "clipboard"
        case .enterScroll: return "scroll"
        case .toggleCheat: return "cheat"
        case .summonGraph: return "graph"
        case .indexJump, .reorder: return "index"
        case .maximizeFocused: return "maximize"
        case .flipOrientation: return "orientation"
        case .undoLayout, .redoLayout: return "undo"
        case .moveDisplay: return "displays"
        default: return nil
        }
    }

    /// What the grammar's own decisions say about how well an address is
    /// known. A completion carries its pauses and whether the map was
    /// consulted, a wrong letter carries the key the hand believed in, and
    /// an escape carries how long the hand hovered first — the difference
    /// between "wrong tool" and "couldn't recall".
    private func observeChain(_ effects: [EngineEffect], key: String, at now: Date) {
        guard let observations else { return }
        // Decided before the walk, not during it. A completing chain emits
        // hideGuide *before* summonGraph, so a flag set as the loop went along
        // let the guide's own teardown wipe the timestamps a moment before the
        // completion asked for them: every abandon recorded, every completion
        // arrived with no timing at all.
        let completed = effects.contains {
            if case .summonGraph = $0 { return true }
            return false
        }
        for effect in effects {
            if let verb = Self.verb(for: effect) {
                observations.verbUsed(verb, at: now)
            }
            switch effect {
            case .summonGraph(let letters, _, _):
                chainStamps.append(now)
                // Every pause counts, including the ones where the guide
                // appeared. Excluding those was the second mistake in this
                // feature: the guide shows up after 0.45s of holding lode, so
                // "the map was open" describes almost every deliberate gesture,
                // and discarding them threw away exactly the slow addresses
                // worth finding. A chain that needed the map is a chain that
                // was not fluent — so the pause counts, and the consultation
                // itself rides along as a label.
                var gaps: [TimeInterval] = []
                for (index, stamp) in chainStamps.enumerated() where index > 0 {
                    gaps.append(stamp.timeIntervalSince(chainStamps[index - 1]))
                }
                // A canary, kept: a completion with nothing to time means the
                // trigger stamp went missing, which is how this feature was
                // silently blind twice.
                if chainStamps.count < 2 {
                    Log.info("observations", ["untimed-chain-keys": letters.count,
                                              "stamps": chainStamps.count])
                }
                observations.chainCompleted(letters, gaps: gaps, peeked: chainSawPeek, at: now)
                chainStamps = []
                chainLetters = []
                chainSawPeek = false
            case .showGuide(let kind, let letters, _, let note):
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
                    // An abandon is a stumble too: the map owes the hand
                    // immediacy here for a while.
                    guideFade.stumbled(prefix: chainLetters, at: now)
                }
                if !completed { chainStamps = []; chainLetters = []; chainSawPeek = false }
            default:
                continue
            }
        }
    }

    /// Whether an effect moves windows through the Accessibility API.
    ///
    /// These are the only effects whose cost is unbounded: each one walks
    /// out to `Layout.retile` → `AXMover.setFrame`, roughly ten AX round
    /// trips per layout member, and an AX call against an app that is not
    /// answering blocks for the full messaging timeout. The tap callback
    /// runs on the main run loop as a `.defaultTap`, so blocking inside it
    /// stalls keyboard delivery for *every* app until the window server
    /// gives up on us — the user's chain letters then land as literal text
    /// in whatever is in front.
    ///
    /// Everything else stays synchronous on purpose. The clipboard verbs
    /// synthesize a ⌘V through `CGEvent.post`, and ordering between a
    /// run-loop source callback and a dispatched block is not guaranteed,
    /// so deferring those could land a paste after the next keystroke.
    private static func mutatesWindows(_ effect: EngineEffect) -> Bool {
        switch effect {
        case .summonGraph, .maximizeFocused, .indexJump, .reorder,
             .moveDisplay, .flipOrientation, .undoLayout, .redoLayout:
            return true
        default:
            return false
        }
    }

    /// Decide the event's fate now, do the slow part after.
    ///
    /// The verdict is the only thing the tap owes the window server, and
    /// it is knowable from the effect list without running anything. So
    /// the window-moving effects go out on the next main-queue turn and
    /// the callback returns immediately. Relative order is preserved:
    /// `core` has already advanced synchronously, so the state machine
    /// stays exact, and only the AX work lags.
    private func dispatch(_ effects: [EngineEffect], event: CGEvent?) -> Unmanaged<CGEvent>? {
        let deferred = effects.filter(Self.mutatesWindows)
        guard !deferred.isEmpty else { return apply(effects, event: event) }
        let immediate = effects.filter { !Self.mutatesWindows($0) }
        let verdict = apply(immediate, event: event)
        let human = lastInputWasHuman
        DispatchQueue.main.async { [weak self] in
            // Restored right before the effects land, so a keystroke that
            // arrived during the hop cannot lend them its provenance.
            self?.actingInputWasHuman = human
            _ = self?.apply(deferred, event: nil)
        }
        return verdict
    }

    /// The lens a world callback agreed to start during the core's call.
    /// The callbacks answer whether a session can start and record which;
    /// the session starts here, once every effect of the list has run, so
    /// the lens that was ending has ended first and nothing it tears down
    /// belongs to the one beginning. The core's call is a mutating access
    /// to `core`, and a session started inside it could read none of it.
    private var pendingEntry: (() -> Void)?
    private var applyDepth = 0

    /// The lamp follows the grammar: lit anywhere but idle. Asked once
    /// every effect of a call has run, so whatever ended a lens (a key, a
    /// click, the wheel, a lens closing itself) is the same one place.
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

    /// Execute the core's decisions, in order. The one routing effect:
    /// .passThrough hands the event back to the system.
    /// Which Settings place the surface in front belongs to, read before
    /// the effects hide the bars: `lode ,` opens there.
    private var settingsScope: String? {
        if draft.isOpen { return "Speak" }
        if strip.isVisible { return "Keep" }
        if case .hints = core.state, select.door == .editor { return "Write" }
        if let chip = chipScope() { return chip }
        if webBar.isVisible { return "Routing" }
        if searcher.isVisible { return "Switch" }
        if commandsBar.isVisible { return "Operate" }
        return nil
    }

    /// The opening's record, made once when it ends and written when the
    /// hand's next key has said what came after it (see `StripWatch`). An
    /// opening that ended by turning to Bring, and was not taken back, is
    /// timed to the turn rather than to the end of Bring.
    private func recordStripSession() {
        guard let session = stripSession else { return }
        stripSession = nil
        let closing = stripClosing
        stripClosing = nil
        guard observations != nil else { return }
        let now = clock.now()
        var ended = now
        if session.outcome?.row == "bring", session.outcome?.action == "acted",
           let turned = session.handedToBringAt {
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
            // How it closed is asked only of an opening that did nothing:
            // a paste or an act closed it by being what it was.
            closed: action == "pasted" || action == "acted" ? nil : (closing ?? "other"),
            at: now)
        endStripWatch(after: nil)
        let pasted = action == "pasted"
        let seconds = pasted ? Self.watchSecondsAfterPaste : Self.watchSecondsAfterNothing
        let expiry = DispatchWorkItem { [weak self] in self?.endStripWatch(after: nil) }
        stripWatch = StripWatch(record: record, pasted: pasted,
                                until: now.addingTimeInterval(seconds), expiry: expiry)
        clock.after(seconds, expiry)
    }

    /// The watch is over, whichever way: write the opening with what the
    /// hand did, or nil if it did nothing in time.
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
            closed: record.closed, after: after, at: record.at)
    }

    /// Writes an opening still being watched, as a quit would not. For the
    /// scenario harness, which reads the record without waiting out the clock.
    func settleStripWatch() { endStripWatch(after: nil) }

    /// What the hand's next key was, in the few words the record keeps and
    /// never the key itself. Anything with lode in it is a gesture and so
    /// `typed`, like any key that is none of these. ⌘Z counts only after a
    /// paste: it is how a wrong card shows itself, and after a look it is
    /// some other work.
    static func nextWord(key: String?, flags: CGEventFlags, lode: Bool,
                         pasted: Bool, keepOpens: Bool) -> String {
        guard !lode, let key else { return "typed" }
        let held = flags.intersection([.maskShift, .maskCommand, .maskAlternate, .maskControl])
        let command: CGEventFlags = .maskCommand
        switch key {
        case "v":
            // ⌘V, or ⌥⇧⌘V (paste and match style), and ⇧⌘V is Keep again.
            if held == command || held == [.maskCommand, .maskShift, .maskAlternate] { return "paste" }
            if held == [.maskCommand, .maskShift], keepOpens { return "reopen" }
        case "c", "x":
            if held == command { return "copy" }
        case "z":
            if held == command, pasted { return "undo" }
        default:
            break
        }
        return "typed"
    }

    /// A key the hand struck while an opening is being watched. The first
    /// one decides; a key after the window is no part of it.
    private func watchHand(keycode: Int64, flags: CGEventFlags, lode: Bool) {
        guard let watch = stripWatch else { return }
        guard clock.now() < watch.until else { endStripWatch(after: nil); return }
        endStripWatch(after: Self.nextWord(
            key: Keys.name(for: keycode), flags: flags, lode: lode,
            pasted: watch.pasted, keepOpens: config.clipboardEnabled))
    }

    private func apply(_ effects: [EngineEffect], event: CGEvent?) -> Unmanaged<CGEvent>? {
        applyDepth += 1
        defer {
            applyDepth -= 1
            if applyDepth == 0 {
                runPendingEntry()
                showLamp()
            }
        }
        let scopeAtKey = settingsScope
        var pass = false
        for effect in effects {
            if effect.claimsSurface { onSurfaceClaimed?() }
            switch effect {
            case .passThrough:
                pass = true
            case .enterPaste:
                if returningToKeep {
                    // Back from Bring is the opening it was, resumed: the
                    // session was held while Bring stood, so a paste from
                    // here is that opening's paste and leaving from here
                    // leaves it as it was, acted by Bring. Counting the
                    // return as a second opening put a phantom, usually
                    // abandoned, in the record for every Bring used.
                    returningToKeep = false
                    if stripSession == nil { stripSession = StripSession(openedAt: clock.now()) }
                    renderStrip()
                    break
                }
                // Whatever the last opening was waiting to learn, this is
                // the answer: the hand came back to Keep.
                endStripWatch(after: "reopen")
                stripSession = StripSession(openedAt: clock.now())
                // Whatever the opening gesture left down does not count.
                carriedIntoKeep = (event?.flags ?? CGEventSource.flagsState(.combinedSessionState))
                    .intersection([.maskShift, .maskCommand, .maskAlternate, .maskControl])
                let began = ContinuousClock.now
                renderStrip()
                recordCaretCover()
                observations?.latency(surface: "strip",
                                      seconds: began.secondsElapsed)
                walkSignal?(.clipboardOpened)
            case .exitPaste:
                // Keep turning to Bring is not Keep ending: the session is
                // held for Bring to end or to hand back.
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
                // Keep handing its words to Bring leaves the panel to Bring.
                if case .bring = core.state {} else {
                    carriedIntoKeep = []
                    stopWatchingClicks()
                    strip.hide()
                }
                // With the strip down, cards whose files are gone can leave.
                clipboard.history.pruneGoneFilesSoon()
            case .bringType(let text):
                bringQuery += text
                renderBring()
            case .bringPaste:
                let pasted = Clipboard.pastedQuery(SystemEvents.pasteboard.string(forType: .string) ?? "")
                guard !pasted.isEmpty else { break }
                bringQuery += pasted
                renderBring()
            case .bringDelete(let scope):
                switch scope {
                case .character: bringQuery = String(bringQuery.dropLast())
                case .word: bringQuery = Clipboard.droppingLastWord(bringQuery)
                case .all: bringQuery = ""
                }
                renderBring()
            case .bringPick(let label, let line):
                let index = ClipboardStrip.labels.firstIndex(of: label) ?? 0
                landBring(strip.shownBring.indices.contains(index) ? strip.shownBring[index] : nil,
                          line: line, rank: index)
            case .bringCommit(let line):
                landBring(strip.shownBring.first, line: line, rank: 0)
            case .bringSourceShow:
                bringSourceTyped = ""
                bringSourceSelection = 0
                renderBring()
            case .bringSourceType(let text):
                bringSourceTyped = (bringSourceTyped ?? "") + text
                bringSourceSelection = 0
                renderBring()
            case .bringSourceDelete(let scope):
                let typed = bringSourceTyped ?? ""
                switch scope {
                case .character: bringSourceTyped = String(typed.dropLast())
                case .word: bringSourceTyped = Clipboard.droppingLastWord(typed)
                case .all: bringSourceTyped = ""
                }
                bringSourceSelection = 0
                renderBring()
            case .bringSourceMove(let delta):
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
                // esc steps back to Keep, on the same panel.
                if case .paste = core.state { returningToKeep = true } else {
                    // Bring was where the opening ended.
                    recordStripSession()
                    carriedIntoKeep = []
                    stopWatchingClicks()
                    strip.hide()
                }
            case .pasteRecent(let label, let action):
                noteStripKey()
                // The label names a position, not a card — one index
                // lookup answers it.
                let index = ClipboardStrip.labels.firstIndex(of: label)
                let clip = index.flatMap { index in
                    strip.shownRecents.indices.contains(index) ? strip.shownRecents[index] : nil
                }
                actOnClip(clip, action: action,
                          source: pasteQuery == nil ? "label" : "search", rank: index)
            case .pastePinned(let slot, let action):
                noteStripKey()
                actOnClip(strip.shownPins[slot], action: action, source: "pin", rank: slot)
            case .pasteSearchBegin:
                noteStripKey()
                pasteQuery = ""
                pasteSelection = 0
                renderStrip()
            case .pasteSearchEnd:
                // One escape ends the whole search: the words and the
                // source together.
                pasteQuery = nil
                pasteSource = nil
                renderStrip()
            case .pasteSearchType(let text):
                noteStripKey()
                stripSession?.typed += text.count
                pasteQuery = (pasteQuery ?? "") + text
                pasteSelection = 0
                renderStrip()
            case .pasteSearchPaste:
                // ⌘V into the band: the pasteboard's text, folded to one
                // line, joins the query the way it joins any input.
                noteStripKey()
                let pasted = Clipboard.pastedQuery(
                    SystemEvents.pasteboard.string(forType: .string) ?? "")
                guard !pasted.isEmpty else { break }
                stripSession?.typed += pasted.count
                pasteQuery = (pasteQuery ?? "") + pasted
                pasteSelection = 0
                renderStrip()
            case .selectPaste:
                select.paste(SystemEvents.pasteboard.string(forType: .string) ?? "")
            case .pasteSearchDelete(let scope):
                noteStripKey()
                let query = pasteQuery ?? ""
                switch scope {
                case .character: pasteQuery = String(query.dropLast())
                case .word: pasteQuery = Clipboard.droppingLastWord(query)
                case .all: pasteQuery = ""
                }
                pasteSelection = 0
                renderStrip()
            case .pasteSearchMove(let delta):
                noteStripKey()
                pasteSelection = max(0, min(strip.shownRecents.count - 1, pasteSelection + delta))
                renderStrip()
            case .pasteSearchCommit(let action):
                noteStripKey()
                let target = strip.shownRecents.indices.contains(pasteSelection)
                    ? strip.shownRecents[pasteSelection] : nil
                actOnClip(target, action: action, source: "search", rank: pasteSelection)
            case .pastePanelShow:
                noteStripKey()
                showClipPanel()
            case .pastePanelDismiss:
                panelClip = nil
                if case .paste = core.state { renderStrip() }
            case .pastePanelAct(let panelAction):
                performPanel(panelAction)
            case .pasteDoorClose(let reason):
                // Ended from outside its own two keys: as escape would.
                draft.cancel(reason: reason)
            case .pasteImageShow:
                noteStripKey()
                if let clip = panelClip { openImageDoor(clip) } else { imageDoorClosed() }
            case .pasteImageClose(let reason):
                closeImageDoor(reason: reason)
            case .pasteImageMove(let key, let fast):
                imageDoor.move(key, fast: fast)
            case .pasteImageZoom(let zoomIn):
                imageDoor.zoom(in: zoomIn)
            case .pasteSourceShow:
                noteStripKey()
                sourceTyped = ""
                sourceSelection = 0
                renderStrip()
            case .pasteSourceType(let text):
                noteStripKey()
                sourceTyped = (sourceTyped ?? "") + text
                sourceSelection = 0
                renderStrip()
            case .pasteSourceDelete(let scope):
                noteStripKey()
                let typed = sourceTyped ?? ""
                switch scope {
                case .character: sourceTyped = String(typed.dropLast())
                case .word: sourceTyped = Clipboard.droppingLastWord(typed)
                case .all: sourceTyped = ""
                }
                sourceSelection = 0
                renderStrip()
            case .pasteSourceMove(let delta):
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
                if pasteQuery == nil { pasteQuery = "" }
                pasteSelection = 0
                renderStrip()
            case .pasteSourceClose:
                sourceTyped = nil
                if case .paste = core.state { renderStrip() }
            case .pasteNameBegin(let fresh):
                beginNaming(fresh: fresh)
            case .pasteNameType(let text):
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
            case .pasteNameDelete(let scope):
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
            case .pasteNameMove(let slot):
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
            case .pasteSaveType(let text):
                noteStripKey()
                stripSession?.typed += text.count
                saveName += text
                renderStrip()
            case .pasteSavePaste:
                noteStripKey()
                let pasted = Clipboard.pastedQuery(
                    SystemEvents.pasteboard.string(forType: .string) ?? "")
                guard !pasted.isEmpty else { break }
                stripSession?.typed += pasted.count
                saveName += pasted
                renderStrip()
            case .pasteSaveDelete(let scope):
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
                // The walk's inside step completes when the mode ends, by
                // a press or by escape. Entry alone proved nothing was seen.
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
            case .showDraft(let door):
                draft.open(door: door)
                walkSignal?(.draftOpened)
            case .draftPosture(let door):
                draft.posture(door: door)
            case .openWindowChooser:
                if let app = actions.focusedAppInfo() {
                    searcher.showWindowChooser(pid: app.pid, appName: app.name)
                }
            case .maximizeFocused(let beside):
                actions.maximizeFocused(beside: beside)
            case .enterScroll:
                // The session starts here, after the exit of the one it
                // replaces (`lode backtick` inside scroll) and before the guide
                // that reads it. Then the watch for the hand leaving the
                // keys.
                runPendingEntry()
                watchScrollInterrupts()
            case .scrollGuide:
                showScrollPill()
            case .scrollExit(let reason):
                select.clearAimMark()
                stopWatchingScrollInterrupts()
                scroller.exit(reason: reason)
                pill.hide()
                walkSignal?(.scrollEnded)
            case .scrollDirectionDown(let key, let fast):
                scroller.directionKeyDown(key, fast: fast)
            case .scrollDirectionUp(let key):
                scroller.directionKeyUp(key)
            case .scrollHalfPage(let down):
                scroller.page(down: down, fraction: 0.5)
            case .scrollFullPage(let down):
                scroller.page(down: down, fraction: 1)
            case .scrollTapG:
                scroller.tapG()
            case .scrollToBottom:
                scroller.toEnd(bottom: true)
            case .scrollToSide(let left):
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
            case .indexJump(let digit):
                actions.indexJump(digit)
            case .reorder(let digit):
                actions.reorderFocused(toDigit: digit)
            case .moveDisplay(let direction, let beside):
                actions.moveFocusedDisplay(direction: direction, beside: beside)
            case .summonGraph(let letters, let beside, let phrase):
                if case .leaf(let target) = config.graph.resolve(letters) {
                    if phrase.joins {
                        // A letter joining a phrase: counted and logged. Its
                        // placement rides its phrase's first step, by id.
                        observations?.verbUsed("chord", at: clock.now())
                        Log.info("chord", ["letters": letters.joined()])
                    }
                    actions.summon(target, beside: beside, via: .graph, phrase: phrase)
                    walkSignal?(.graphSummon)
                }
            case .flash(let text):
                hud.flash(text)
            case .showGuide(let kind, let letters, let deleting, let note):
                guideWork?.cancel()
                guideWork = nil
                if note != nil, kind == .graph {
                    guideFade.stumbled(prefix: letters, at: clock.now())
                }
                let delay = guideDelay(kind: kind, letters: letters,
                                       deleting: deleting, note: note)
                if delay <= 0 {
                    showGuide(kind: kind, letters: letters, deleting: deleting, note: note)
                } else {
                    // The chain state is already advanced and visible in
                    // the menu bar; only the map waits, and only while the
                    // hand is being given its chance to recall. A fluent
                    // completion cancels the paint entirely.
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.guideWork = nil
                        guard case .chain(let k, let l, let d) = self.core.state,
                              k == kind, l == letters, d == deleting else { return }
                        self.showGuide(kind: kind, letters: letters,
                                       deleting: deleting, note: note)
                    }
                    guideWork = work
                    clock.after(delay, work)
                }
            case .hideGuide:
                guideWork?.cancel()
                guideWork = nil
                hud.hide()
            }
        }
        return pass ? event.map { Unmanaged.passUnretained($0) } : nil
    }

    // MARK: - Peek (hold lode to see your world)

    private func handleFlagsChanged(_ event: CGEvent) {
        let (held, _) = classify(event.flags)
        // The phrase ends with the thumb: letters after this are single
        // summons again. Lode is the grammar's to keep, read here from
        // every flags change, so a release lost to an outage heals here.
        let keycode = event.getIntegerValueField(.keyboardEventKeycode)
        let lodeKey = Keys.modifier(for: keycode).map { !$0.isDisjoint(with: [.command, .control, .option]) } ?? false
        let freshHold = LodePhase.isFreshHold(from: core.lode, held: held, lodeKey: lodeKey)
        core.lode(held: held)
        // The thumb going down is the hold taking over from any tap
        // before it; a tap is armed only on the way up.
        if freshHold { disarm() }
        // Shift is live while a direction key is held: pressing it mid-glide
        // sprints, releasing it settles, without lifting the key.
        if case .scroll = core.state {
            scroller.shiftChanged(event.flags.contains(.maskShift))
        }
        // Over Keep, a held modifier shows on every card what it would
        // paste: `⌥` the chords, `⌃` the readings, `⇧` as copied. Lode is
        // a gesture, not a form, and changes nothing here.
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
            // Inside a chain the stamps are the measurement — leave them.
            // Inside any other mode there is no chain to clock, and the
            // clock from before the mode must not survive it: a summon
            // that exits the mode would read the minutes-old stamp as one
            // enormous pause.
            let chaining: Bool
            if case .chain = core.state { chaining = true } else { chaining = false }
            if freshHold, !chaining {
                chainStamps = []
                chainLetters = []
                chainSawPeek = false
            }
            return
        }
        if held {
            // The clock for a chain starts when lode goes down, not when the
            // first letter arrives — and only when it goes *down*: a shift
            // pressed mid-hold lands here too, and restamping on it
            // under-measured exactly the shifted gestures.
            if freshHold {
                chainStamps = [clock.now()]
                chainLetters = []
                chainSawPeek = false
            }
            guard peekWork == nil, !isPeeking, !anyBarVisible else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.core.isIdle, !self.anyBarVisible else { return }
                self.isPeeking = true
                self.lastActivityAt = self.clock.now()
                self.onSurfaceClaimed?()
                // The peek is the root guide: lode held, its map. The verbs
                // it once listed in a footer live on the sheet, behind lode ?.
                self.hud.showGuide(keys: ["lode"], rows: self.actions.graphGuideRows(self.config.graph))
                self.badges.show(self.actions.indexBadgeItems())
            }
            peekWork = work
            clock.after(0.45, work)
        } else {
            cancelPeek(hideGuide: isPeeking)
        }
    }

    private func cancelPeek(hideGuide: Bool) {
        peekWork?.cancel()
        peekWork = nil
        if isPeeking {
            isPeeking = false
            badges.hide()
            // The peek's own guide: a flash that arrived while lode was
            // down is not the peek's to take with it.
            if hideGuide { hud.hide(.guide) }
        }
    }

    // MARK: - Tap (tap lode to arm the next key)

    /// A tap has just completed: the next key is a gesture for
    /// `armSeconds`, and nothing appears on screen.
    ///
    /// A mark saying lode is armed was built and taken out again. Nine
    /// gestures in ten strike inside 300 ms, so it would have been
    /// motion on almost every one; and what bounds the invisible state
    /// is the second the arm lives, not something the eye has to find —
    /// a tap the hand forgets is gone before it can cost anything. The
    /// hold keeps the map, which is the surface that has a job.
    private func arm() {
        armedAt = clock.now()
        armExpiry?.cancel()
        let expire = DispatchWorkItem { [weak self] in self?.disarm() }
        armExpiry = expire
        clock.after(Self.armSeconds, expire)
    }

    /// The arm is spent, cancelled, or expired. Always silent.
    private func disarm() {
        guard armedAt != nil else { return }
        armedAt = nil
        armExpiry?.cancel()
        armExpiry = nil
    }

    // MARK: - Idle presses

    // MARK: - Chain presses

    // MARK: - Scroll mode

    /// The lens ends when the hand reaches for the pointer. A click, or a
    /// wheel burst of the hand's own — never Lodestar's synthesized wheel,
    /// told apart by the posting pid the way the pulse tells them — means
    /// the keys are no longer what is scrolling, and a mode left up would
    /// swallow the typing that follows the click. The strip already ends
    /// itself on a click for the same reason.
    private var scrollClickMonitor: Any?
    private var scrollWheelMonitor: Any?

    private func watchScrollInterrupts() {
        if scrollClickMonitor == nil {
            scrollClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                DispatchQueue.main.async { self?.pointerInterrupted(.click) }
            }
        }
        if scrollWheelMonitor == nil {
            scrollWheelMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) {
                [weak self] event in
                guard let cg = event.cgEvent, Coach.isHumanOrigin(
                    sourceStateID: cg.getIntegerValueField(.eventSourceStateID),
                    postingPID: cg.getIntegerValueField(.eventSourceUnixProcessID)
                ) else { return }
                DispatchQueue.main.async { self?.pointerInterrupted(.wheel) }
            }
        }
    }

    private func stopWatchingScrollInterrupts() {
        if let scrollClickMonitor { NSEvent.removeMonitor(scrollClickMonitor) }
        if let scrollWheelMonitor { NSEvent.removeMonitor(scrollWheelMonitor) }
        scrollClickMonitor = nil
        scrollWheelMonitor = nil
    }

    /// The pointer moved on its own while the lens was up. The seam the
    /// monitors call and a stage can call directly.
    func pointerInterrupted(_ reason: ScrollExit) {
        _ = apply(core.leaveScroll(reason: reason), event: nil)
    }

    /// Scroll's pill: standing while nothing has been said, folded to the
    /// aimed word once something has. The word is shown on the glass and
    /// never logged. Every key the mode owns is on the sheet, lode ?.
    private func showScrollPill() {
        pill.show(ModePill.State(mode: .scroll, app: scroller.appName, icon: scroller.appIcon,
                                 listening: false, text: scroller.aimLabel.map { String($0.prefix(24)) }))
    }

    /// The keys a lens owns, for the sheet on ? while that lens is up.
    /// Idle gets the whole system.
    func cheatSections(for state: EngineCore.State) -> [CheatSheet.Section] {
        let leaving = GuideRow(key: "esc", label: "Leave the mode · any other lode verb acts and leaves")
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
                GuideRow(key: "⇧A…Z", label: "Pick a chip when several match"),
                GuideRow(key: "⌫", label: "Back one letter"),
                GuideRow(key: "⌘V", label: "Search for what the pasteboard says"),
                GuideRow(key: "?", label: "This sheet"),
                GuideRow(key: "esc", label: "Back to scroll, aim unchanged"),
            ])]
        case .hints:
            return [.init(header: "Click", rows: [
                GuideRow(key: "a…z", label: "Type what you see · matches wear chips"),
                GuideRow(key: "⇧A…Z", label: "Click the chip's word · ⌃⇧ right-clicks it"),
                GuideRow(key: "⌫", label: "Back one letter"),
                GuideRow(key: "⌘V", label: "Search for what the pasteboard says"),
                GuideRow(key: "⇧;", label: "On entry: chain clicks, one after another"),
                GuideRow(key: "?", label: "This sheet"),
                leaving,
            ])]
        case .paste(let searching) where !searching:
            return [.init(header: "Keep", rows: [
                GuideRow(key: "⏎", label: "Paste the lit card, the latest"),
                GuideRow(key: "J…A", label: "Paste the card over that key · ⇧ as copied · ⌃ its reading"),
                GuideRow(key: "1…4", label: "Paste the keepsake in that place"),
                GuideRow(key: "⌘J…A", label: "The card's actions: keep, edit, delete, save"),
                GuideRow(key: "/", label: "Search the clips · ⌥ and a letter pastes a match · ⏎ the best"),
                GuideRow(key: "⇥", label: "Only the clips from one app"),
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
        case .select where select.door == .editor:
            return [.init(header: "Editor", rows: [
                GuideRow(key: "⏎", label: "Fix every mark · ⌫ then takes them all back"),
                GuideRow(key: "a…z", label: "Fix the mark with this letter"),
                GuideRow(key: "⇧A…Z", label: "Leave it as written"),
                GuideRow(key: "⌥A…Z", label: "Learn the word"),
                GuideRow(key: "⌫", label: "Take the last fix back"),
                GuideRow(key: "?", label: "This sheet"),
                leaving,
            ])]
        case .select:
            return [.init(header: "Select", rows: [
                GuideRow(key: "a…z", label: "Type what you see · a unique match anchors on its own"),
                GuideRow(key: "⇧A…Z", label: "Anchor the start · again for the far end"),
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

    // MARK: - Guide

    /// How long this guide paint should wait. Zero for everything except
    /// a clean mid-chain graph guide over a learned subtree — and zero
    /// whenever the panel already shows a guide, because delaying an
    /// *update* would leave a stale map standing, which is worse than any
    /// map at all.
    private func guideDelay(kind: ChainKind, letters: [String],
                            deleting: Bool, note: String?) -> TimeInterval {
        guard kind == .graph, note == nil, !deleting, config.guideFade,
              hud.owner != .guide, let observations else { return 0 }
        guard case .deeper(let node) = config.graph.resolve(letters) else { return 0 }
        let leaves = node.leaves().map { letters + $0.chain }
        return guideFade.delay(prefix: letters, leaves: leaves,
                               observations: observations.observations, now: clock.now())
    }

    private func showGuide(kind: ChainKind, letters: [String], deleting: Bool, note: String?) {
        let typed = letters
        switch kind {
        case .graph:
            var rows: [GuideRow] = []
            if case .deeper(let node) = config.graph.resolve(letters) {
                rows = actions.graphGuideRows(node)
            } else if letters.isEmpty {
                rows = actions.graphGuideRows(config.graph)
            }
            hud.showGuide(keys: ["lode"] + typed, rows: rows, footer: note)
        case .breath:
            var rows = actions.breathGuide(prefix: letters.joined())
            if letters.isEmpty && !deleting {
                rows.insert(GuideRow(key: "'", label: "Update the latest breath"), at: 0)
            }
            // The header is every key pressed so far, ⌫ included: a delete
            // armed is a key that was typed, and reads as one.
            let keys = ["lode", "'"] + (deleting ? ["⌫"] : []) + typed
            hud.showGuide(mark: BarTheme.breathGlyph, keys: keys, rows: rows, footer: note)
        }
    }

    /// Everything on one sheet, from live config and state.
    private func cheatSections() -> [CheatSheet.Section] {
        // A gesture the hand has not fired in a season draws quiet and
        // names the line that would retire it. The sheet says it; nothing
        // turns off on its own.
        let disabled = Set(Gestures.roster
            .filter { !$0.keys.isEmpty && Set($0.keys).isSubset(of: config.disabledGestures) }
            .map(\.name))
        let dormant = observations.map {
            Dictionary(uniqueKeysWithValues: Advisor.dormantGestures(
                $0.observations, disabled: disabled, now: clock.now()).map { ($0.name, $0.days) })
        } ?? [:]
        func row(_ key: String, _ label: String, gesture: String? = nil) -> GuideRow {
            guard let gesture, let days = dormant[gesture] else { return GuideRow(key: key, label: label) }
            return GuideRow(key: key, label: label + " · unused \(days) days · gestures.\(gesture) false frees it",
                            dimmed: true)
        }
        let verbs: [GuideRow] = [
            row("␣", "Launcher", gesture: "launcher"),
            row("⏎", "Ask: links · domains · search", gesture: "web-bar"),
            row(".", "Draft: speak, ⏎ pastes · ⇧. revises the field", gesture: "draft"),
            row("-", "Commands: the frontmost app's menus", gesture: "commands"),
            row("⇥", "Editor: a letter fixes each mark · ⇧⇥ windows of the focused app"),
            row("1…9", "Jump to window by position", gesture: "index-jump"),
            row("0", "The focused window fills the display · ⇧0 beside", gesture: "maximize"),
            row("\\", "Flip layout orientation", gesture: "flip-orientation"),
            row("`", "Scroll mode: j/k · h/l · d/u · gg/G · 0/$ · / aims · ⇧ for more", gesture: "scroll"),
            row(";", "Click hints: ⇧; chains · ⇧label right-clicks", gesture: "hints"),
            row("/", "Select text: ⇧letter anchors · ⌘C takes that word", gesture: "select"),
            row("← →", "Undo · redo the layout", gesture: "layout-undo"),
            row("⇧1…9", "Slide the focused window to that position"),
            row("[ ]", "Move window to prev/next display · ⇧ beside", gesture: "display-move"),
            row("'", "Breaths: ' ' updates latest"),
            row("hold", "Peek the graph + window indexes"),
            row("G B", "Two letters under one hold: side by side · three make columns"),
            row(",", "Settings"),
            row("?", "This sheet, whenever you forget"),
            row("⇧⌘V", "Clipboard: label pastes · ⇧ as copied · ⌘ actions · / search"),
            row("esc", "Clear a chain"),
        ]
        return [
            .init(header: "Verbs", rows: verbs),
            .init(header: "Graph", rows: actions.graphCheatRows(config.graph, prefix: [])),
            .init(header: "Breaths", rows: actions.breathGuide(prefix: "")),
        ]
    }

    /// The settings window's keys, on the sheet: a slow surface with its
    /// own key handling, so it asks the engine for the glass rather than
    /// drawing a legend of its own.
    /// Whether the settings window is up: lode ? there shows its keys.
    var settingsUp: () -> Bool = { false }

    /// The keys of wherever the hand is. One door, lode ?, and what it
    /// opens depends on what is standing: a bar's keys, the settings
    /// window's, a lens's, or at idle the whole system.
    func sheetSections() -> [CheatSheet.Section] {
        if draft.isOpen {
            return Self.draftSections(style: draft.sessionStyle, editor: draft.vim.mode, card: draft.editingClip != nil)
        }
        if settingsUp() { return Self.settingsSections }
        if searcher.isVisible { return Self.launcherSections }
        if webBar.isVisible { return Self.askSections }
        if commandsBar.isVisible { return Self.commandsSections }
        return cheatSections(for: core.state)
    }

    /// lode ?: a standing bar grows to hold its keys, a lens's pill grows
    /// to hold its own, and with nothing standing the sheet is its own
    /// panel at the middle of the screen.
    private func toggleKeys() {
        // The draft stands over everything while it is open, and it owns
        // the keys the hand is actually holding.
        if draft.isOpen {
            draft.toggleKeys(sheetSections())
            return
        }
        for bar in [searcher, webBar, commandsBar] as [BarSurface] where bar.isVisible {
            bar.toggleKeys(sheetSections())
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
        for bar in [searcher, webBar, commandsBar] as [BarSurface] { bar.hideKeys() }
        pill.hideKeys()
    }

    /// The draft's own keys. The legend that used to sit under the text
    /// said three of these and had room for no more; behind `lode ?`
    /// there is room for the editor the draft actually is.
    static func draftSections(style: Draft.EditingStyle, editor: Vim.Mode, card: Bool) -> [CheatSheet.Section] {
        let commit = card ? "Save to the card" : "Paste where ⏎ lands"
        let leave = card ? "Back to the clipboard" : "Close, kept in the clipboard"
        switch editor {
        case .insert:
            // No typing group. ⌘Z, ⌘A and ⌥⌫ are the Mac's keys, not
            // Lodestar's, and a sheet that spends a column saying undo is
            // ⌘Z is a column nobody reads. The doors are named for what
            // they do from in here: inside an open draft `lode .` turns
            // the microphone on and `lode ⇧.` turns it off.
            return [
                .init(header: "Draft", rows: [
                    GuideRow(key: "⏎", label: commit),
                    GuideRow(key: "⇧⏎", label: "Start a new line"),
                    // Standard has no normal mode to start editing in.
                    GuideRow(key: "esc", label: style == .vim ? "Stop typing, start editing" : leave),
                ]),
                .init(header: "Dictation", rows: [
                    GuideRow(keys: ["lode", "."], label: "Turn dictation on"),
                    GuideRow(keys: ["lode", "⇧."], label: "Turn dictation off"),
                ] + (style == .standard && !card
                     ? [GuideRow(key: "⇧← ⇧→", label: "Select, then speak to replace it")] : [])),
            ]
        case .normal:
            // The verbs stand alone and the group says what follows them.
            // Naming a verb by an example of itself teaches one
            // combination and hides the rule.
            return [
                .init(header: "Draft", rows: [
                    GuideRow(key: "⏎", label: commit),
                    GuideRow(key: "i a", label: "Back to typing, before or after"),
                    GuideRow(key: "zo zc", label: "The whole text · three lines"),
                    GuideRow(key: "esc", label: leave),
                ]),
                .init(header: "Move", rows: [
                    GuideRow(key: "h j k l", label: "Left, down, up, right"),
                    GuideRow(key: "w b", label: "Forward a word · back one"),
                    GuideRow(key: "0 $", label: "Start of the line · end of it"),
                    GuideRow(key: "f t", label: "Onto · just before a letter"),
                ]),
                .init(header: "Change", rows: [
                    GuideRow(key: "d c y", label: "Delete · change · copy, then a move"),
                    GuideRow(key: "i a", label: "Inside · around, after a verb"),
                    GuideRow(key: "q b", label: "Any quote · any bracket"),
                    GuideRow(keys: ["s", "a"], label: "Wrap · sd unwrap · sr swap"),
                    GuideRow(key: "crp crc crs", label: "A name in code: PascalCase · camelCase · snake_case · cr- kebab"),
                ]),
                // The editor's marks, by vim's own spelling keys.
                .init(header: "Marks", rows: [
                    GuideRow(key: "]s [s", label: "Next mark · the one before"),
                    GuideRow(key: "z=", label: "Take its fix"),
                    GuideRow(key: "zg", label: "Learn the word"),
                ]),
            ]
        case .visual:
            return [
                .init(header: "Selection", rows: [
                    GuideRow(key: "d c y", label: "Delete, change, copy it"),
                    GuideRow(key: "h j k l", label: "Grow it · w b by word"),
                    GuideRow(keys: ["s", "a"], label: "Wrap it in quotes or brackets"),
                    GuideRow(key: "esc", label: "Back to normal mode"),
                ]),
                .init(header: "Draft", rows: [
                    GuideRow(key: "⏎", label: commit),
                ]),
            ]
        }
    }

    static let everywhereSection = CheatSheet.Section(header: "Everywhere", rows: [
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
        ]), everywhereSection]

    static let launcherSections: [CheatSheet.Section] = [
        .init(header: "Launcher", rows: [
            GuideRow(key: "⏎", label: "Open"),
            GuideRow(key: "⇧⏎", label: "Open beside"),
            GuideRow(key: "⇥", label: "The app's windows"),
            GuideRow(key: "⌘K", label: "Bind the app to a key"),
            GuideRow(key: "⌫", label: "Back up"),
            GuideRow(key: "esc", label: "Close"),
        ]), everywhereSection]

    static let askSections: [CheatSheet.Section] = [
        .init(header: "Ask", rows: [
            GuideRow(key: "⏎", label: "Open"),
            GuideRow(key: "⇧⏎", label: "Open beside"),
            GuideRow(key: "⌘K", label: "Open somewhere else once, link, or route"),
            GuideRow(key: "esc", label: "Close"),
        ]), everywhereSection]

    static let commandsSections: [CheatSheet.Section] = [
        .init(header: "Commands", rows: [
            GuideRow(key: "⏎", label: "Run"),
            GuideRow(key: "esc", label: "Close"),
        ]), everywhereSection]

    /// The sheet came down because the settings window's escape asked;
    /// true when there was one to take down.
    func dismissSheet() -> Bool {
        guard cheatVisible else { return false }
        dismissKeys()
        return true
    }

    /// For the SIGUSR1 diagnostics dump.
    var stateDescription: String {
        switch core.state {
        case .idle: return "idle\(isPeeking ? "+peek" : "")"
        case .chain(let kind, let letters, let deleting):
            return "chain(\(kind), '\(letters.joined())'\(deleting ? ", deleting" : ""))"
        case .scroll:
            return "scroll"
        case .scrollAim:
            return "scroll+aim"
        case .hints(let sticky):
            return "hints\(sticky ? "(sticky)" : "")"
        case .select:
            return "select"
        case .paste(let searching):
            return "paste\(searching ? "(searching)" : "")"
        case .pastePanel:
            return "paste(panel)"
        case .pasteDoor:
            return "paste(door)"
        case .pasteImage:
            return "paste(image)"
        case .pasteSave:
            return "paste(save)"
        case .pasteSource:
            return "paste(source)"
        case .pasteName:
            return "paste(name)"
        case .bring(let listing):
            return listing ? "bring(listing)" : "bring"
        }
    }
}

// MARK: - The world, as the grammar sees it

extension HotkeyEngine: EngineWorld {
    func resolveGraph(_ letters: [String]) -> GraphResolution {
        switch config.graph.resolve(letters) {
        case .leaf: return .leaf
        case .deeper: return .deeper
        case .miss: return .miss
        }
    }

    /// The ledger answers this, not a stored tombstone — see
    /// `Observations.supersededBy`. Reached only when the graph missed,
    /// which is rare, so the walk costs nothing worth caching.
    func supersededBy(_ letters: [String]) -> String? {
        observations.map { Coach.supersededBy(observations: $0.observations, letters: letters) } ?? nil
    }

    func breathGo(_ letters: [String]) -> ChainStep { actions.breathChain(letters) }
    func breathBind(_ letters: [String]) -> ChainStep { actions.bindBreath(letters) }
    func breathDelete(_ letters: [String]) -> ChainStep { actions.deleteBreathStep(letters) }
    func breathUpdateLatest() -> ChainStep { actions.updateLatestBreath() }

    /// Something new landed on the pasteboard. If the strip is up it is a
    /// live view, so it shows the arrival immediately — copy with the cards
    /// open and the new clip is simply the first one.
    private func refreshStripIfOpen() {
        switch core.state {
        case .paste, .pastePanel, .pasteDoor, .pasteImage, .pasteSave, .pasteSource, .pasteName: renderStrip()
        default: break
        }
    }

    /// Redraw the strip for the current query and selection. Cheap: the
    /// previews are already in memory and the thumbnails already decoded.
    private func renderStrip() {
        // The image door covers the display; the strip is not drawn under
        // it, and comes back the moment the door closes.
        guard imageDoorClip == nil else { return }
        let history = clipboard.history
        let recents = stripClips(history)
        pasteSelection = max(0, min(pasteSelection, max(0, min(recents.count, ClipboardStrip.labels.count) - 1)))

        // One band, whichever of its three jobs applies right now.
        let band: ClipboardStrip.Band
        if let clip = panelClip {
            band = .actions(Self.panelActions(for: clip, finderInFront: Self.finderInFront))
        } else if let clip = saveClip {
            band = .save(name: saveName, offered: clipboard.offeredImageName(for: clip),
                         folder: clipboard.saveFolder)
        } else if let query = pasteQuery {
            band = .search(query)
        } else {
            band = .none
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
        // The search, measured: the last query's answer count stands
        // until the strip closes, whichever way the band went.
        if pasteQuery != nil { stripSession?.matches = recents.count }
        stripSession?.visible = strip.shownRecents.count
        stripSession?.recents = history.recents.count
    }

    /// What the cards are drawn from, kept while nothing it depends on has
    /// moved: the history (its generation), the source and the words. A
    /// key that only moves the selection redraws the same cards, and
    /// searching the whole history again for them was most of its cost.
    private func stripClips(_ history: ClipboardStore) -> [Clipboard.Clip] {
        if let memo = stripMemo, memo.generation == history.generation,
           memo.source == pasteSource, memo.query == pasteQuery { return memo.clips }
        stripSearches += 1
        // The source narrows first, then the words rank what is left: an
        // empty search with a source is that app's clips, newest first.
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

    /// The states in which Keep's cards are what the hand is looking at.
    static func isKeepState(_ state: EngineCore.State) -> Bool {
        switch state {
        case .paste, .pastePanel, .pasteName, .pasteSource: return true
        default: return false
        }
    }

    // MARK: - Bring

    func enterBring(carryingQuery: Bool) -> Bool {
        // The app the text will land in: whatever was in front when Bring
        // opened, never Lodestar itself.
        guard let front = bringFront(), front != getpid() else { return false }
        bringTarget = front
        // Turning Keep to Bring is something Keep did, not a Keep abandoned.
        if stripSession != nil {
            let named = stripSession?.outcome
            stripSession?.outcome = ("acted", "bring", "bring", named?.rank)
        }
        bringQuery = carryingQuery ? (pasteQuery ?? "") : ""
        bringSource = nil
        bringSourceTyped = nil
        bringOpenedAt = ContinuousClock.now
        if carryingQuery { strip.hide() }
        if bringWindows == nil {
            bringReader.onUpdate = { [weak self] in
                // Windows land in bursts: one redraw for each burst.
                guard let self, !self.bringRedrawPending else { return }
                self.bringRedrawPending = true
                onMain(after: .milliseconds(60)) { [weak self] in
                    guard let self else { return }
                    self.bringRedrawPending = false
                    guard case .bring = self.core.state else { return }
                    self.renderBring()
                }
            }
            bringReader.start(front: bringTarget, excluded: clipboard.excludedApps,
                              patterns: clipboard.excludedPatterns)
        }
        watchClicks()
        // Asked from inside the grammar's keystroke, so the state is not
        // read here: it is about to become Bring.
        renderBring(opening: true)
        return true
    }

    private var bringRead: [BringReader.Window] { bringWindows?() ?? bringReader.windows }

    private func bringCorpus() -> (sources: [Bring.Source], lines: [Bring.Line]) {
        let windows = bringRead
        let key = "\(windows.count)|\(bringSource ?? "")"
        if let index = bringIndex, index.key == key { return (index.sources, index.lines) }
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

    /// The apps Bring has read, alphabetical, each with how many of its
    /// lines answer the words typed (or how many windows, before any).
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
            || $0.name.lowercased().split(separator: " ").contains { $0.hasPrefix(typed) } }
    }

    private func renderBring(opening: Bool = false) {
        if !opening { guard case .bring = core.state else { return } }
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

    /// The text goes where the hand was: Bring closes first so nothing of
    /// it is on the glass, then the token, or with ⇧ the line, is typed
    /// into the app that was in front. The pasteboard is never touched.
    private func landBring(_ match: Bring.Match?, line: Bool, rank: Int) {
        guard let match else {
            hud.flash(bringQuery.count < Bring.minimumQuery ? "✕ type what you saw first" : "✕ nothing there to bring")
            return
        }
        let text = line ? match.lineText : match.tokenText
        let target = bringTarget
        strip.hide()
        // The text goes only where the hand was: if another app has come
        // in front since, nothing is typed into it unseen.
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

    /// Keep's whole block, as it stands, against the focused field: a
    /// word in the log per open, so how often Keep covers the caret is a
    /// count rather than a guess.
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

    /// The list of sources: All apps, then every app a clip came from,
    /// alphabetically, with how many clips each holds; narrowed by what
    /// was typed into the list, by the start of any word in the name.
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

    /// `K` on a clip keeps it in the free place, or `R` on a keepsake
    /// renames it: either way the name is written in the card's place,
    /// offered from the clip's own words and standing selected.
    private func beginNaming(fresh: Bool) {
        noteStripKey()
        guard let clip = panelClip else { core.doorClosed(); return }
        // The actions are done: the menu goes before the name is drawn.
        panelClip = nil
        let snapshot = clipboard.history.keepsakes()
        var placed = true
        if fresh {
            if !clipboard.history.pin(clip.id) {
                // Full: Keep stays, and a place is chosen by its number.
                placed = false
                hud.flash("⌂ All four keepsake places are full\n[⌘][1] to [⌘][4] replaces one")
            }
            let named = stripSession?.outcome
            stripSession?.outcome = ("acted", named?.source, "keep", named?.rank)
        } else {
            // Renaming a keepsake is something the panel did, not a panel
            // opened and left: it was recorded as an abandoned opening.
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
            if case .paste = core.state { renderStrip() }
            return
        }
        clipboard.history.name(current.id, current.text)
        if case .paste = core.state { renderStrip() }
    }

    /// `esc` while naming: a clip kept just now is let go again; a
    /// keepsake being renamed keeps the name and place it had.
    private func cancelNaming() {
        guard let current = naming else { return }
        naming = nil
        clipboard.history.restoreKeepsakes(current.keepsakesBefore)
        if case .paste = core.state { renderStrip() }
    }

    /// The rare half of a card's life. The strip draws these beside the
    /// card they act on — a pin's to its right, a recent's above it — and
    /// lights that card at the same weight, so the menu and its subject
    /// read as one object rather than two.
    /// Benign first, destructive after — the strip draws the rule between
    /// them, so the order here is what puts an action on the right side of
    /// it.
    static func panelActions(for clip: Clipboard.Clip, finderInFront: Bool = false) -> [ClipboardStrip.Action] {
        var actions = [ClipboardStrip.Action(
            key: "k",
            label: clip.isPinned ? "Let go" : "Keep",
            symbol: clip.isPinned ? .unpin : .pin
        )]
        if clip.isPinned {
            actions.append(.init(key: "r", label: "Rename", symbol: .rename))
        }
        // Text cards open in the draft; a copy of files carries paths as
        // its text, and an image has none — it opens large instead, and
        // can be written to disk under a name.
        if clip.isEditable {
            actions.append(.init(key: "e", label: "Edit", symbol: .edit))
        }
        if clip.kind == .image {
            actions.append(.init(key: "e", label: "View",
                                 symbol: .expand))
            actions.append(.init(key: "s", label: "Save as",
                                 symbol: .save))
        }
        // One file is viewed large on the image door's glass; a group is not,
        // for the reason it does not open.
        if clip.pastesAsFiles, clip.itemCount == 1 {
            actions.append(.init(key: "e", label: "View",
                                 symbol: .expand))
        }
        // Files: where they are, what one opens in (a group does not open),
        // and, with the Finder in front, a move into the folder it shows,
        // which is the Finder's own Move Item Here, undone with ⌘Z there.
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

    /// The strip's first key, whichever it was — the hesitation the
    /// record keeps for every surface.
    private func noteStripKey() {
        guard stripSession != nil, stripSession?.firstKeyAt == nil else { return }
        stripSession?.firstKeyAt = clock.now()
    }

    private func performPanel(_ action: PanelAction) {
        guard let clip = panelClip else { return }
        let verb: String
        switch action {
        case .pin: verb = clip.isPinned ? "unpin" : "pin"
        case .delete: verb = "delete"
        case .excludeApp: verb = "exclude"
        case .edit: verb = "edit"
        case .reveal: verb = "reveal"
        case .open: verb = "open"
        case .moveHere: verb = "move"
        }
        let named = stripSession?.outcome
        stripSession?.outcome = ("acted", named?.source, verb, named?.rank)
        switch action {
        // Pin and delete stay here on purpose: both are in-memory edits with
        // a debounced save behind them, and delete already unlinks its files
        // off the main thread.
        case .pin: clipboard.togglePin(clip)
        case .delete: clipboard.history.delete(clip.id)
        case .excludeApp:
            if let bundleID = clipboard.excludeApp(of: clip) {
                // The set decides the very next capture, so it is written
                // now; only the config edit — read, parse, atomic replace —
                // waits for the tap to be done with the keyboard.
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

    /// One card, one verb. A panel action leaves the strip up; a paste has
    /// already closed it by the time this runs.
    /// The clip door: the card's whole text in the draft, standing above
    /// the strip with the card lit beneath it and the pin column stepped
    /// aside. What cannot open says why and leaves the strip as it was.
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

    /// The door closed on its own keys, or never opened: the strip is
    /// what the hand is looking at again, its search band as it was.
    private func clipDoorClosed() {
        doorClip = nil
        core.doorClosed()
        if case .paste = core.state { renderStrip() }
    }

    /// The image door: the card's pixels across the display, the strip
    /// gone beneath it until the door closes. The decode is off the tap —
    /// an image near the ceiling takes hundreds of milliseconds — and the
    /// door is drawn on the next turn; a key that arrives first finds the
    /// grammar already in the door and is answered by it. What cannot
    /// open says why and leaves the strip as it was.
    private func openImageDoor(_ clip: Clipboard.Clip) {
        if clip.pastesAsFiles { return openFileDoor(clip) }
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
        ].compactMap { $0 }.joined(separator: " · ")
        OffTap.run { [weak self] in
            guard let self, self.imageDoorClip?.id == clip.id else { return }
            guard let image = NSImage(data: data) else {
                self.hud.flash("✕ That image cannot be opened")
                self.imageDoorClosed(); return
            }
            self.imageDoor.show(image: image, pixels: pixels, caption: caption)
            Log.info("strip", ["door": "image", "width": Int(pixels.width),
                               "height": Int(pixels.height)])
        }
    }

    /// The same door for one file: where it is now is asked of the disk with
    /// a deadline, and what is shown is chosen by what the file is. The
    /// door's clip is set at once, so the strip stays gone and `S` is
    /// refused while the disk answers; a file that cannot be had says why
    /// and leaves the strip as it was.
    private func openFileDoor(_ clip: Clipboard.Clip) {
        panelClip = nil
        imageDoorClip = clip
        let named = stripSession?.outcome
        stripSession?.outcome = ("acted", named?.source, "view", named?.rank)
        strip.hide()
        let caption = Clipboard.fileDoorCaption(of: clip)
        OffTap.run { [weak self] in
            guard let self, self.imageDoorClip?.id == clip.id else { return }
            guard let places = self.clipboard.places(of: clip) else {
                self.hud.flash("✕ That disk did not answer in time")
                self.imageDoorClosed(); return
            }
            guard let url = places.first?.url else {
                self.hud.flash(ClipboardController.unreachable(places, count: 1))
                self.imageDoorClosed(); return
            }
            let shown = self.imageDoor.show(file: url, kind: clip.fileFacts?.first?.type, caption: caption)
            Log.info("strip", ["door": "file", "kind": shown.logName])
        }
    }

    /// The image door failed to open: back to the strip.
    private func imageDoorClosed() {
        imageDoorClip = nil
        core.doorClosed()
        if case .paste = core.state { renderStrip() }
    }

    /// The grammar closed the image door, from inside or out.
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

    /// `S` on an image: the band becomes the file's name. The card is
    /// whichever one is in hand — the panel's, or the door's.
    private func beginSave() {
        guard let clip = panelClip ?? imageDoorClip ?? saveClip else {
            core.doorClosed()
            if case .paste = core.state { renderStrip() }
            return
        }
        noteStripKey()
        saveClip = clip
        // The offered name is text, not a placeholder: the caret stands
        // at its end, so a name is edited rather than retyped, and ⌘⌫
        // clears it for a fresh one.
        saveName = clipboard.offeredImageName(for: clip)
        panelClip = nil
        renderStrip()
    }

    /// `⏎` in the band: written off the tap, under the name typed or the
    /// one offered.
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
        if case .paste = core.state { renderStrip() }
    }

    private func actOnClip(_ clip: Clipboard.Clip?, action: PasteAction,
                           source: String, rank: Int?) {
        guard let clip else {
            // Nothing behind that label. A paste closes the strip anyway; a
            // panel request must not strand the mode in a panel with no card.
            if action == .panel { core.dismissPastePanel() } else { strip.hide() }
            return
        }
        switch action {
        case .plain, .native:
            stripSession?.outcome = ("pasted", source,
                                     action == .native ? "native" : "plain", rank)
            // A paste from the search says how deep the card was: the
            // measure of what the nine visible recents could not show.
            if source == "search" {
                stripSession?.depth = clipboard.history.recents.firstIndex { $0.id == clip.id }
            }
            strip.hide()
            clipboard.paste(clip, action: action)
        case .reading:
            strip.hide()
            // A copy of files reads as its paths, found where they are now
            // at the moment of the paste.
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
            // The card is named now; the verb comes when the panel acts.
            stripSession?.outcome = ("abandoned", source, nil, rank)
            panelClip = clip
        }
    }

    /// Said instead of "nothing copied yet" while the history is still opening,
    /// or is paused because its key cannot be asked for.
    var historyNotice: String? { clipboard.history.statusLine }

    /// Whether the strip, or anything standing on it, is showing cards by
    /// letter.
    private var stripIsUp: Bool {
        switch core.state {
        case .paste, .pastePanel, .pasteDoor, .pasteImage, .pasteSave, .pasteSource, .pasteName, .bring: return true
        default: return false
        }
    }

    func enterPaste() -> Bool {
        guard !clipboard.history.clips.isEmpty else { return false }
        pasteQuery = nil
        pasteSelection = 0
        panelClip = nil
        // Whether a file card's files are still there is asked afresh each
        // time the strip opens, and kept until it closes.
        clipboard.history.forgetFilePresence()
        watchClicks()
        renderStrip()
        return true
    }

    func pasteCardExists(address: String) -> Bool {
        if let slot = Int(address) { return strip.shownPins[slot] != nil }
        guard let index = ClipboardStrip.labels.firstIndex(of: address) else { return false }
        return strip.shownRecents.indices.contains(index)
    }

    func pastePanelIsImage() -> Bool { panelClip?.kind == .image }
    func pastePanelIsKept() -> Bool { panelClip?.isPinned == true }
    func pastePanelIsFiles() -> Bool { panelClip?.pastesAsFiles == true }
    func pastePanelOpens() -> Bool { pastePanelIsFiles() && panelClip?.itemCount == 1 }
    func pasteDoorIsFile() -> Bool { imageDoorClip?.pastesAsFiles == true }
    func pastePanelMovesHere() -> Bool { pastePanelIsFiles() && Self.finderInFront }

    /// Whether the Finder is the app in front: the one place files move to.
    static var finderInFront: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    }

    func pasteQueryIsEmpty() -> Bool { (pasteQuery ?? "").isEmpty }

    func pasteBestMatchExists() -> Bool { strip.shownRecents.indices.contains(pasteSelection) }

    func bringCardExists(_ label: String) -> Bool {
        guard let index = ClipboardStrip.labels.firstIndex(of: label) else { return false }
        return strip.shownBring.indices.contains(index)
    }

    func pasteReadingExists(address: String?) -> Bool {
        let clip: Clipboard.Clip?
        if let address, let slot = Int(address) {
            clip = strip.shownPins[slot]
        } else {
            let index = address.flatMap { ClipboardStrip.labels.firstIndex(of: $0) } ?? pasteSelection
            clip = strip.shownRecents.indices.contains(index) ? strip.shownRecents[index] : nil
        }
        // A card of files always reads as its paths; where they are is
        // asked when it pastes.
        return clip.map { $0.pastesAsFiles || Clipboard.reading(of: $0, units: strip.units) != nil } ?? false
    }

    /// A click means the user is looking at something else now, and the
    /// strip is a thing you read — leaving it up over the window they just
    /// reached for is the one state it should never be in.
    ///
    /// Observed, never intercepted: the tap watches keys only, and the strip
    /// takes no mouse events at all, so the click lands exactly where it was
    /// aimed and the mode simply ends behind it.
    private func watchClicks() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            // Off the callback before touching the monitor: tearing it down
            // from inside its own handler is asking for trouble.
            DispatchQueue.main.async { self?.clickedAway() }
        }
    }

    /// A click landed elsewhere: the mode ends behind it, and the record
    /// says a click ended it. The monitor's body, apart so a scenario can
    /// click without the window server.
    func clickedAway() {
        stripClosing = "click"
        defer { stripClosing = nil }
        _ = apply(core.leavePaste(), event: nil)
    }

    private func stopWatchingClicks() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    /// The `;` door enters the same machine as `/` — same capture, same
    /// sensor, same grammar — with the verb declared at the door: a
    /// capital clicks here where it anchors there. The old tree-only
    /// hints controller keeps only its harvest and its press, both
    /// borrowed by the door for entry chips and the commit layer.
    func enterHints(sticky: Bool) -> Bool {
        guard let opening = select.opening(door: .click, sticky: sticky) else { return false }
        pendingEntry = { [weak self] in
            guard let self else { return }
            self.select.letters = KeyboardLayout.chipAlphabet()
            self.select.start(opening)
        }
        return true
    }

    func hintType(_ letter: String, shift: Bool, control: Bool) -> HintStep {
        select.clickKey(letter, shift: shift, control: control)
    }

    func hintType(_ letter: String, shift: Bool, control: Bool, option: Bool) -> HintStep {
        select.clickKey(letter, shift: shift, control: control, option: option)
    }

    private var currentEditor: EditorLens? {
        draft.isOpen ? (draftEditor ?? appEditor ?? select.editor) : (appEditor ?? select.editor)
    }

    var editorActive: Bool { currentEditor?.enabled == true }

    func enterEditor() -> Bool {
        guard let opening = select.opening(door: .editor, sticky: true, editor: currentEditor) else {
            return false
        }
        pendingEntry = { [weak self] in
            guard let self else { return }
            self.select.letters = KeyboardLayout.chipAlphabet()
            self.select.start(opening)
        }
        return true
    }

    func enterSelect() -> Bool {
        guard let opening = select.opening() else { return false }
        pendingEntry = { [weak self] in
            guard let self else { return }
            self.select.letters = KeyboardLayout.chipAlphabet()
            self.select.commitOnUnique = self.config.selectCommitOnUnique
            // Read at mode entry, the way scroll reads its physics: a reload
            // mid-session is honored by the next `lode /`.
            self.select.start(opening)
        }
        return true
    }

    func selectCopy() -> SelectStep {
        select.copySelection()
    }

    var selectEscapeCopies: Bool { select.escapeCopies }

    func selectEscapeCopy() {
        select.copyOnEscape()
    }

    func selectKey(_ key: String, shift: Bool) -> SelectStep {
        select.key(key, shift: shift)
    }

    func enterScroll() -> Bool {
        guard let opening = scroller.opening() else { return false }
        pendingEntry = { [weak self] in
            guard let self else { return }
            self.scroller.speed = self.config.scrollSpeed
            self.scroller.start(opening)
        }
        return true
    }

    /// Scroll mode's `/`: the same machine as `lode /`, at the door whose
    /// pick moves the pointer and nothing else. Uniqueness commits here
    /// as it does at the anchor door, because landing a pointer early
    /// costs nothing.
    func enterScrollAim() -> Bool {
        guard let opening = select.opening(door: .aim) else { return false }
        pendingEntry = { [weak self] in
            guard let self else { return }
            self.select.letters = KeyboardLayout.chipAlphabet()
            self.select.commitOnUnique = self.config.selectCommitOnUnique
            self.select.start(opening)
            self.scroller.noteAimOpened()
        }
        return true
    }

    var searcherVisible: Bool { searcher.isVisible }
    var webBarVisible: Bool { webBar.isVisible }
    var commandsBarVisible: Bool { commandsBar.isVisible }
    var cheatVisible: Bool {
        cheat.isVisible || pill.keysShown
            || ([searcher, webBar, commandsBar] as [BarSurface]).contains { $0.keysShown }
    }
    var hasFocusedApp: Bool { actions.focusedAppInfo() != nil }
    var draftVisible: Bool { draft.isOpen }
}
