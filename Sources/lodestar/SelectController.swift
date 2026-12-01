import AppKit
import LodestarCore
import Stoic

/// One machine, three doors. Text addressed by its own content: type a few
/// characters of what you can see; matches highlight and wear capital
/// chips; a capital picks. At the `/` door a pick anchors — the start lit
/// as a whole word, which ⌘C alone will take, a second search and capital
/// for the far end. At the `;` door a pick clicks (⌃⇧ right-clicks), the
/// tree-named pressables wear chips before any typing, and the mouse's
/// last territory is annexed by reading. At scroll mode's `/` a pick
/// aims: the pointer lands on the word and nothing is pressed, so the
/// wheel that follows goes to whatever scrolls under it. The entry key
/// declares the verb, the way ⇧ declares beside; everything below the
/// verb is shared.
///
/// The mode always ends the same way: **the span is highlighted, and the
/// next verb is yours.** Text whose selection is settable gets a real
/// `AXSelectedTextRange` — the app's own highlight, so copy, replace, and
/// delete all work natively. Read-only text gets a highlight Lodestar
/// itself holds after the mode ends: ⌘C copies the span (served from the
/// harvested text), and any other key, click, or escape dissolves it.
/// One outcome, one ⌘C that always works, no flashes.
///
/// Fragmented text — a paragraph shattered across dozens of static-text
/// leaves, which is how web and Electron views render prose — is stitched
/// into runs (`SelectRuns`) before matching, so phrases match across
/// styling boundaries and a span may cross fragments; its highlight is
/// then several honest rectangles. A span may also cross whole runs, in
/// reading order and down the column its two ends share, which is what
/// lets it run down a page whose every line is its own run without
/// taking the sidebar beside it: the pieces it covers are gathered into
/// one copy and one highlight, so what lights up is exactly what ⌘C serves.
final class SelectController {
    /// One searchable unit: an editable element standing alone, or a run
    /// of stitched read-only fragments.
    private struct Unit {
        /// Where this unit's rectangles come from.
        enum Geometry {
            /// Per-range `AXBoundsForRange` on each fragment's leaf.
            case ax
            /// Proportional interpolation inside the element frame — an
            /// editable field whose geometry API does not answer.
            case interpolated(CGRect)
            /// Line arithmetic inside the element frame — a terminal grid
            /// whose text is readable but placeless. Rows are honest;
            /// columns would be a guess, so highlights are whole lines.
            case lines(CGRect)
            /// The pixel sensor: character-precise rectangles straight
            /// from the recognizer, identical in every kind of window.
            case ocr
        }

        let run: SelectRuns.Run
        /// AX handle per leaf id referenced by the run's fragments.
        let leaves: [Int: AXUIElement]
        /// Recognized line per leaf id, when this unit was sensed from
        /// pixels.
        let ocrLines: [Int: OCRSense.Line]
        /// Settable single element, when this unit is one editable field.
        let editable: AXUIElement?
        let geometry: Geometry
        /// Everything this unit covers on screen, which is how the units
        /// are put in reading order — and reading order is what a span
        /// across them means by "everything in between".
        let frame: CGRect
    }

    /// Top to bottom, then left to right: the order the eye reads in, and
    /// the order a span crossing units walks.
    private static func readingOrder(_ a: Unit, _ b: Unit) -> Bool {
        let dy = a.frame.minY - b.frame.minY
        if abs(dy) > SelectRuns.lineTolerance { return dy < 0 }
        return a.frame.minX < b.frame.minX
    }

    private let model: WindowModel
    private let overlay = SelectOverlay()

    /// Chip alphabet, shared with hints — one set of label letters to own.
    var letters = HintLabels.homeRow
    var flash: (String) -> Void = { _ in }
    var observations: ObservationStore?

    private var core: SelectCore?
    private var units: [Unit] = []
    /// The click door's harvest, kept so the chips can be decided again
    /// when the words land: which targets typing can reach is a fact
    /// about the screen, and the screen is read after the tree is.
    private var entryHarvest: [HintTargets.Target]?
    /// Chips are settled once. They may not move under a hand that has
    /// begun to read them, so the accurate pass never re-spends them.
    private var entryChipsSettled = false
    /// The session, as the machine its work belongs to: the sensors, the
    /// walk and the click door's pressables run while it reads, the sticky
    /// rescan while it rescans, the lens's look while it relooks. Each
    /// opening and each close is a new visit, and leaving one ends its
    /// work, so nothing found for one session lands in the next.
    private let session = StateMachine<SelectSession.State, SelectSession.Event>(
        initial: .closed, label: "lodestar.select") { SelectSession.transition(from: $0, on: $1) }
    /// The window a reading session reads, for its work to start from.
    private var readWindow: WindowModel.Window?
    private var boundsGeneration = 0
    private var lastPassLeaves = -1
    /// Pixels answered: accessibility passes stop adopting and serve only
    /// as grounding for commits.
    private var ocrAdopted = false
    /// Which sense the standing core was built from, so an auto-fire's log
    /// line says what world it trusted. The raw values are the log's words.
    enum World: String {
        /// Nothing read yet.
        case none
        /// The accessibility walk.
        case ax
        /// The recognizer's fast pass: a sketch, a few lines short.
        case ocrFast = "ocr-fast"
        /// The recognizer's accurate pass: the last shape the screen takes.
        case ocr
    }
    private(set) var world = World.none
    /// The one polite ask per session, when the permission is absent.
    private var screenAccessPrompted = false
    private var focusedPid: pid_t = 0
    /// The accessibility walk's reading, prepared: the ground truth
    /// pixel-sensed copies are repaired against. Built by the harvest, on
    /// the harvest's thread, so committing costs a search and not a
    /// normalization of everything on screen.
    private var grounding = OCRSense.Grounding([])
    /// The mode's own observation: when it began, what it cost, how it
    /// ended. Counts and timings — the text is never anyone's.
    private var modeEnteredAt: ContinuousClock.Instant?
    private var typedInMode = 0
    private var committedOutcome: String?
    /// Whether the pointer rested on the display that was read. Pixels
    /// are captured for the whole display the focused window is on; the
    /// active display for every other verb is the one under the pointer.
    /// The split between abandons with the pointer on and off it is the
    /// measurement that decides whether select should read the display
    /// under the pointer instead.
    private var pointerOnWindow: Bool?
    /// The captured frame, kept for the mode's life so a span can be
    /// read a second time before it leaves the clipboard.
    private var frozen: CGImage?
    /// The focused window's frame at entry: the drag-and-copy presses
    /// only inside it, because a press in a neighbor would move focus
    /// there, and a copy must never change where the hand is.
    private var focusedFrame = CGRect.zero
    /// What the grounding said about the last gathered span, for the log.
    private var groundingNote = ""
    /// One per verified copy, so a verdict arriving after the next mode
    /// entry lands nowhere. A new one ends the watch for the last copy.
    private var copyGeneration = 0 {
        didSet { appCopyWatch?.cancel() }
    }
    /// The ⌘C and the watch for the app's copy that follows it, owned so
    /// that the next copy (or the next mode entry) ends it.
    private var appCopyWatch: Task<Void, Never>?
    /// The watch for the app's copy: a look at once and every 50 ms after,
    /// nine looks in all, about 400 ms.
    static let appCopyLooks = Schedule.fixed(.milliseconds(50)).attempts(9)
    /// Stamped on every event of Lodestar's own drag-and-copy, so the tap
    /// passes them to the app untouched: the ghost's ⌘C would otherwise
    /// take the synthetic ⌘C as the hand's.
    static let ownMark: Int64 = 0x4C4F_4445
    /// A completed span serves the pasteboard at the grammar's full stop,
    /// every ending alike: the doctrine since 0.57, when the switch
    /// (`select.copy-on-complete`) retired. The mode never reads the
    /// situation, which is what buried the first auto-copy. A test may set
    /// this false to read the endings without the copy.
    var copyOnComplete = true
    /// A search narrowed to one match picks it — the doctrine, not a
    /// switch; the config's value is always true, and a test may set this
    /// false to read the grammar without the auto-anchor.
    ///
    /// Once select.commit-on-unique: a search narrowed to one match picks it
    /// without the capital. Anchor door only — at the click door a pick is
    /// a click, and an action must never fire itself on uniqueness.
    var commitOnUnique = false
    /// The end word's unclaimed tail behind a span that completed itself.
    /// The mode is over, but the hand may still be finishing the word it
    /// planned — those letters are confirmation, absorbed here so they
    /// cannot land in the app beneath the highlight. The first letter
    /// that is not the word's next one flows through untouched, and so
    /// does any letter once the hand has paused past `tailPatience`: where
    /// no highlight stands (an aim, a native selection) nothing else ends
    /// the tail, and a letter minutes later was swallowed.
    private var ghostContinuation: (rest: SelectCore.Continuation, fedAt: AnyClock.Instant)?
    /// How long the hand may pause inside the word it is finishing.
    static let tailPatience: Duration = .milliseconds(1500)

    private func startTail(_ rest: SelectCore.Continuation?) {
        ghostContinuation = rest.map { ($0, Ambient.current.clock.now) }
    }

    /// Which door the mode was entered through: `lode /` anchors on a
    /// pick, `lode ;` clicks on one, scroll mode's `/` aims the pointer
    /// with one. Same sensor, same grammar — the entry key declares the
    /// verb, the way ⇧ declares beside.
    /// `editor` is the fourth: `lode ⇥` with the editor on puts a letter on
    /// every mark; the letter fixes it, ⇧ and the letter says it is right,
    /// ⌫ takes the last fix back. The lens stands while marks remain.
    /// (A tabs door once stood beside it on the same key; click hints
    /// letter the same tab buttons, and it was retired.)
    enum Door { case anchor, click, aim, editor }

    /// The editor whose marks the fourth door letters.
    weak var editor: EditorLens?
    private var editorMarks: [EditorController.Mark] = []
    private(set) var door: Door = .anchor
    /// The pill every lens wears: this machine drives it for its three
    /// doors, saying which door, over which app, and what the hand has
    /// typed. Set by the shell.
    var pill: ModePill?
    /// The chips standing on the glass, for the tests.
    var shownChips: [SelectOverlay.Chip] { overlay.shownChips }
    /// The aim door's whole verb: the picked word's center, and the word,
    /// handed to whoever moves the pointer. Set by the shell; a stage
    /// records it instead.
    var aim: ((CGPoint, String?) -> Void)?
    /// An aim that landed off the keystroke — a query typed before the
    /// sensor settled, unique once it did, or a pasted one — so the
    /// engine can step scroll mode back on its own.
    var onAimLanded: (() -> Void)?
    /// The word an aim landed on, kept underlined while scroll mode stands.
    private var aimMark: CGRect?

    /// Scroll mode ended (or aims again): the aimed word's line goes.
    func clearAimMark() {
        guard aimMark != nil else { return }
        aimMark = nil
        if ghost == nil { overlay.hide() }
    }
    /// Uniqueness may commit at the doors whose pick is harmless to land
    /// early: an anchor lights a word, an aim moves the pointer. At the
    /// click door a pick is a click, and an action must never fire itself
    /// on uniqueness.
    private var autoAnchorAllowed: Bool { commitOnUnique && door != .click }
    private var sticky = false
    /// The `;` door's entry chips: pressables harvested from the
    /// accessibility tree, pickable by capitals before any typing — a
    /// dialog's three buttons answer the instant the tree does, even
    /// while OCR is still reading. They yield the glass the moment aiming
    /// starts and return if the query empties.
    ///
    /// Two sets, because the harvest serves two jobs. `entryTargets` is
    /// all of it, and it stays behind for the commit layer, which prefers
    /// an app's own press to a synthetic click wherever a pressable owns
    /// the picked point. `entryLabeled` is the subset wearing a chip —
    /// `HintLabels.chipped` decides, and on any window bigger than the
    /// alphabet that means every target the screen paints no word inside,
    /// whether the tree found it by action or by role — an icon button is
    /// an `AXButton` with nothing on it for the grammar to reach.
    private(set) var entryTargets: [HintTargets.Target] = []
    private(set) var entryLabeled: [HintTargets.Target] = []
    private(set) var entryLabels: [String] = []
    /// The click door's harvest of the tree; a seam for the scenarios,
    /// which deliver its two answers themselves.
    var harvesting: (WindowModel.Window, Int, @escaping ([HintTargets.Target]) -> Void) -> Void = {
        HintTargets.harvest(window: $0, capacity: $1, completion: $2)
    }
    private var entryTyped = ""
    /// How many chips greeted the entry, and how long the hands waited
    /// before the first key — the two numbers the entry-chips verdict
    /// rests on, recorded per session.
    private var entryChipsAtEntry = 0
    private var firstKeyAt: ContinuousClock.Instant?
    /// Aiming typed inside the sensor's first beats, held for the first
    /// world instead of dropped — the hands may start the moment the mode
    /// key lands. Lowercase only: a capital typed before any chips exist
    /// had nothing to pick and stays the no-op it always was.
    private var pendingKeys: [(key: String, shift: Bool)] = []
    private var lastMatchCount = 0
    private var windowFrame: CGRect = .zero
    private var appName = ""

    /// The held highlight that outlives the mode on read-only text.
    private var ghost: Ghost?
    /// What a held highlight copies: its text, made right by the reading
    /// that verified it, and the copy doing so.
    private struct Ghost {
        var text: String
        var rects: [CGRect]
        /// The verified copy serving this highlight. While it is the
        /// latest copy, it is reading or has settled `text`, and ⌘C serves
        /// what stands and leaves the reading to it.
        var copy: Int?
    }
    private var ghostClickMonitor: Any?

    private static let textRoles: Set<String> = [
        "AXTextArea", "AXTextField", "AXStaticText", "AXWebArea",
        "AXComboBox", "AXSearchField",
    ]
    /// Containers that never hold visible text and are expensive to walk.
    private static let skipRoles: Set<String> = [
        "AXMenuBar", "AXToolbar", "AXScrollBar",
    ]

    init(model: WindowModel) {
        self.model = model
        let visit = Visit(controller: self)
        session.whileIn(.reading, label: "read") { _ in await visit.read() }
        session.whileIn(.rescanning, label: "rescan") { sender in await visit.rescan(sender) }
        session.whileIn(.relooking, label: "relook") { sender in await visit.relook(sender) }
    }

    /// Every move of the session is made on the main thread. That is what
    /// lets a visit's work, back on the main thread, read its own
    /// cancellation as the truth about whether its visit still stands.
    ///
    /// Work moves the session through its own sender, once: a move made
    /// from inside a visit's work belongs to that visit, so after it every
    /// later one from the same work is dropped as stale. (A pick that ends
    /// the mode from inside a landing, an aim that lands, makes one move,
    /// the close, and that one stands.) The same holds for anything a
    /// visit's work starts: a `Task`, or an `onMain(after:)` timer, begun
    /// inside a landing inherits the visit, and its moves are dropped as
    /// stale once that visit ends. Nothing a landing does starts one today;
    /// a timer that must move the session belongs to the key that wants it.
    private func move(_ event: SelectSession.Event) {
        assert(Thread.isMainThread, "select's session moves on the main thread")
        session.send(event)
    }

    // MARK: - Lifecycle

    /// What a reading session reads in place of the screen: given the
    /// window, the words it finds, or nil for none. Asked on the main
    /// thread by the session's work, and adopted only if that session
    /// still stands when they come. Nil is the real sensing. A seam for
    /// the scenarios, which have no screen.
    var sensing: (@MainActor (WindowModel.Window) async -> [Found]?)?
    /// The second reading of a copied span: asked on the main thread for
    /// the span's rectangles, it answers their lines, one per rectangle,
    /// when it has them, on any thread. Nil is the real one, a close read
    /// of the frozen frame off the main thread (and none without a frame).
    /// A seam for the scenarios, which have no screen to read.
    var rereading: (([CGRect], @escaping @Sendable ([String]) -> Void) -> Void)?

    /// A session the world agreed to start: the door, the window or canvas
    /// it reads, and for the editor's door the marks it letters. Decided
    /// once by `opening`, so that a refusal has no effect and what starts
    /// is what was agreed to.
    struct Opening {
        fileprivate let door: Door
        fileprivate let sticky: Bool
        fileprivate let window: WindowModel.Window?
        fileprivate let canvas: CGRect?
        fileprivate let editor: EditorLens?
        fileprivate let marks: [EditorController.Mark]
    }

    /// Whether a session can start at `door`, and the one that would.
    /// Nothing is touched: the answer is the only effect.
    func opening(door: Door = .anchor, sticky: Bool = false, editor lens: EditorLens? = nil) -> Opening? {
        if door == .editor {
            guard let editor = lens ?? self.editor else { return nil }
            let marks = editor.lensMarks
            guard !marks.isEmpty else { return nil }
            // The draft's lens draws over the draft, whatever window is or
            // is not beneath it.
            if let canvas = editor.lensCanvas {
                return Opening(door: door, sticky: sticky, window: nil, canvas: canvas,
                               editor: editor, marks: marks)
            }
            guard let window = model.focusedWindowNow() else { return nil }
            return Opening(door: door, sticky: sticky, window: window, canvas: nil,
                           editor: editor, marks: marks)
        }
        guard let window = model.focusedWindowNow() else { return nil }
        return Opening(door: door, sticky: sticky, window: window, canvas: nil, editor: nil, marks: [])
    }

    func enter(door: Door = .anchor, sticky: Bool = false) -> Bool {
        guard let opening = opening(door: door, sticky: sticky) else { return false }
        start(opening)
        return true
    }

    func start(_ opening: Opening) {
        guard let event = open(opening) else { return }
        move(event)
    }

    /// A session set up over `opening`: the door, the frame, the counters,
    /// and the editor's marks lettered. Returns what opens its visit; the
    /// reading itself is the visit's work. Everything here is bookkeeping
    /// in memory, because the keys that follow read it: `key` refuses to
    /// act while `core` is nil, and that has to be true the instant the
    /// mode is entered. What talks to the focused app and to the window
    /// server waits for the work, off the event tap.
    private func open(_ opening: Opening) -> SelectSession.Event? {
        let door = opening.door
        let sticky = opening.sticky
        // A new aim, or another door, replaces the last aim's line.
        aimMark = nil
        if door == .editor {
            editor = opening.editor
            if let canvas = opening.canvas {
                begin(door: door, sticky: sticky, frame: canvas, appName: "Lodestar", pid: getpid())
            } else if let window = opening.window {
                begin(door: door, sticky: sticky, frame: window.frame, appName: window.appName, pid: window.pid)
            }
            // The marks are already placed: the lens only letters them.
            labelEditor(opening.marks)
            return .letter
        }
        guard let window = opening.window else { return nil }
        begin(door: door, sticky: sticky, frame: window.frame, appName: window.appName, pid: window.pid)
        readWindow = window
        return .read
    }

    /// The reading's first step, on the main thread: the focused app
    /// warmed and the whole active display captured. Pixels do not care
    /// which window has focus, and neither do the eyes: a reference window
    /// beside the one being typed in is equally selectable. The display's
    /// composited image also contains only what is visible, so a chip can
    /// never label text hidden behind another window. Pixels are the
    /// primary sensor, identical in every kind of window, with the
    /// accessibility walk running alongside for grounding and as the
    /// no-permission fallback. The capture happens before any overlay
    /// exists: our own scanning band, captured, would become matchable text.
    fileprivate func capture(_ window: WindowModel.Window) -> Capture {
        AXWarmer.warm(window.pid)
        let display = Displays.display(containing: window.frame)?.bounds ?? window.frame
        var captured: CGImage?
        var stack: [CGRect] = []
        if CGPreflightScreenCaptureAccess() {
            captured = WindowCapture.image(display, .optionOnScreenOnly,
                                               kCGNullWindowID, [.bestResolution])
            // The same instant as the frame: which window owns each
            // pixel of it, so a line is stitched only with lines of
            // its own window.
            stack = Self.windowStack()
        } else if !screenAccessPrompted {
            screenAccessPrompted = true
            DispatchQueue.global(qos: .utility).async { CGRequestScreenCaptureAccess() }
            flash("⚠ Select reads only some windows\nAllow Screen Recording in Privacy & Security to read every window")
        }
        if captured != nil { windowFrame = display }
        frozen = captured
        overlay.showScanning(over: windowFrame)
        showPill(text: nil)
        return Capture(image: captured, display: display, windows: stack)
    }

    /// A captured display: its frame, and which window owns each part.
    fileprivate struct Capture {
        let image: CGImage?
        let display: CGRect
        let windows: [CGRect]
    }

    func exit() {
        close()
        move(.close)
        // The ghost outlives the mode by design — exit runs a beat AFTER a
        // committing pick (the engine's exitSelect follows the .done), so
        // hiding unconditionally here wiped the highlight the commit had
        // just painted. The overlay is the ghost's canvas: it stays up
        // exactly as long as the ghost stands.
        if ghost == nil, aimMark == nil { overlay.hide() }
        pill?.hide()
    }

    /// A session ends: its record written, then everything it owned gone.
    /// What stands on the glass is the caller's: exit takes it down, a
    /// sticky rescan draws the next session over it.
    private func close() {
        // The aim door leaves no select record: its sessions would read
        // as selections in the copy ledger, and the verb count is what
        // its verdict rests on.
        if let modeEnteredAt, door != .aim, door != .editor {
            observations?.selected(
                app: appName, action: committedOutcome == nil ? "abandoned" : "completed",
                source: ocrAdopted ? "ocr" : "ax", outcome: committedOutcome,
                typed: typedInMode, seconds: modeEnteredAt.secondsElapsed,
                matches: lastMatchCount,
                firstKey: firstKeyAt.map { modeEnteredAt.duration(to: $0).inSeconds },
                entryChips: door == .click ? entryChipsAtEntry : nil,
                pointerOn: pointerOnWindow)
        }
        clearSession()
    }

    /// Everything a session owns, gone: the one list both its end and the
    /// next one's beginning clear, so neither can leave what the other
    /// forgot. A fix still landing keeps its hold, which finishes on its
    /// own; the ghost and a verified copy outlive the mode by design and
    /// are not the session's.
    ///
    /// A harvest is up to 600 units, each carrying its OCR-recognized
    /// lines; none of it means anything once the mode is over, and holding
    /// it is pure resident-set for an app that lives for weeks. The
    /// grounding goes with them: kept, it would stand in for the NEXT
    /// session's truth until that window's own harvest lands, and a commit
    /// in those first beats would be "repaired" against whatever window the
    /// mode last visited.
    private func clearSession() {
        boundsGeneration += 1
        readWindow = nil
        core = nil
        live = nil
        units = []
        frozen = nil
        grounding = OCRSense.Grounding([])
        lastPassLeaves = -1
        ocrAdopted = false
        world = .none
        capturedAt = nil
        entryTargets = []
        entryLabeled = []
        entryHarvest = nil
        entryChipsSettled = false
        entryLabels = []
        entryTyped = ""
        entryChipsAtEntry = 0
        answered = []
        shiftedFrom = [:]
        editorMarks = []
        handingBack = false
        firstKeyAt = nil
        pendingKeys = []
        modeEnteredAt = nil
        typedInMode = 0
        lastMatchCount = 0
        committedOutcome = nil
        pointerOnWindow = nil
    }

    private static func verbName(for door: Door) -> String {
        switch door {
        case .anchor: return "select"
        case .click: return "hints"
        case .aim: return "aim"
        case .editor: return "editor"
        }
    }

    /// The pill's reading of this door: listening while nothing is typed,
    /// folded to the letters once something is.
    private func showPill(text: String?, anchored: String? = nil, offer: ModePill.Offer? = nil) {
        let mode: ModePill.Mode
        switch door {
        case .anchor: mode = .select
        case .click: mode = .click
        case .aim: mode = .scroll
        case .editor: mode = .editor
        }
        pill?.show(ModePill.State(mode: mode, app: appName,
                                  icon: NSRunningApplication(processIdentifier: focusedPid)?.icon,
                                  listening: true, text: text, anchored: anchored, offer: offer))
    }

    /// The word the start anchor holds, for the pill: the hand's word,
    /// shown while the far end is being chosen.
    private func anchoredWord(_ anchor: SelectCore.Match?, in units: [Unit]) -> String? {
        guard let anchor, units.indices.contains(anchor.element) else { return nil }
        let text = units[anchor.element].run.text as NSString
        guard NSMaxRange(anchor.range) <= text.length else { return nil }
        let word = text.substring(with: anchor.range).trimmingCharacters(in: .whitespacesAndNewlines)
        return word.isEmpty ? nil : String(word.prefix(24))
    }

    /// The keys the hands typed before the first world existed, fed
    /// straight into the query the moment it does. Straight in, not
    /// through `key()`: buffered keys are aiming by construction —
    /// capitals were never buffered — and routing them through the
    /// entry-chip gate would let them finish a label pick begun *after*
    /// they were typed, firing a click the engine never hears about.
    /// Later worlds carry their query via seed and find this empty.
    private func replayPendingKeys() {
        guard !pendingKeys.isEmpty else { return }
        let queued = pendingKeys
        pendingKeys = []
        guard core != nil else { return }
        for entry in queued {
            // Auto-anchor stays off through the replay: these keys were
            // typed against a screen the sensor had not finished reading,
            // and a match unique in a partial world is not a pick.
            if case .updated = core!.key(entry.key, shift: false, allowAutoAnchor: false) {
                typedInMode += 1
            }
        }
        lastMatchCount = core!.totalMatches
    }

    /// ⌘V: the pasteboard's text joins the search — the one text on the
    /// machine the hand did not have to type, and the identifier it is
    /// usually looking for. Folded to one line and fed whole, so a settled
    /// world may land the anchor the way it would for a typed query; a
    /// world that has not landed yet buffers it key by key, the way it
    /// buffers typing.
    func paste(_ text: String) {
        let query = Clipboard.pastedQuery(text)
        guard !query.isEmpty else { return }
        if firstKeyAt == nil { firstKeyAt = ContinuousClock.now }
        guard core != nil else {
            for character in query where pendingKeys.count < 32 {
                let key = character == " " ? "space" : String(character).lowercased()
                if SelectCore.isSearchKey(key) { pendingKeys.append((key: key, shift: false)) }
            }
            return
        }
        let settled = world == .ocr || (world == .ax && frozen == nil)
        let effect = core!.seed(query: core!.query + query, settled: settled)
        typedInMode += query.count
        lastMatchCount = core!.totalMatches
        if case .anchored = effect {
            Log.info("select", ["auto": "anchor", "query": query.count, "world": world.rawValue,
                                "pasted": true])
            if aimIfAnchored() { return }
        }
        render()
    }

    /// The aim door's landing off the keystroke: an anchor the sensor or
    /// the pasteboard made is the pick, the pointer goes, and the engine
    /// is told so it can step scroll mode back. True when it landed.
    @discardableResult
    private func aimIfAnchored() -> Bool {
        guard door == .aim, let anchor = core?.anchor else { return false }
        startTail(core?.anchorContinuation)
        performAim(on: anchor)
        onAimLanded?()
        return true
    }

    func backspace() {
        if door == .editor {
            if settling { holdDelete(); return }
            // ⌫ walks back a label half typed. With nothing typed it does
            // nothing: taking a fix back is the app's own ⌘Z.
            if !entryTyped.isEmpty {
                entryTyped.removeLast()
                renderEditor()
            }
            return
        }
        if door == .click, !entryTyped.isEmpty {
            entryTyped.removeLast()
            renderEntry()
            return
        }
        guard core != nil else {
            _ = pendingKeys.popLast() // walk the buffered aim back too
            return
        }
        _ = core?.backspace()
        render()
    }

    func key(_ key: String, shift: Bool, option: Bool = false) -> SelectStep {
        if firstKeyAt == nil { firstKeyAt = ContinuousClock.now }
        // The `;` door's entry chips answer before the sensor does: a
        // capital while nothing is typed picks among the pressables the
        // tree named, even if OCR is still reading. Gated on the chips,
        // not on the harvest: a window whose targets are all typeable
        // draws none, and a capital there belongs to the grammar.
        if door == .click, core?.query.isEmpty != false, !entryLabeled.isEmpty,
           key.count == 1, key.first?.isLetter == true,
           shift || !entryTyped.isEmpty {
            return entryPick(letter: key)
        }
        // The editor's lens: a letter fixes, ⇧ and a letter leaves the
        // words as written, ⌥ and a letter learns the word.
        if door == .editor {
            // A fix still landing owns the field: a key handed to the app
            // now would meet the word selected and replace it. The hand's
            // typing is kept for after, never dropped.
            if settling { return hold(key, shift: shift, option: option) }
            if editorMarks.isEmpty {
                handingBack = true
                return .pending
            }
            if key == "return", !shift, !option { return editorFixAll() }
            guard key.count == 1, key.first?.isLetter == true else { return .pending }
            return editorPick(letter: key, answer: option ? .learn : shift ? .ignore : .fix)
        }
        guard core != nil else {
            // Still scanning: aiming is buffered for the first world, not
            // dropped. Only keys that can become query characters get a
            // slot — a held arrow would otherwise hoard the cap with
            // entries the replay must reject — and the cap keeps a
            // runaway letter repeat from hoarding memory.
            if !shift, pendingKeys.count < 32, SelectCore.isSearchKey(key) {
                pendingKeys.append((key: key, shift: shift))
            }
            return .pending
        }
        let labelUnderway = !core!.typedLabel.isEmpty
        let queryBefore = (core!.query as NSString).length
        let effect = core!.key(key, shift: shift)
        // Every aiming key counts, including the one uniqueness turned into
        // a pick: it used to count `.updated` alone, so a session that went
        // wrong on two keys read as a session with no typing at all. A
        // plain letter finishing a capital's label is a pick, not aiming.
        if !shift, !labelUnderway {
            switch effect {
            case .updated:
                typedInMode += 1
            case .anchored:
                typedInMode += 1
                Log.info("select", ["auto": "anchor", "query": queryBefore + 1, "world": world.rawValue])
            case .selected:
                typedInMode += 1
                Log.info("select", ["auto": "span", "query": queryBefore + 1, "world": world.rawValue])
            case .none:
                break
            }
        }
        lastMatchCount = core!.totalMatches
        switch effect {
        case .selected(let pieces):
            // A span that completed itself may have been committed
            // mid-word; the end word's tail is absorbed while the
            // highlight stands, so it cannot type into the app beneath.
            startTail(core?.lastAutoContinuation)
            commit(pieces: pieces)
            return .done
        case .anchored:
            // The click door fires on the first pick: the anchor is
            // already snapped to its whole word, so the capital names a
            // word and the click lands on it. No second stage exists
            // behind this door.
            if door == .click, let anchor = core!.anchor {
                performClick(on: anchor)
                return .done
            }
            // The aim door lands on the first pick too, and uniqueness
            // may make it: the word's unclaimed tail is absorbed the way
            // a completed span's is, because the hand is still spelling
            // a word whose letters would otherwise be scroll keys.
            if door == .aim, let anchor = core!.anchor {
                startTail(core?.anchorContinuation)
                performAim(on: anchor)
                return .done
            }
            render()
            return .pending
        case .updated:
            render()
            return .pending
        case .none:
            return .pending
        }
    }

    /// Every door starts here: the typing, the chips and the counters
    /// cleared, and the frame the chips are drawn over.
    private func begin(door: Door, sticky: Bool, frame: CGRect, appName: String, pid: pid_t) {
        clearSession()
        self.door = door
        self.sticky = sticky
        dissolveGhost()
        windowFrame = frame
        focusedFrame = frame
        self.appName = appName
        let mouse = NSEvent.mouseLocation
        let primaryHeight = Screens.primaryHeight
        let read = Displays.display(containing: frame)?.bounds ?? frame
        pointerOnWindow = read.contains(CGPoint(x: mouse.x, y: primaryHeight - mouse.y))
        // A new session ends the watch for the last one's copy.
        copyGeneration += 1
        focusedPid = pid
        modeEnteredAt = ContinuousClock.now
        observations?.verbUsed(Self.verbName(for: door))
    }

    // MARK: - The editor door

    /// Every mark the lens has answered since it was entered. A fix lands
    /// before the editor has read the field again, so for a beat its marks
    /// still name the words as they were written; the look the lens takes
    /// after each fix would letter them again, chips over fixed words that
    /// hold every key meant for the app. What was answered is never
    /// lettered again, and a mark the editor finds in the new text is a
    /// new mark.
    private var answered: [EditorIssue] = []

    /// No look after a fix is still to run. For the tests, which wait on
    /// the look rather than on the clock.
    var rescansSettled: Bool { session.state != .relooking }

    private func labelEditor(_ marks: [EditorController.Mark]) {
        editorMarks = marks
        shiftedFrom = [:]
        entryTyped = ""
        entryLabels = HintLabels.labels(count: marks.count, alphabet: letters)
        renderEditor()
    }

    /// Each mark wears its letter and its fix, so the hand reads what a
    /// letter will do before it presses one.
    private func renderEditor() {
        let chips: [SelectOverlay.Chip] = zip(entryLabels, editorMarks).compactMap { label, mark in
            guard entryTyped.isEmpty || label.hasPrefix(entryTyped) else { return nil }
            return SelectOverlay.Chip(label: label, frames: [mark.rect], style: .tag(mark.issue.shown))
        }
        // ⏎ takes every fix the lens shows, and the pill says how many
        // before the hand presses it.
        showPill(text: nil, offer: Self.fixAllOffer(count: editorMarks.count))
        overlay.show(chips: chips, anchor: [], over: windowFrame, typed: entryTyped)
    }

    /// After a fix the text moves: the marks are read again once the field
    /// has settled (`relooking`'s work waits for that), and lettered afresh.
    fileprivate func relabelEditor() {
        guard door == .editor, let editor else { return }
        // The editor reads the field again only at its beat; until then
        // it holds its marks where they stood before the fixes picked
        // since, and the lens's own moved marks are the true ones.
        let moved = Dictionary(editorMarks.map { (shiftedFrom[$0.issue] ?? $0.issue, $0) },
                               uniquingKeysWith: { first, _ in first })
        let marks = editor.lensMarks.filter { !answered.contains($0.issue) }.map { moved[$0.issue] ?? $0 }
        if marks.isEmpty {
            // Nothing to letter: the lens hands the next key back.
            editorMarks = []
            overlay.hide()
            return
        }
        let kept = shiftedFrom.filter { shifted, _ in marks.contains { $0.issue == shifted } }
        labelEditor(marks)
        shiftedFrom = kept
    }

    /// How long a field is given to settle after a fix before its marks are
    /// read again.
    static let relookAfter: Duration = .milliseconds(350)

    /// Where each mark moved by `shift(past:)` stood when the editor made
    /// it, so what was answered is remembered by the words the editor
    /// knows them by.
    private var shiftedFrom: [EditorIssue: EditorIssue] = [:]

    /// Whether the app fixes by typing, and so keeps the word selected until
    /// the typing lands. A seam for the scenarios.
    var holdsFix: (pid_t) -> Bool = { pid in
        EditorAX.fixesByTyping(bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, pid: pid)
    }

    /// A fix is landing: the field belongs to it until it has. A key the
    /// hand strikes meanwhile must not reach the app, whose character would
    /// replace the word still selected, and must not be lost either: at the
    /// hand's pace (238 ms between keys, measured) a fix that takes a third
    /// of a second or more costs one or two characters after every last
    /// fix. So the typing is kept, in order, and put into the field once the
    /// fix has landed (or after `settleLimit`, so a fix that never reports
    /// cannot keep the keys). A key that is not typing (an arrow, escape,
    /// anything with ⌘ ⌃ ⌥) ends the hold at once: what was typed is put in
    /// first, and the key goes on to the app after it.
    ///
    /// The hold belongs to its fix, not to the session. When the session
    /// ends with the fix still landing, the hold is let go of and goes on
    /// by itself: it waits for the same fix (or the limit), puts what it
    /// kept into the app it was made for, once, and never speaks for a
    /// session again. Putting the keys in at the ending instead would let
    /// a character replace the word still selected.
    private final class Hold {
        /// The app the fix is landing in, as it was when the hold began.
        let pid: pid_t
        var keys: [HeldKey] = []
        /// The fix has reported, or the limit passed: the keys may go in.
        var landed = false
        /// Nothing more to do: the keys are in, or are being put in.
        var ended = false
        /// The lens ends once the keys are in: the fix was its last word.
        /// Set after the fix is asked for, so a fix that lands inside that
        /// call never ends the lens from inside the key that began it.
        var closes = false
        init(pid: pid_t) { self.pid = pid }
    }

    /// The hold of the session that stands, if its fix is still landing.
    private var live: Hold?
    private var settling: Bool { live != nil }
    static let settleLimit: TimeInterval = 1.5
    static let heldCapacity = 32

    /// What the hand struck while a fix was landing.
    enum HeldKey: Equatable {
        case text(String)
        case delete
        case enter

        /// Keys it stands for.
        var length: Int {
            if case .text(let characters) = self { return characters.count }
            return 1
        }
    }

    /// The editor's lens has nothing left to do once the last fix has
    /// landed and what the hand typed meanwhile is in: the engine ends it.
    var onLensDone: (() -> Void)?

    /// The modifiers of the key being handled, set by the engine before it
    /// asks (the lens's grammar carries only ⇧ and ⌥).
    var keyFlags: CGEventFlags = []

    /// Puts what was held into the app at `pid`. `paced` is true when it
    /// can wait its turn behind the fix on the accessibility queue; false
    /// is now, on the caller's thread, for a key about to be handed on
    /// that must come after it.
    var replay: (pid_t, [HeldKey], Bool, @escaping () -> Void) -> Void = { pid, keys, paced, done in
        func put() {
            var text = ""
            func flush() {
                if !text.isEmpty { AXFieldSource.type(text, to: pid, pace: paced ? 15_000 : 0) }
                text = ""
            }
            for key in keys {
                switch key {
                case .text(let characters): text += characters
                case .delete: flush(); AXFieldSource.strike(51, to: pid, pace: paced ? 15_000 : 0)
                case .enter: flush(); AXFieldSource.strike(36, to: pid, pace: paced ? 15_000 : 0)
                }
            }
            flush()
        }
        if paced {
            EditorAX.queue.async {
                put()
                DispatchQueue.main.async(execute: done)
            }
        } else {
            put()
            done()
        }
    }

    /// Start holding, and return what lifts it.
    private func holdKeys() -> () -> Void {
        let hold = Hold(pid: focusedPid)
        live = hold
        let lift = { [weak self] in
            guard let self, !hold.landed, !hold.ended else { return }
            hold.landed = true
            self.drain(hold)
        }
        onMain(after: .seconds(Self.settleLimit)) { lift() }
        return lift
    }

    /// The fix has landed: what was typed goes in, in order. The hold stays
    /// until the last of it is in, so a key struck meanwhile queues behind
    /// it rather than ahead.
    private func drain(_ hold: Hold) {
        let keys = hold.keys
        hold.keys = []
        guard !keys.isEmpty else {
            hold.ended = true
            // A hold the session let go of has no session to tell.
            guard live === hold else { return }
            live = nil
            if hold.closes, editorMarks.isEmpty { onLensDone?() }
            return
        }
        replay(hold.pid, keys, true) { [weak self] in
            guard let self, !hold.ended else { return }
            self.drain(hold)
        }
    }

    private func keep(_ key: HeldKey) -> Bool {
        guard let hold = live, hold.keys.count < Self.heldCapacity else { return false }
        if case .text(let more) = key, case .text(let before)? = hold.keys.last {
            hold.keys[hold.keys.count - 1] = .text(before + more)
        } else {
            hold.keys.append(key)
        }
        return true
    }

    /// The count of keys held: a run of characters is one entry.
    private var heldCount: Int { live?.keys.reduce(0) { $0 + $1.length } ?? 0 }

    private var keyIsPlain: Bool {
        !keyFlags.contains(.maskCommand) && !keyFlags.contains(.maskControl) && !keyFlags.contains(.maskAlternate)
    }

    /// A key during the hold: typing is kept, anything else ends the hold.
    private func hold(_ key: String, shift: Bool, option: Bool) -> SelectStep {
        if keyIsPlain, !option, heldCount < Self.heldCapacity {
            if key == "return" { _ = keep(.enter); return .pending }
            if let character = Keys.character(for: key, shift: shift) { _ = keep(.text(character)); return .pending }
        }
        endHold()
        handingBack = true
        return .pending
    }

    /// ⌫ during the hold.
    private func holdDelete() {
        if keyIsPlain, heldCount < Self.heldCapacity {
            _ = keep(.delete)
            return
        }
        // A ⌫ with a modifier is an edit the lens cannot keep in order;
        // what was typed goes in first and the ⌫ follows it, as struck.
        let pid = live?.pid ?? focusedPid
        endHold()
        AXFieldSource.strike(51, to: pid, pace: 0, flags: keyFlags)
    }

    /// Put what was held in now and let the keys go, for a key that cannot
    /// wait for the fix.
    private func endHold() {
        guard let hold = live else { return }
        let keys = hold.keys
        hold.keys = []
        hold.ended = true
        live = nil
        guard !keys.isEmpty else { return }
        replay(hold.pid, keys, false) {}
    }

    /// The marks after a fix, moved by the length it changed. A mark
    /// before the fix, or overlapping it, is where it was.
    static func moved(_ marks: [EditorController.Mark], past fixed: EditorIssue) -> [EditorController.Mark] {
        let delta = (fixed.replacement as NSString).length - fixed.range.length
        let end = fixed.range.location + fixed.range.length
        guard delta != 0 else { return marks }
        return marks.map { mark in
            guard mark.issue.range.location >= end else { return mark }
            var issue = mark.issue
            issue.range.location += delta
            return EditorController.Mark(issue: issue, rect: mark.rect)
        }
    }

    private func shift(past fixed: EditorIssue) {
        let moved = Self.moved(editorMarks, past: fixed)
        for (before, after) in zip(editorMarks, moved) where before.issue != after.issue {
            shiftedFrom[after.issue] = shiftedFrom[before.issue] ?? before.issue
        }
        editorMarks = moved
    }

    enum EditorAnswer { case fix, ignore, learn }

    static func fixAllOffer(count: Int) -> ModePill.Offer? {
        guard count > 0 else { return nil }
        return ModePill.Offer(key: "⏎", words: count > 1 ? "Fix all \(count)" : "Fix", lit: true)
    }

    /// ⏎: every fix the lens shows, at once, and the lens is done. It
    /// stands only while the fixes land, keeping what the hand types for
    /// after them, then ends, so the next key (a second ⏎ that sends the
    /// message, a ⌫) is the app's. Taking the fixes back is the app's own
    /// ⌘Z.
    private func editorFixAll() -> SelectStep {
        guard let editor, !editorMarks.isEmpty else { return .pending }
        let marks = editorMarks
        answered.append(contentsOf: marks.map { shiftedFrom[$0.issue] ?? $0.issue })
        editorMarks = []
        entryTyped = ""
        entryLabels = []
        let lift = holdKeys()
        editor.fixAll(marks) { _ in lift() }
        overlay.hide()
        return closeWhenLanded()
    }

    /// The lens's last word has been asked for. Landed already, with
    /// nothing held: the lens ends with this key. Still landing: the lens
    /// stands, keys held, and ends when the hold lets go.
    private func closeWhenLanded() -> SelectStep {
        guard let hold = live else {
            firedTextInput = true
            return .done
        }
        hold.closes = true
        showPill(text: nil, offer: nil)
        return .pending
    }

    /// The lens has nothing lettered: the next key that is not its own
    /// belongs to the app.
    private var handingBack = false

    private func editorPick(letter: String, answer: EditorAnswer) -> SelectStep {
        let candidate = entryTyped + letter.lowercased()
        switch HintLabels.match(typed: candidate, labels: entryLabels) {
        case .exact(let index):
            let mark = editorMarks[index]
            answered.append(shiftedFrom[mark.issue] ?? mark.issue)
            entryTyped = ""
            editorMarks.remove(at: index)
            entryLabels = HintLabels.labels(count: editorMarks.count, alphabet: letters)
            // The last mark of an app that takes typing waits for the typing
            // to land; the lens stands, its keys its own, until it has.
            let last = editorMarks.isEmpty
            let holds = last && answer == .fix && holdsFix(focusedPid)
            switch answer {
            case .fix:
                // The text is about to move under every mark after this
                // one: they are moved with it now, not when the look after
                // the fix finds them, so a second letter struck at once
                // names the words where they will stand.
                shift(past: mark.issue)
                if holds {
                    let lift = holdKeys()
                    editor?.fix(mark) { _ in lift() }
                } else {
                    editor?.fix(mark) { _ in }
                }
            case .ignore: editor?.ignore(mark)
            case .learn: editor?.learn(mark)
            }
            if holds {
                overlay.hide()
                return closeWhenLanded()
            }
            // The last mark ends the lens; otherwise it stands and letters
            // what remains once the text settles.
            firedTextInput = last
            if last { overlay.hide() } else { renderEditor() }
            return .done
        case .partial:
            entryTyped = candidate
            renderEditor()
            return .pending
        case .none:
            // A letter no label continues clears the prefix, and the full
            // set comes back with it.
            entryTyped = ""
            renderEditor()
            return .pending
        }
    }

    // MARK: - The click door

    /// The engine's hints grammar feeds here at the `;` door — same keys,
    /// same core, the step vocabulary translated at the seam. Control is
    /// the system's own word for a secondary click, and it is read only
    /// from the keystroke that completes a pick — on a two-letter label,
    /// the last key decides, so the button can be chosen as late as the
    /// final letter.
    func clickKey(_ letter: String, shift: Bool, control: Bool, option: Bool = false) -> HintStep {
        controlAtPick = control
        firedTextInput = false
        defer { controlAtPick = false }
        let step = key(letter, shift: shift, option: option)
        if handingBack {
            handingBack = false
            return .handBack
        }
        switch step {
        case .done: return firedTextInput ? .firedFocus : .fired
        case .pending: return .pending
        }
    }

    /// True only for the synchronous span of the keystroke being handled.
    private var controlAtPick = false
    /// The fire just focused a text input — the engine ends the mode even
    /// in sticky, because the next keystrokes belong in the field. Known
    /// synchronously for entry picks and for OCR-geometry picks (whose
    /// rects are pure arithmetic); an AX-geometry pick resolves its owner
    /// off the tap and simply keeps today's sticky behavior.
    private var firedTextInput = false

    private func entryPick(letter: String) -> SelectStep {
        let candidate = entryTyped + letter.lowercased()
        switch HintLabels.match(typed: candidate, labels: entryLabels) {
        case .exact(let index):
            let target = entryLabeled[index]
            let rightClick = controlAtPick
            firedTextInput = target.isTextInput && !rightClick
            entryTyped = ""
            committedOutcome = "entry"
            Log.info("select", ["outcome": "entry-fired", "right": rightClick])
            OffTap.run { HintTargets.fire(target, rightClick: rightClick) }
            return .done
        case .partial:
            entryTyped = candidate
            renderEntry()
            return .pending
        case .none:
            entryTyped = ""
            renderEntry()
            return .pending
        }
    }

    /// The entry chips, filtered by any capital prefix underway. Shown
    /// only while the query is empty: the moment aiming starts, the
    /// search universe owns the glass, and it owns it again the moment
    /// the query walks back to nothing.
    /// Where the click door's chips are spent. The rule is the doctrine's
    /// — a chip goes where typing cannot reach — and the word world is the
    /// index that typing actually searches, so it is the only honest way
    /// to ask the question. Being named by a role is not the same as
    /// painting a word: an icon button is an `AXButton` with nothing on it
    /// to type, and until this was measured those targets wore no chip and
    /// answered to no search, which left the pointer as their only door.
    ///
    /// The tree answers before the screen does, so the chips wait for the
    /// first world and are spent once — they may not move under a hand
    /// that has begun to read them. A harvest small enough to wear single
    /// letters needs no words at all: everything gets one, which is the
    /// small window's whole experience.
    private func labelEntry(force: Bool = false) {
        guard door == .click, let found = entryHarvest else { return }
        guard HintLabels.spendChipsNow(harvested: found.count, alphabet: letters.count,
                                       words: units.count, forced: force) else { return }
        let words = units.map(\.frame)
        var wordless = 0
        let unreachable = found.map { target -> Bool in
            if target.viaAction || target.isTextInput { return true }
            if HintLabels.paintsWord(target: target.frame, words: words) { return false }
            wordless += 1
            return true
        }
        let chipped = HintLabels.chipped(unreachable: unreachable, alphabet: letters)
        let labels = HintLabels.labels(count: chipped.count, alphabet: letters)
        // The harvest answers twice: chips, then the owners that came
        // after them. The second answer must not move a chip.
        let sameChips = labels == entryLabels
            && chipped.map { found[$0].frame } == entryLabeled.map(\.frame)
        entryLabeled = chipped.map { found[$0] }
        entryLabels = labels
        entryChipsSettled = true
        Log.info("hints", ["harvested": found.count, "chips": chipped.count,
                           "byAction": found.filter { $0.viaAction }.count,
                           "wordless": wordless, "words": units.count,
                           "alphabet": letters.count])
        // Counted only while the hands have not yet moved: chips arriving
        // after the first key never greeted anyone.
        if firstKeyAt == nil { entryChipsAtEntry = chipped.count }
        if !sameChips { renderEntry() }
    }

    private func renderEntry() {
        guard door == .click, core?.query.isEmpty != false else { return }
        let chips: [SelectOverlay.Chip] = zip(entryLabels, entryLabeled).compactMap {
            label, target in
            guard entryTyped.isEmpty || label.hasPrefix(entryTyped) else { return nil }
            return SelectOverlay.Chip(label: label, frames: [target.frame],
                                      style: .target)
        }
        // A capital is a pick, not a search: the chips show it narrowing;
        // the pill shows only what is being searched for.
        showPill(text: nil)
        overlay.show(chips: chips, anchor: [], over: windowFrame, typed: entryTyped)
    }

    /// The commit: the picked word supplies the point, and the point is
    /// clicked. The harvest is consulted for one fact only — whether a
    /// text input owns the point — so a sticky mode can end before the
    /// typing arrives. The click always runs off the tap; so does geometry
    /// for anything AX-backed. Only the OCR branch may resolve on the tap
    /// — it is arithmetic over recognizer data, no AX anywhere — and that
    /// carve-out is load-bearing for the text-input case above.
    private func performClick(on match: SelectCore.Match) {
        guard units.indices.contains(match.element) else { return }
        let unit = units[match.element]
        let range = match.range
        let owners = entryTargets
        let rightClick = controlAtPick
        committedOutcome = "clicked"
        // OCR rects are pure arithmetic, so an OCR-geometry pick can know
        // its owner before returning — which is what lets a text-input
        // fire end even a sticky mode in time to receive the typing.
        var resolvedPoint: CGPoint?
        if case .ocr = unit.geometry,
           let rect = boundsRects(unit: unit, range: range).first {
            let point = CGPoint(x: rect.midX, y: rect.midY)
            resolvedPoint = point
            let owner = HintTargets.owner(of: point, among: owners)
            firedTextInput = (owner?.isTextInput ?? false) && !rightClick
        }
        Log.info("select", ["outcome": "clicked", "chars": range.length,
                            "right": rightClick])
        OffTap.run { [weak self] in
            guard let self else { return }
            let point: CGPoint
            if let resolvedPoint {
                point = resolvedPoint
            } else if let rect = self.boundsRects(unit: unit, range: range).first {
                point = CGPoint(x: rect.midX, y: rect.midY)
            } else {
                return
            }
            Self.click(at: point, right: rightClick)
            Log.info("hint", ["action": rightClick ? "right-click" : "click",
                              "text": HintTargets.owner(of: point, among: owners)?.isTextInput ?? false])
        }
    }

    private static func click(at point: CGPoint, right: Bool) {
        Pointer.post(SyntheticPointer.click(at: point, right: right))
    }

    // MARK: - The aim door

    /// The picked word supplies the point, and the point is the whole
    /// verb: the pointer is moved there and nothing is pressed, focused,
    /// or copied. The wheel is addressed by the pointer, so this is how a
    /// pane with no name in any tree is scrolled — by a word painted in
    /// it. OCR geometry resolves on the tap, arithmetic over recognizer
    /// data; AX geometry goes off it, the way every AX read does.
    private func performAim(on match: SelectCore.Match) {
        guard units.indices.contains(match.element) else { return }
        let unit = units[match.element]
        let range = match.range
        committedOutcome = "aimed"
        let text = unit.run.text as NSString
        let label = NSMaxRange(range) <= text.length ? text.substring(with: range) : nil
        Log.info("select", ["outcome": "aimed", "chars": range.length, "world": world.rawValue])
        let frame = windowFrame
        let land: (CGRect) -> Void = { [weak self] rect in
            DispatchQueue.main.async {
                guard let self else { return }
                self.aim?(CGPoint(x: rect.midX, y: rect.midY), label)
                // The aimed word keeps its line while scroll mode stands:
                // the place the wheel acts on stays marked until it ends.
                self.aimMark = rect
                self.overlay.hold(spans: [rect], over: frame)
            }
        }
        if case .ocr = unit.geometry,
           let rect = boundsRects(unit: unit, range: range).first {
            land(rect)
            return
        }
        OffTap.run { [weak self] in
            guard let self, let rect = self.boundsRects(unit: unit, range: range).first else { return }
            land(rect)
        }
    }

    /// Sticky `lode ⇧;` after a fire: the app may have changed — a beat,
    /// then the whole capture again, entry chips and all (`rescanning`'s
    /// work). The fired session closes as every session does, record and
    /// all, and the next opens over the glass it leaves: one session, one
    /// verb counted, one record. At the editor's door a fire is a fix, and
    /// the lens looks at its marks again once the field settles.
    func rescanClick() {
        move(.fired)
    }

    /// How long the app is given to answer a sticky click before the next
    /// session reads it.
    static let rescanAfter: Duration = .milliseconds(500)

    /// The rescan's beat is over: the fired session closes and the next one
    /// opens. Returns what opens its visit, for the rescanning visit's own
    /// sender, or nil when no window is focused to read and the fired
    /// session stands as it is until the next fire.
    fileprivate func rescanned() -> SelectSession.Event? {
        guard let opening = opening(door: .click, sticky: true) else { return nil }
        close()
        return open(opening)
    }

    // MARK: - The ghost highlight

    /// Every system keyDown passes through here first while a held
    /// highlight exists. Plain ⌘C copies the span and dissolves — served
    /// by Lodestar, because read-only text has no selection for the app
    /// to serve. Escape dissolves. Anything else dissolves and proceeds.
    /// Returns whether the key was consumed. First line is the fast path:
    /// this runs for every keystroke on the machine.
    func ghostHandleKey(key: String, held: Bool, flags: CGEventFlags) -> Bool {
        // The end word's tail first, ghost or no ghost — a native
        // selection holds no ghost, and there the stray letters would
        // replace the selected text itself. A chord, a held key, or a
        // capital is intent and ends the absorption on the spot.
        if let tail = ghostContinuation,
           Ambient.current.clock.now >= tail.fedAt.advanced(by: Self.tailPatience) {
            ghostContinuation = nil
        }
        if ghostContinuation != nil {
            let chord = flags.contains(.maskCommand) || flags.contains(.maskControl)
                || flags.contains(.maskAlternate)
            let shifted = flags.contains(.maskShift)
            if !held, !chord, let character = SelectCore.searchCharacter(for: key) {
                if !shifted, ghostContinuation!.rest.consume(character) {
                    ghostContinuation!.fedAt = Ambient.current.clock.now
                    if ghostContinuation!.rest.exhausted { ghostContinuation = nil }
                    return true
                }
                // A capital while the tail is still pending is the pick
                // the hand had planned before uniqueness made it. Passed
                // through, it replaced the native selection the span had
                // just made, or typed into the page beneath the highlight.
                // Swallowed once; the absorption ends with it.
                if shifted, key.count == 1, key.first?.isLetter == true,
                   ghostContinuation!.rest.consumePlannedPick() {
                    ghostContinuation = nil
                    Log.info("select", ["auto": "planned-pick", "swallowed": true])
                    return true
                }
            }
            ghostContinuation = nil
        }
        guard let ghost else { return false }
        if held {
            dissolveGhost()
            return false
        }
        let plainCommand = flags.contains(.maskCommand)
            && !flags.contains(.maskAlternate) && !flags.contains(.maskControl)
            && !flags.contains(.maskShift)
        if key == "c", plainCommand {
            Log.info("select", ["outcome": "ghost-copied", "chars": (ghost.text as NSString).length])
            let span = (text: ghost.text, rects: ghost.rects)
            dissolveGhost()
            // Verified already, or being verified: what stands is served
            // and the reading under way finishes it. Read again from
            // nothing, the pixels went back over the corrected text.
            if ghost.copy == copyGeneration {
                serve(span.text)
            } else {
                serveVerified(span)
            }
            return true
        }
        if key == "escape" {
            dissolveGhost()
            return true
        }
        dissolveGhost()
        return false
    }

    private func holdGhost(text: String, rects: [CGRect], note: String? = nil) {
        ghost = Ghost(text: text, rects: rects)
        overlay.hold(spans: rects, over: windowFrame)
        // The auto-copy receipt: a copy is invisible and the highlight
        // alone does not announce it. It rode the band once; the band is
        // the pill now, and the pill is down by the time the ghost stands.
        if let note { flash(note) }
        guard ghostClickMonitor == nil else { return }
        ghostClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            // Lodestar's own drag-and-copy presses too; the highlight it
            // is verifying must not dissolve under it.
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.ownMark else { return }
            DispatchQueue.main.async { self?.dissolveGhost() }
        }
    }

    private func dissolveGhost() {
        // The tail dies with the highlight it was protecting. It is NOT
        // cleared in exit(): like the ghost, it outlives the mode by
        // design — exit runs a beat after the committing pick.
        ghostContinuation = nil
        if let monitor = ghostClickMonitor { NSEvent.removeMonitor(monitor) }
        ghostClickMonitor = nil
        guard ghost != nil else { return }
        ghost = nil
        overlay.hide()
    }

    // MARK: - Committing

    /// What a span reads as and where it lies: one piece per unit it
    /// covers, gathered in the order the core placed them. Pieces join
    /// with newlines — the same joiner stitching already puts between the
    /// lines of one run — so a copy taken across four runs pastes as the
    /// four lines it looked like.
    private func gather(_ pieces: [SelectCore.Match]) -> (text: String, rects: [CGRect]) {
        var parts: [String] = []
        var rects: [CGRect] = []
        var bare: [CGRect] = []
        var confirmed = 0, repaired = 0, declined = 0, axRead = 0
        for piece in pieces {
            guard units.indices.contains(piece.element) else { continue }
            let unit = units[piece.element]
            var text = (unit.run.text as NSString).substring(with: piece.range)
            // Pixel-sensed text is repaired against the accessibility walk
            // piece by piece: recognition's rare single-glyph confusions
            // must never reach a pasteboard when the truth was readable.
            if case .ocr = unit.geometry {
                if let truth = grounding.repair(text) {
                    if truth == text { confirmed += 1 } else { repaired += 1 }
                    text = truth
                } else {
                    declined += 1
                }
            } else {
                axRead += 1
            }
            parts.append(text)
            // The highlight is trimmed like a real selection: a piece draws
            // from its first glyph to its last, never over the whitespace
            // at its ends. A piece of nothing but whitespace draws nothing,
            // and its text stays in the copy.
            if let drawn = SelectCore.highlightRange(piece.range, in: unit.run.text) {
                rects.append(contentsOf: boundsRects(unit: unit, range: drawn))
            } else {
                bare.append(contentsOf: boundsRects(unit: unit, range: piece.range))
            }
        }
        groundingNote = "confirmed=\(confirmed) repaired=\(repaired) declined=\(declined) ax=\(axRead)"
        // A span of nothing but whitespace is left as it is, not as nothing.
        return (parts.joined(separator: "\n"), rects.isEmpty ? bare : rects)
    }

    private func commit(pieces: [SelectCore.Match]) {
        guard pieces.count == 1, let only = pieces.first,
              units.indices.contains(only.element) else {
            return commitAcross(pieces)
        }
        let unit = units[only.element]
        if let editable = unit.editable {
            // A real selection: the app's own highlight, and every verb
            // the app knows — copy, replace, delete — from muscle memory.
            AX.set(editable, kAXFocusedAttribute, to: true)
            // The highlight is what the copy will hold: no space at its ends.
            let range = SelectCore.trimmedRange(only.range, in: unit.run.text)
            var cfRange = CFRange(location: range.location, length: range.length)
            if let value = AXValueCreate(.cfRange, &cfRange) {
                let error = AXUIElementSetAttributeValue(
                    editable, kAXSelectedTextRangeAttribute as CFString, value)
                if error != .success {
                    flash("✕ The app refused the selection")
                }
            }
            Log.info("select", ["outcome": "selected", "chars": only.range.length])
            committedOutcome = "native"
            // One rule across every ending: the native selection still
            // stands for cut and retype; the copy just arrived early.
            if copyOnComplete { serve(gather(pieces).text) }
            return
        }
        // Read-only, or sensed from pixels. First, grounding: if the
        // focused element is editable and holds this exact text, the span
        // becomes a real native selection — the pixel sensor found it, the
        // accessibility truth commits it, and every editor verb works.
        let span = gather(pieces)
        if case .ocr = unit.geometry, commitToFocusedEditable(SelectCore.trimmedForCopy(span.text)) {
            Log.info("select", ["outcome": "grounded-selected", "chars": only.range.length])
            committedOutcome = "grounded"
            if copyOnComplete { serve(span.text) }
            return
        }
        hold(span, pieces: 1)
    }

    /// A span that crosses units. No app can be asked to select across its
    /// own element boundaries, so this ending is always the held
    /// highlight — one rectangle per piece, one copy behind them all.
    private func commitAcross(_ pieces: [SelectCore.Match]) {
        guard !pieces.isEmpty else { return }
        hold(gather(pieces), pieces: pieces.count)
    }

    private func hold(_ span: (text: String, rects: [CGRect]), pieces: Int) {
        guard !span.rects.isEmpty else {
            flash("✕ That text moved before it was picked")
            return
        }
        Log.info("select", ["outcome": "held",
                            "chars": (span.text as NSString).length, "pieces": pieces,
                            "grounding": groundingNote])
        committedOutcome = "held"
        // The receipt rides the band, quiet and in place: a copy is an
        // invisible state change, and the highlight alone does not say it
        // happened.
        holdGhost(text: span.text, rects: span.rects,
                  note: copyOnComplete ? "⌖ copied" : nil)
        if copyOnComplete { serveVerified(span) }
    }

    // MARK: - The verified copy

    /// The pasteboard write for a pixel-sensed span, made deliberate.
    ///
    /// The pixels are served at once, so a ⌘V is never early. Then two
    /// second readings correct them. The app is asked to select the
    /// same span by a synthetic drag and to copy it; when its text agrees
    /// with the pixels up to the confusable glyphs, the app's copy is the
    /// truth, and the mode ends natively — the app's own highlight the
    /// ending, Lodestar's dissolved. And the span is read again from the
    /// frozen frame, cropped and upscaled with the recognizer's
    /// alternatives consulted, which serves when the app could not. The
    /// drag never lands on a control: a press on a button is a press,
    /// so both ends are checked by role first. Aiming stays fast and
    /// stays pixels; only what leaves the clipboard is read twice.
    private func serveVerified(_ span: (text: String, rects: [CGRect])) {
        let pixel = span.text
        serve(pixel)
        copyGeneration += 1
        let token = copyGeneration
        if ghost?.text == pixel { ghost?.copy = token }
        let began = ContinuousClock.now
        let attempt = VerifiedCopy(pixel: pixel)

        // The second reading, off the main thread, structure-preserving:
        // it may fix glyphs and never line breaks, so the promise the
        // highlight made is the text that lands.
        let frameRect = windowFrame
        let reading = rereading ?? frozen.map { frame in
            { rects, answer in
                DispatchQueue.global(qos: .userInitiated).async {
                    answer(rects.compactMap { OCRSense.reread(image: frame, rect: $0, windowFrame: frameRect) })
                }
            }
        }
        if let reading {
            reading(span.rects) { [weak self] lines in
                let text = lines.joined(separator: "\n")
                // Glyphs may change; the shape may not. The reading is
                // laid over the pixels' own spacing, and refused when it
                // does not fit glyph for glyph or does not agree.
                let laid = lines.isEmpty ? nil : OCRSense.overlay(reading: text, onto: pixel)
                let usable = laid.map { OCRSense.agrees(pixel, $0) } ?? false
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.copyGeneration == token else { return }
                    attempt.reread = usable ? laid : nil
                    attempt.rereadDone = true
                    self.settleCopy(attempt, token: token, began: began)
                }
            }
        } else {
            attempt.rereadDone = true
        }

        guard dragSelect(span.rects) else {
            attempt.appDone = true
            attempt.appText = nil
            settleCopy(attempt, token: token, began: began)
            return
        }
        let before = SystemEvents.pasteboard.changeCount
        // ⌘C once the app has taken the mouse-up, then a short watch for
        // the pasteboard to move.
        appCopyWatch = Task { @MainActor [weak self] in
            do { try await Ambient.sleep(for: .milliseconds(90)) } catch { return }
            guard !Task.isCancelled, self?.copyGeneration == token else { return }
            Self.postCopy()
            let watched = await recur(Self.appCopyLooks, label: "select.app-copy") { _ in
                guard let self, self.copyGeneration == token else { return .stop }
                let board = SystemEvents.pasteboard
                guard board.changeCount != before else { return .continue }
                attempt.appText = board.string(forType: .string)
                attempt.appDone = true
                self.settleCopy(attempt, token: token, began: began)
                return .stop
            }
            // Every look taken and the pasteboard never moved: the app's
            // reading is in, and it is nothing.
            guard watched == .scheduleEnded, let self, self.copyGeneration == token else { return }
            attempt.appDone = true
            self.settleCopy(attempt, token: token, began: began)
        }
    }

    private final class VerifiedCopy {
        let pixel: String
        var reread: String?
        var rereadDone = false
        var appText: String?
        var appDone = false
        var settled = false
        init(pixel: String) { self.pixel = pixel }
    }

    /// Both readings in: decide what stands on the pasteboard, and how
    /// the mode ends.
    private func settleCopy(_ attempt: VerifiedCopy, token: Int, began: ContinuousClock.Instant) {
        guard copyGeneration == token, !attempt.settled else { return }
        let elapsed = Int(began.secondsElapsed * 1000)
        if attempt.appDone, let app = attempt.appText {
            // The app's glyphs, cut to the pixels' extent: a drag's ends
            // land a character off, and the period it grabbed is not
            // part of the promise.
            if let truth = OCRSense.reconcile(pixel: attempt.pixel, app: app) {
                attempt.settled = true
                committedOutcome = "dragged"
                // The app's copy stands when it already says exactly that
                // and carries nothing else. Cut to the pixels, carrying a
                // space at an end, or riding with the app's own markup
                // (whose edges the highlight never showed), it is served
                // again as the trimmed plain text.
                let flavors = (SystemEvents.pasteboard.types ?? []).map(\.rawValue)
                let stands = SelectCore.appCopyStands(app: app, truth: truth, flavors: flavors)
                if !stands { serve(truth) }
                // Counts only, never the text: glyphs say whether the
                // app restored a space the pixels dropped or a glyph.
                Log.info("select", ["copy": "app", "chars": (truth as NSString).length,
                                    "pixelChars": (attempt.pixel as NSString).length,
                                    "changed": truth != attempt.pixel, "trimmed": truth != app,
                                    "richReplaced": !stands && SelectCore.trimmedForCopy(truth) == app,
                                    "ms": elapsed])
                // The app's own selection is the ending now.
                dissolveGhost()
                return
            }
            // The app selected something else: what it put on the
            // pasteboard is not what the highlight promised.
            Log.info("select", ["copy": "app disagreed", "appChars": (app as NSString).length,
                                "pixelChars": (attempt.pixel as NSString).length])
            attempt.appText = nil
            guard attempt.rereadDone else {
                serve(attempt.pixel)
                return
            }
        }
        guard attempt.appDone, attempt.rereadDone else { return }
        attempt.settled = true
        let final = attempt.reread ?? attempt.pixel
        if ghost?.copy == token { ghost?.text = final }
        if final != attempt.pixel
            || SystemEvents.pasteboard.string(forType: .string) != SelectCore.trimmedForCopy(final) {
            serve(final)
        }
        Log.info("select", ["copy": attempt.reread == nil ? "pixel" : "reread",
                            "changed": final != attempt.pixel, "ms": elapsed])
    }

    /// Roles a press can land on without pressing anything: text and the
    /// containers text lives in. A button, a link, a control of any kind
    /// refuses the drag, and the pixels stand.
    private static let dragSafeRoles: Set<String> = [
        "AXStaticText", "AXTextArea", "AXTextField", "AXWebArea", "AXGroup", "AXScrollArea",
        "AXCell", "AXRow", "AXTable", "AXOutline", "AXList", "AXLayoutArea", "AXLayoutItem",
        "AXSplitGroup", "AXWindow", "AXHeading", "AXGenericElement", "AXParagraph",
    ]

    private static func textLike(at point: CGPoint) -> Bool {
        let system = AX.systemWide()
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
              let element else { return false }
        AXUIElementSetMessagingTimeout(element, 0.25)
        guard let role = AX.string(element, kAXRoleAttribute) else { return false }
        return dragSafeRoles.contains(role)
    }

    /// Ask the app to select the span: the pointer walked to the first
    /// glyph, a press there, a drag to inside the last, a release. The
    /// pointer goes back where it was a beat later — walked back, not
    /// warped, so the app is told. False when either end is a control, or
    /// the span is too narrow to press inside.
    ///
    /// The walk before the press is load-bearing. Ghostty hands libghostty
    /// a press with no position at all; the position is whatever the last
    /// moved or dragged event carried. A bare press therefore started the
    /// selection wherever the pointer had last moved inside the window —
    /// the app's copy came back 985 characters for an 800-character span
    /// — and after a warp back, which sends nothing, its remembered
    /// position stayed at the previous span's end, so the next select of
    /// the same span selected nothing and no app copy arrived. That was
    /// the select that had to be done twice, the first time to put the
    /// pointer in place. Apps that read the position off the press itself
    /// see one extra move and nothing else.
    private func dragSelect(_ rects: [CGRect]) -> Bool {
        guard let first = rects.first, let last = rects.last,
              first.width > 4, last.width > 4 else { return false }
        let start = CGPoint(x: first.minX + Grid.hair, y: first.midY)
        let end = CGPoint(x: last.maxX - Grid.hair, y: last.midY)
        guard focusedFrame.contains(start), focusedFrame.contains(end) else {
            Log.info("select", ["copy": "drag refused", "reason": "outside the focused window"])
            return false
        }
        guard Self.textLike(at: start), Self.textLike(at: end) else {
            Log.info("select", ["copy": "drag refused", "reason": "control under an end"])
            return false
        }
        let origin = Pointer.location()
        Pointer.post(SyntheticPointer.drag(from: start, to: end))
        onMain(after: .milliseconds(60)) {
            Pointer.post(SyntheticPointer.home(origin))
        }
        return true
    }

    private static func postCopy() {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let code = Keys.codes["c"] else { return }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code),
                                      keyDown: down) else { continue }
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: ownMark)
            SystemEvents.post(event, tap: .cghidEventTap)
        }
    }

    /// The one pasteboard write, shared by every copying verb, and the
    /// one place a copy is trimmed: no space, tab or line break at its
    /// ends (`SelectCore.trimmedForCopy`).
    private func serve(_ text: String) {
        SystemEvents.pasteboard.clearContents()
        SystemEvents.pasteboard.setString(SelectCore.trimmedForCopy(text), forType: .string)
    }

    /// ⌘C with a start anchored and no far end yet: take that word and end
    /// the mode the way any span ends — copied, still highlighted, the
    /// next verb yours. The second anchor is what a span needs, not what a
    /// word needs, and most of what anyone reaches for is one word.
    func copySelection() -> SelectStep {
        guard let anchor = core?.anchor, units.indices.contains(anchor.element) else {
            flash("✕ Nothing is selected yet\n[⇧] and a letter selects, then [⌘][C] copies")
            return .pending
        }
        return copy(anchor: anchor, via: nil)
    }

    /// Escape would take the anchored word: the anchor door stands, and a start is placed with no far end. Anywhere else
    /// Escape only leaves.
    var escapeCopies: Bool {
        guard copyOnComplete, door == .anchor, let anchor = core?.anchor else { return false }
        return units.indices.contains(anchor.element)
    }

    /// Escape after the first anchor: the same
    /// ending ⌘C reaches. The engine ends the mode whatever happens here,
    /// so a word that moved is a quiet nothing rather than a flash on a
    /// band that is leaving.
    func copyOnEscape() {
        guard escapeCopies, let anchor = core?.anchor else { return }
        _ = copy(anchor: anchor, via: "escape")
    }

    private func copy(anchor: SelectCore.Match, via: String?) -> SelectStep {
        let span = gather([anchor])
        guard !span.text.isEmpty else {
            if via == nil { flash("✕ That text moved before it was picked") }
            return .pending
        }
        serve(span.text)
        // The same ending as a finished span, so the highlight standing
        // there is the same statement it always was — and the ending it
        // records is the one it actually reached, native or held.
        commit(pieces: [anchor])
        let chars = (span.text as NSString).length
        if let via {
            Log.info("select", ["outcome": "anchor-copied", "chars": chars, "via": via])
        } else {
            Log.info("select", ["outcome": "anchor-copied", "chars": chars])
        }
        return .done
    }

    /// A pixel-sensed span that lives, verbatim and uniquely, inside the
    /// focused editable element becomes a true selection there. Verbatim
    /// and unique on purpose: a grounding that guessed would be worse
    /// than a highlight that is honest about being pixels.
    private func commitToFocusedEditable(_ text: String) -> Bool {
        guard !text.contains("\n"), focusedPid != 0 else { return false }
        let app = AXUIElementCreateApplication(focusedPid)
        guard let focused = AX.element(app, kAXFocusedUIElementAttribute) else { return false }
        var flag: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(
            focused, kAXSelectedTextRangeAttribute as CFString, &flag) == .success,
            flag.boolValue,
            let value = AX.string(focused, kAXValueAttribute) else { return false }
        let haystack = value as NSString
        let first = haystack.range(of: text)
        guard first.location != NSNotFound else { return false }
        let next = haystack.range(
            of: text,
            range: NSRange(location: first.location + 1,
                           length: haystack.length - first.location - 1))
        guard next.location == NSNotFound else { return false }
        var cfRange = CFRange(location: first.location, length: first.length)
        guard let boxed = AXValueCreate(.cfRange, &cfRange) else { return false }
        return AXUIElementSetAttributeValue(
            focused, kAXSelectedTextRangeAttribute as CFString, boxed) == .success
    }

    // MARK: - The pixel sensor

    /// A recognizer pass, landed. The frozen frame is recognized twice
    /// (`Visit.recognize`): fast to be present within about
    /// a hundred milliseconds, accurate to be right a few hundred later,
    /// the second replacing the first through the same adoption that
    /// already lets richer passes replace poorer ones — unless an anchor
    /// has already landed, which pins the world the anchor indexes into.
    /// A copy made that early is served from the fast pass, with the AX
    /// grounding as its only repair — the price of never yanking a
    /// half-placed span out from under the hand.
    fileprivate func landOCR(_ lines: [OCRSense.Line], windows: [CGRect],
                             level: OCRSense.Level, ms elapsed: Int) {
        guard !lines.isEmpty else {
            Log.info("select", ["sense": "ocr-empty", "ms": elapsed])
            return
        }
        guard core?.anchor == nil else { return }
        adoptOCR(lines, windows: windows, level: level)
        if level == .accurate {
            observations?.latency(surface: "select-ocr", seconds: Double(elapsed) / 1000)
        }
        // `windows` is new in this line on purpose: its presence
        // in a log is what says the build that stitches by
        // window is the one running.
        Log.info("select", ["sense": level == .fast ? "ocr-fast" : "ocr",
                            "lines": lines.count,
                            "units": units.count, "ms": elapsed,
                            "windows": windows.count,
                            "app": appName])
    }

    /// The on-screen windows, front to back, as the window server draws
    /// them: which window a recognized line belongs to. Our own are left
    /// out — the band about to appear must not claim the text beneath it
    /// — and so is anything filed below the desktop or at screen-saver
    /// level and above, where system overlays live. Those are invisible
    /// by design and lie about ownership: a notch companion app was found
    /// holding a 624×320 window at the top of the screen, alpha 1, which
    /// claimed fourteen lines of the page beneath it.
    private static func windowStack() -> [CGRect] {
        let own = ProcessInfo.processInfo.processIdentifier
        let overlayLevel = Int(CGWindowLevelForKey(.screenSaverWindow))
        return CGWindows.list(onScreenOnly: true)
            .filter { $0.pid != own && $0.layer >= 0 && $0.layer < overlayLevel
                && $0.bounds.width >= 4 && $0.bounds.height >= 4 }
            .map(\.bounds)
    }

    /// The first moment the mode had anything to offer: entry to the
    /// first adopted sense, pixels or tree, whichever landed first. The
    /// audit's 0.89s median to first key was mostly this wait, and the
    /// instrument had no line for it.
    private var capturedAt: ContinuousClock.Instant?

    private func noteCaptured() {
        guard capturedAt == nil else { return }
        let now = ContinuousClock.now
        capturedAt = now
        observations?.latency(surface: "select-capture",
                              seconds: modeEnteredAt.map { $0.duration(to: now).inSeconds } ?? 0)
    }

    private func adoptOCR(_ lines: [OCRSense.Line], windows: [CGRect],
                          level: OCRSense.Level) {
        noteCaptured()
        ocrAdopted = true
        var leaves = lines.enumerated().map { index, line in
            SelectRuns.Leaf(id: index, text: line.text, frame: line.frame)
        }
        leaves.sort { a, b in
            let dy = a.frame.minY - b.frame.minY
            if abs(dy) > SelectRuns.lineTolerance { return dy < 0 }
            return a.frame.minX < b.frame.minX
        }
        let byID = Dictionary(uniqueKeysWithValues: lines.enumerated().map { ($0.offset, $0.element) })
        var units: [Unit] = []
        for run in SelectRuns.merge(leaves, windows: windows) {
            let used = Set(run.fragments.map(\.leaf))
            // Pick the handful of used lines out of the map — filtering
            // the whole dictionary per run made this O(runs × lines).
            let lines = Dictionary(uniqueKeysWithValues: used.compactMap { id in
                byID[id].map { (id, $0) }
            })
            units.append(Unit(run: run, leaves: [:], ocrLines: lines,
                              editable: nil, geometry: .ocr,
                              frame: lines.values.reduce(.null) { $0.union($1.frame) }))
        }
        // Index order is document order — a span across units takes
        // everything between them, so the array had better read the way
        // the page does.
        units.sort(by: Self.readingOrder)
        let query = core?.query ?? ""
        self.units = units
        // The words are what typing searches, so they are what says
        // which targets typing can reach: the click door's chips wait
        // for this and are spent here, once.
        if door == .click, !entryChipsSettled { labelEntry() }
        // Uniqueness may commit only on a settled world. The fast pass is
        // a sketch — a few lines short, rough around rare glyphs — and a
        // match unique in a sketch is not unique on the screen; it shows
        // chips and commits nothing. The accurate pass is the last shape
        // the screen takes, so a query already typed that is unique there
        // lands the anchor its next keystroke would have.
        let settled = level == .accurate
        world = settled ? .ocr : .ocrFast
        var rebuilt = SelectCore(
            elements: units.enumerated().map {
                SelectCore.Element(id: $0.offset, text: $0.element.run.text,
                                   frame: $0.element.frame)
            },
            alphabet: letters, autoAnchor: autoAnchorAllowed && settled)
        var seeded = SelectCore.Effect.none
        if !query.isEmpty { seeded = rebuilt.seed(query: query, settled: settled) }
        core = rebuilt
        if case .anchored = seeded {
            Log.info("select", ["auto": "anchor", "query": (query as NSString).length,
                                "world": world.rawValue, "seeded": true])
            if aimIfAnchored() { return }
        }
        replayPendingKeys()
        render()
    }

    // MARK: - Harvest

    /// What one pass of the walk found: the text-bearing elements in
    /// reading order, how many it visited, and the grounding built from them.
    fileprivate struct HarvestPass {
        let found: [Found]
        let visited: Int
        let ms: Int
        let grounding: OCRSense.Grounding
    }

    /// One text-bearing element the walk found, as the tree's world adopts it.
    typealias Found = (element: AXUIElement, frame: CGRect, text: String,
                       settable: Bool, bounded: Bool, lineTier: Bool)

    /// How many passes the walk takes, at most, before it stops waiting for
    /// two to agree.
    static let harvestPasses = 5

    /// Bounded walk for text-bearing elements, off the main thread, with
    /// three lessons the browser taught the hard way. **Batched reads**:
    /// role, position, size, and children come back in one AX round trip
    /// instead of four. **Viewport pruning**: a container whose frame is
    /// real and off-window is skipped with its whole subtree, which is
    /// what makes depth affordable. **Convergence**: Chromium materializes
    /// its tree lazily after `AXManualAccessibility` is set, so a single
    /// walk reads a half-built page — the harvest re-walks every beat
    /// until two passes agree, presenting each pass as it lands so the
    /// mode is usable immediately and complete moments later. (Warming
    /// happens at focus time — `AXWarmer` — so by the time anyone enters
    /// the mode, the tree has usually been building for minutes.)
    fileprivate static func walk(_ window: WindowModel.Window) -> HarvestPass {
        let windowElement = window.element
        let windowFrame = window.frame
        let pid = window.pid
        let began = ContinuousClock.now
        let app = AXUIElementCreateApplication(pid)
        AXWarmer.ask(app, pid: pid)

        var found: [Found] = []
        var visited = 0
        var totalChars = 0
        let deadline = ContinuousClock.now + .seconds(2.5)
        let batch = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute,
                     kAXChildrenAttribute] as CFArray

        func boundsWork(_ element: AXUIElement, _ length: Int) -> Bool {
            var range = CFRange(location: 0, length: min(2, max(1, length)))
            guard let parameter = AXValueCreate(.cfRange, &range) else { return false }
            var out: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(
                element, kAXBoundsForRangeParameterizedAttribute as CFString,
                parameter, &out) == .success,
                let raw = out, CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
            var rect = CGRect.zero
            guard AXValueGetValue(raw as! AXValue, .cgRect, &rect) else { return false }
            return rect.width > 0 && rect.height > 0
        }

        func settable(_ element: AXUIElement) -> Bool {
            var flag: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(
                element, kAXSelectedTextRangeAttribute as CFString, &flag) == .success
            else { return false }
            return flag.boolValue
        }

        func walk(_ element: AXUIElement, depth: Int) {
            guard depth < 50, visited < 40_000, found.count < 600,
                  totalChars < 200_000, ContinuousClock.now < deadline else { return }
            visited += 1

            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(
                element, batch, AXCopyMultipleAttributeOptions(rawValue: 0),
                &values) == .success,
                let array = values as? [CFTypeRef], array.count == 4 else { return }

            let role = array[0] as? String
            if let role, Self.skipRoles.contains(role) { return }
            var frame: CGRect?
            if CFGetTypeID(array[1]) == AXValueGetTypeID(),
               CFGetTypeID(array[2]) == AXValueGetTypeID() {
                var point = CGPoint.zero
                var size = CGSize.zero
                if AXValueGetValue(array[1] as! AXValue, .cgPoint, &point),
                   AXValueGetValue(array[2] as! AXValue, .cgSize, &size) {
                    frame = CGRect(origin: point, size: size)
                }
            }
            // The pruning that makes depth affordable.
            if let frame, frame.width > 1, frame.height > 1,
               !frame.intersects(windowFrame.insetBy(dx: -Grid.close, dy: -Grid.close)) {
                return
            }

            if let role, Self.textRoles.contains(role), role != "AXWebArea",
               let frame, frame.width >= 4, frame.height >= 4,
               frame.intersects(windowFrame),
               let text = AX.string(element, kAXValueAttribute),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let editable = settable(element)
                let bounded = boundsWork(element, (text as NSString).length)
                // A terminal grid: readable multi-line text with no
                // per-range geometry. Line arithmetic places rows
                // honestly when the implied cell height is plausible;
                // a scrollback-sized value fails the sanity check and
                // stays excluded rather than guessed at.
                var lineTier = false
                if !bounded, !editable, role == "AXTextArea" {
                    // Counted the way the renderer counts rows —
                    // .byLines, one terminator of any spelling per
                    // line, no phantom row for a trailing newline —
                    // so the cell this check approves is the cell
                    // that gets drawn.
                    var lines = 0
                    (text as NSString).enumerateSubstrings(
                        in: NSRange(location: 0, length: (text as NSString).length),
                        options: [.byLines, .substringNotRequired]
                    ) { _, _, _, _ in lines += 1 }
                    let cell = frame.height / CGFloat(max(1, lines))
                    lineTier = lines >= 3 && cell >= 8 && cell <= 40
                }
                // Read-only text with no geometry at all cannot wear
                // chips — excluded. An *editable* field without
                // geometry keeps its place: its frame interpolates
                // well enough, and a URL bar that vanished from the
                // mode was a hole users hit immediately.
                if bounded || editable || lineTier {
                    totalChars += (text as NSString).length
                    found.append((element: element, frame: frame, text: text,
                                  settable: editable, bounded: bounded, lineTier: lineTier))
                }
            }
            guard CFGetTypeID(array[3]) == CFArrayGetTypeID(),
                  let children = array[3] as? [AXUIElement] else { return }
            for child in children {
                walk(child, depth: depth + 1)
            }
        }

        walk(windowElement, depth: 0)
        // Reading order before stitching: top to bottom, then left to
        // right — what the merge relies on.
        found.sort { (a: Found, b: Found) -> Bool in
            let dy: CGFloat = a.frame.minY - b.frame.minY
            if abs(dy) > SelectRuns.lineTolerance { return dy < 0 }
            return a.frame.minX < b.frame.minX
        }
        let elapsed = Int(began.secondsElapsed * 1000)
        return HarvestPass(found: found, visited: visited, ms: elapsed,
                           grounding: OCRSense.Grounding(found.map(\.text)))
    }

    /// A pass of the walk, landed. Returns whether another is due: the tree
    /// is still growing, and patience has not run out.
    fileprivate func landHarvest(_ pass: HarvestPass, attempt: Int) -> Bool {
        let found = pass.found
        grounding = pass.grounding
        // Present what this pass found — unless the pixel sensor
        // already answered (accessibility then serves only as
        // grounding), or a span is already half-placed, in which
        // case coverage is frozen: swapping the world out from
        // under an anchor breaks its promise.
        let grew = found.count > lastPassLeaves
        if !ocrAdopted, core?.anchor == nil, grew || core == nil {
            if !found.isEmpty { noteCaptured() }
            adopt(found)
        }
        Log.info("select", ["leaves": found.count, "units": units.count,
                            "visited": pass.visited, "ms": pass.ms,
                            "attempt": attempt, "app": appName])
        // Convergence: another beat, another pass, until two agree
        // or patience runs out.
        let unsettled = attempt < Self.harvestPasses && found.count != lastPassLeaves
        lastPassLeaves = found.count
        return unsettled
    }

    /// Rebuild units and the core from a harvest pass, carrying the
    /// user's typed query across so a richer pass upgrades the world
    /// mid-thought instead of resetting it.
    /// The tree's world adopted. Internal so a scenario can hand the
    /// session words without a screen.
    func adopt(_ found: [Found]) {
        func standalone(_ item: Found, editable: Bool, geometry: Unit.Geometry) -> Unit {
            let length = (item.text as NSString).length
            return Unit(
                run: SelectRuns.Run(
                    text: item.text,
                    fragments: [SelectRuns.Fragment(
                        leaf: 0,
                        range: NSRange(location: 0, length: length),
                        localRange: NSRange(location: 0, length: length))]),
                leaves: [0: item.element],
                ocrLines: [:],
                editable: editable ? item.element : nil,
                geometry: geometry,
                frame: item.frame)
        }
        var units: [Unit] = []
        for item in found where item.settable {
            units.append(standalone(item, editable: true,
                                    geometry: item.bounded ? .ax : .interpolated(item.frame)))
        }
        for item in found where !item.settable && item.lineTier {
            units.append(standalone(item, editable: false, geometry: .lines(item.frame)))
        }
        let readOnly = found.enumerated().filter { !$0.element.settable && !$0.element.lineTier }
        let leaves = readOnly.map {
            SelectRuns.Leaf(id: $0.offset, text: $0.element.text, frame: $0.element.frame)
        }
        let handles = Dictionary(uniqueKeysWithValues: readOnly.map {
            ($0.offset, $0.element.element)
        })
        let frames = Dictionary(uniqueKeysWithValues: readOnly.map {
            ($0.offset, $0.element.frame)
        })
        for run in SelectRuns.merge(leaves) {
            let used = Set(run.fragments.map(\.leaf))
            units.append(Unit(run: run,
                              leaves: handles.filter { used.contains($0.key) },
                              ocrLines: [:], editable: nil, geometry: .ax,
                              frame: used.compactMap { frames[$0] }
                                  .reduce(.null) { $0.union($1) }))
        }
        // Editables were hoisted to the front to build; reading order is
        // what a span crossing units walks, so the array is put back into
        // it before anything indexes into it.
        units.sort(by: Self.readingOrder)

        let query = core?.query ?? ""
        self.units = units
        // The words are what typing searches, so they are what says
        // which targets typing can reach: the click door's chips wait
        // for this and are spent here, once.
        if door == .click, !entryChipsSettled { labelEntry() }
        // The tree's uniqueness counts only where the tree is the only
        // sensor. With a capture in hand the accurate pass is the settled
        // world, and a tree pass — adopted a beat before the pixels land,
        // seven units where the page has fifty — commits nothing.
        world = .ax
        var rebuilt = SelectCore(
            elements: units.enumerated().map {
                SelectCore.Element(id: $0.offset, text: $0.element.run.text,
                                   frame: $0.element.frame)
            },
            alphabet: letters, autoAnchor: autoAnchorAllowed && frozen == nil)
        var seeded = SelectCore.Effect.none
        if !query.isEmpty { seeded = rebuilt.seed(query: query) }
        core = rebuilt
        if case .anchored = seeded, aimIfAnchored() { return }
        replayPendingKeys()
        render()
    }

    // MARK: - Geometry

    /// The rectangles a range of a unit occupies on screen: one per
    /// fragment slice, each asked of its own leaf — or, for an editable
    /// field whose geometry does not answer, interpolated inside its
    /// frame on the single-line assumption. Synchronous AX — call off the
    /// main thread for anything plural. The one tap-safe branch is
    /// `.ocr`: pure arithmetic over recognizer data, no AX, which
    /// `performClick` relies on for its synchronous owner check.
    private func boundsRects(unit: Unit, range: NSRange) -> [CGRect] {
        if case .ocr = unit.geometry {
            return unit.run.slices(of: range).flatMap { slice -> [CGRect] in
                unit.ocrLines[slice.leaf]?.rects(for: slice.localRange) ?? []
            }
        }
        if case .interpolated(let frame) = unit.geometry {
            let length = max(1, (unit.run.text as NSString).length)
            let charWidth = frame.width / CGFloat(length)
            return [CGRect(x: frame.minX + charWidth * CGFloat(range.location),
                           y: frame.minY,
                           width: max(Grid.close, charWidth * CGFloat(range.length)),
                           height: frame.height)]
        }
        if case .lines(let frame) = unit.geometry {
            // Whole rows: vertical placement is arithmetic on line count,
            // which holds; column placement would be a guess about padding
            // and font metrics, so it is not made.
            let text = unit.run.text as NSString
            var starts: [Int] = [0]
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length),
                                     options: [.byLines, .substringNotRequired]) {
                _, _, enclosingRange, _ in
                // The enclosing range carries the terminator, whatever it
                // is — one unit for \n, two for \r\n — so the next line
                // starts exactly where it ends. Adding 1 to the line range
                // instead drifted one unit per CRLF, shifting every row
                // below it.
                let next = enclosingRange.location + enclosingRange.length
                if next < text.length { starts.append(next) }
            }
            let lineCount = max(1, starts.count)
            let cell = frame.height / CGFloat(lineCount)
            func line(of offset: Int) -> Int {
                var index = 0
                for (i, start) in starts.enumerated() where start <= offset { index = i }
                return index
            }
            let first = line(of: range.location)
            let last = line(of: max(range.location, range.location + range.length - 1))
            return (first...last).map { row in
                CGRect(x: frame.minX, y: frame.minY + CGFloat(row) * cell,
                       width: frame.width, height: cell)
            }
        }
        return unit.run.slices(of: range).compactMap { fragment in
            guard let element = unit.leaves[fragment.leaf] else { return nil }
            var cfRange = CFRange(location: fragment.localRange.location,
                                  length: fragment.localRange.length)
            guard let parameter = AXValueCreate(.cfRange, &cfRange) else { return nil }
            var out: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(
                element, kAXBoundsForRangeParameterizedAttribute as CFString,
                parameter, &out) == .success,
                let raw = out, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
            var rect = CGRect.zero
            guard AXValueGetValue(raw as! AXValue, .cgRect, &rect),
                  rect.width > 0 else { return nil }
            return rect
        }
    }

    // MARK: - Drawing

    /// Geometry per keystroke, off the main thread: dozens of
    /// `AXBoundsForRange` calls against an app that might be slow — a
    /// keystroke must never wait on them, so stale renders are dropped by
    /// generation instead.
    private func render() {
        guard let core else { return }
        // The click door's empty-query state belongs to the entry chips —
        // a sensor pass landing must not wipe them with zero matches.
        if door == .click, core.query.isEmpty {
            renderEntry()
            return
        }
        boundsGeneration += 1
        let expected = boundsGeneration
        let matches = core.matches
        let labels = core.labels
        let anchor = core.anchor
        let snapshot = units
        // The query alone: a capital narrows the chips on the glass and
        // never belongs in the text, because it is not part of the search.
        // The anchored word rides ahead of it while the far end is chosen.
        showPill(text: core.query.isEmpty ? nil : core.query, anchored: anchoredWord(anchor, in: units))
        let typed = core.typedLabel

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            func rects(_ match: SelectCore.Match) -> [CGRect] {
                guard snapshot.indices.contains(match.element) else { return [] }
                return self?.boundsRects(unit: snapshot[match.element],
                                         range: match.range) ?? []
            }

            let chips: [SelectOverlay.Chip] = zip(labels, matches).compactMap {
                label, match in
                let frames = rects(match)
                guard !frames.isEmpty else { return nil }
                return SelectOverlay.Chip(label: label, frames: frames)
            }
            let anchorFrames = anchor.map(rects) ?? []

            DispatchQueue.main.async { [weak self] in
                guard let self, self.boundsGeneration == expected else { return }
                self.overlay.show(chips: chips, anchor: anchorFrames,
                                  over: self.windowFrame, typed: typed)
            }
        }
    }
}

// MARK: - The session's work

extension SelectController {
    /// What a visit's work holds of the controller: a weak reach to it, so
    /// work still winding down keeps nothing alive, and one way back in.
    fileprivate struct Visit {
        weak var controller: SelectController?

        /// `body` on the main thread, with the controller, if the visit
        /// whose work this is still stands there; nil if it does not.
        ///
        /// Every move of the session is made on the main thread, and leaving
        /// a visit cancels its work as the move is made. So work that comes
        /// back to the main thread after its session ended, or after a
        /// rescan opened the next, finds itself cancelled here and lands
        /// nothing: the machine has dropped it, and no answer carries a
        /// number to compare.
        ///
        /// One window is left, and it is Stoic's: a visit's work runs inside
        /// a wrapper task that passes the cancellation on, and a wrapper not
        /// yet scheduled when its visit ends passes it on only once it runs.
        /// Only the first hop of `read()` comes early enough to meet that;
        /// by any later one the wrapper has run. At worst a session that has
        /// just ended starts one reading of the window standing, which is
        /// cancelled at its next hop and lands nothing.
        @discardableResult
        func inVisit<T>(_ body: @escaping (SelectController) -> T) async -> T? {
            await MainActor.run {
                guard !Task.isCancelled, let controller else { return nil }
                return body(controller)
            }
        }

        /// Blocking work (a recognizer pass, an accessibility walk) on a
        /// global queue, waited for by the visit's work. The wait ends with
        /// nil the moment the visit does: the work finishes on its own and
        /// its answer is dropped, and the next visit's work, which starts
        /// only once this one has stopped, never waits behind it.
        func offMain<T>(_ work: @escaping () -> T) async -> T? {
            guard !Task.isCancelled else { return nil }
            let (answers, answer) = AsyncStream<T>.makeStream(bufferingPolicy: .bufferingNewest(1))
            DispatchQueue.global(qos: .userInitiated).async {
                answer.yield(work())
                answer.finish()
            }
            for await value in answers { return value }
            return nil
        }

        /// `reading`'s work: the screen read for the session that stands,
        /// and at the click door the tree's pressables and their chips.
        func read() async {
            let opened = await inVisit { controller -> (window: WindowModel.Window, door: Door)? in
                controller.readWindow.map { ($0, controller.door) }
            }
            guard let opened, let (window, door) = opened else { return }
            await withDiscardingTaskGroup { group in
                if door == .click {
                    group.addTask { await pressables(window) }
                    group.addTask { await chipsWithoutWords() }
                }
                group.addTask { await sense(window) }
            }
        }

        /// The pixels and the tree, side by side; or what a scenario reads
        /// in their place.
        private func sense(_ window: WindowModel.Window) async {
            guard let seam = await inVisit({ $0.sensing }) else { return }
            if let seam {
                guard let found = await seam(window) else { return }
                await inVisit { $0.adopt(found) }
                return
            }
            guard let capture = await inVisit({ $0.capture(window) }) else { return }
            await withDiscardingTaskGroup { group in
                if let image = capture.image {
                    group.addTask { await recognize(image, capture) }
                }
                group.addTask { await harvest(window) }
            }
        }

        /// The frozen frame, recognized fast and then accurately; each pass
        /// lands as it comes.
        private func recognize(_ image: CGImage, _ capture: Capture) async {
            let began = ContinuousClock.now
            for level in [OCRSense.Level.fast, .accurate] {
                guard let lines = await offMain({
                    OCRSense.recognize(image: image, windowFrame: capture.display, level: level)
                }) else { return }
                let elapsed = Int(began.secondsElapsed * 1000)
                await inVisit { $0.landOCR(lines, windows: capture.windows, level: level, ms: elapsed) }
            }
        }

        /// The walk, again every beat while the tree is still growing
        /// (`SelectController.walk`).
        private func harvest(_ window: WindowModel.Window) async {
            var window = window
            for attempt in 1...SelectController.harvestPasses {
                let reading = window
                guard let pass = await offMain({ SelectController.walk(reading) }),
                      await inVisit({ $0.landHarvest(pass, attempt: attempt) }) == true else { return }
                do { try await Ambient.sleep(for: .milliseconds(350)) } catch { return }
                let next = await inVisit { controller -> WindowModel.Window? in
                    guard let focused = controller.model.focusedWindow, focused.isAlive else { return nil }
                    return focused
                }
                guard let next, let next else { return }
                window = next
            }
        }

        /// The click door's harvest of the tree, which answers twice: the
        /// chips, then the owners its walk found past them.
        private func pressables(_ window: WindowModel.Window) async {
            let (answers, answer) = AsyncStream<[HintTargets.Target]>.makeStream(bufferingPolicy: .bufferingNewest(2))
            let asked: Bool? = await inVisit { controller in
                controller.harvesting(window, HintLabels.capacity(alphabet: controller.letters)) { answer.yield($0) }
                return true
            }
            guard asked != nil else { return }
            for await found in answers {
                await inVisit { $0.landPressables(found) }
            }
        }

        /// The words decide the chips, and a window may have none to read —
        /// an image, a canvas, a tree that never answers. The chips are not
        /// held hostage to a world that is not coming.
        private func chipsWithoutWords() async {
            do { try await Ambient.sleep(for: .milliseconds(400)) } catch { return }
            await inVisit { controller in
                guard controller.door == .click, !controller.entryChipsSettled else { return }
                controller.labelEntry(force: true)
            }
        }

        /// `rescanning`'s work: the beat, then the next session.
        func rescan(_ sender: StateMachine<SelectSession.State, SelectSession.Event>.Sender) async {
            do { try await Ambient.sleep(for: SelectController.rescanAfter) } catch { return }
            await inVisit { controller in
                sender.send(controller.rescanned() ?? .nothingToRead)
            }
        }

        /// `relooking`'s work: the field settles, then the marks are read again.
        func relook(_ sender: StateMachine<SelectSession.State, SelectSession.Event>.Sender) async {
            do { try await Ambient.sleep(for: SelectController.relookAfter) } catch { return }
            await inVisit { controller in
                controller.relabelEditor()
                sender.send(.looked)
            }
        }
    }

    /// The click door's harvest answered: the targets a typed pick can land
    /// on, and the chips if they are not spent yet.
    fileprivate func landPressables(_ found: [HintTargets.Target]) {
        guard door == .click else { return }
        entryTargets = found
        entryHarvest = found
        // The walk's second answer brings owners for a typed pick,
        // never chips: once spent, the chips stand, whatever words
        // have landed since. Relabeling here shifted every label
        // after one that a new word made reachable, so a capital
        // read off the glass fired a different target.
        guard !entryChipsSettled else { return }
        labelEntry()
    }
}
