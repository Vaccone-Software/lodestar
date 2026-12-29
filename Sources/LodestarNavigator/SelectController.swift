import AppKit
import LodestarClipboard
import LodestarCore
import LodestarEditor
import LodestarEngine
import LodestarLanguage
import LodestarRecords
import LodestarShell
import LodestarWindows
import Stoic

package final class SelectController {
    private struct Unit {
        enum Geometry {
            case ax
            case interpolated(CGRect)
            case lines(CGRect)
            case ocr
        }

        let run: SelectRuns.Run
        let leaves: [Int: AXUIElement]
        let ocrLines: [Int: OCRSense.Line]
        let editable: AXUIElement?
        let geometry: Geometry
        let frame: CGRect
    }

    private static func readingOrder(_ a: Unit, _ b: Unit) -> Bool {
        let dy = a.frame.minY - b.frame.minY
        if abs(dy) > SelectRuns.lineTolerance {
            return dy < 0
        }
        return a.frame.minX < b.frame.minX
    }

    private let model: WindowModel
    private let overlay = SelectOverlay()

    var letters = HintLabels.homeRow
    package var flash: (String) -> Void = { _ in }
    package var observations: ObservationStore?

    private var core: SelectCore?
    private var units: [Unit] = []
    private var entryHarvest: [HintTargets.Target]?
    private var entryChipsSettled = false
    private let session = StateMachine<SelectSession.State, SelectSession.Event>(
        initial: .closed, label: "lodestar.select",
    ) { SelectSession.transition(from: $0, on: $1) }
    private var readWindow: WindowModel.Window?
    private var boundsGeneration = 0
    private var lastPassLeaves = -1
    private var ocrAdopted = false
    enum World: String {
        case none
        case ax
        case ocrFast = "ocr-fast"
        case ocr
    }

    private(set) var world = World.none
    private var screenAccessPrompted = false
    private var owesScreenNote = false
    var mayReadScreen: () -> Bool = { CGPreflightScreenCaptureAccess() }
    var requestScreen: (() -> Void)? = TestRun.active ? nil : {
        DispatchQueue.global(qos: .utility).async { CGRequestScreenCaptureAccess() }
    }

    private var focusedPid: pid_t = 0
    private var grounding = OCRSense.Grounding([])
    private var modeEnteredAt: ContinuousClock.Instant?
    private var typedInMode = 0
    private var searchWasTyped = false
    private var committedOutcome: String?
    private var pointerOnWindow: Bool?
    private var frozen: CGImage?
    private var focusedFrame = CGRect.zero
    private var groundingNote = ""
    private var copyGeneration = 0 {
        didSet { appCopyWatch?.cancel() }
    }

    private var appCopyWatch: Task<Void, Never>?
    static let appCopyLooks = Schedule.fixed(.milliseconds(50)).attempts(9)
    var copyOnComplete = true
    var commitOnUnique = false
    private struct Tail {
        var rest: SelectCore.Continuation?
        var fedAt: AnyClock.Instant
    }

    private var pickedEarly: Tail?
    static let tailPatience: Duration = .milliseconds(1500)

    private func startTail(_ rest: SelectCore.Continuation?) {
        pickedEarly = Tail(rest: rest, fedAt: Ambient.current.clock.now)
    }

    enum Door { case anchor, click, aim, editor }

    package weak var editor: EditorLens?
    private var editorMarks: [EditorController.Mark] = []
    private(set) var door: Door = .anchor
    var pill: ModePill?
    var shownChips: [SelectOverlay.Chip] {
        overlay.shownChips
    }

    var aim: ((CGPoint, String?) -> Void)?
    var onAimLanded: (() -> Void)?
    private var aimMark: CGRect?

    func clearAimMark() {
        guard aimMark != nil else { return }
        aimMark = nil
        if ghost == nil {
            overlay.hide()
        }
    }

    private var autoAnchorAllowed: Bool {
        commitOnUnique && door != .click
    }

    private(set) var searching = false {
        didSet {
            if searching, !oldValue {
                askForScreen()
            }
        }
    }

    private var bestMatch: Int?
    private var heldReturn: HeldReturn?
    private struct HeldReturn {
        let generation: Int?
        let shift: Bool
        let press: ClickPress
    }

    private(set) var lettersDrawnAt: AnyClock.Instant?
    private var lettersBeforeRescan: [String: CGRect] = [:]
    static let lettersLand: Duration = .milliseconds(150)
    private(set) var entryTargets: [HintTargets.Target] = []
    private(set) var entryLabeled: [HintTargets.Target] = []
    private(set) var entryLabels: [String] = []
    var harvesting: (WindowModel.Window, Int, @escaping ([HintTargets.Target]) -> Void) -> Void = {
        HintTargets.harvest(window: $0, capacity: $1, completion: $2)
    }

    private var entryTyped = ""
    private var entryChipsAtEntry = 0
    private var firstKeyAt: ContinuousClock.Instant?
    private var pendingKeys: [(key: String, shift: Bool)] = []
    private var lastMatchCount = 0
    private var windowFrame: CGRect = .zero
    private var appName = ""

    private var ghost: Ghost?
    private struct Ghost {
        var text: String
        var rects: [CGRect]
        var copy: Int?
    }

    private var ghostClickMonitor: Any?

    private static let textRoles: Set<String> = [
        "AXTextArea", "AXTextField", "AXStaticText", "AXWebArea",
        "AXComboBox", "AXSearchField",
    ]
    private static let skipRoles: Set<String> = [
        "AXMenuBar", "AXToolbar", "AXScrollBar",
    ]

    package init(model: WindowModel) {
        self.model = model
        let visit = Visit(controller: self)
        session.whileIn(.reading, label: "read") { _ in await visit.read() }
        session.whileIn(.rescanning, label: "rescan") { sender in await visit.rescan(sender) }
        session.whileIn(.relooking, label: "relook") { sender in await visit.relook(sender) }
    }

    private func move(_ event: SelectSession.Event) {
        assert(Thread.isMainThread, "select's session moves on the main thread")
        session.send(event)
    }

    var sensing: (@MainActor (WindowModel.Window) async -> [Found]?)?
    var rereading: (([CGRect], @escaping @Sendable ([String]) -> Void) -> Void)?

    struct Opening {
        fileprivate let door: Door
        fileprivate let window: WindowModel.Window?
        fileprivate let canvas: CGRect?
        fileprivate let editor: EditorLens?
        fileprivate let marks: [EditorController.Mark]
    }

    func opening(door: Door = .anchor, editor lens: EditorLens? = nil) -> Opening? {
        if door == .editor {
            guard let editor = lens ?? editor else { return nil }
            let marks = editor.lensMarks
            guard !marks.isEmpty else { return nil }
            if let canvas = editor.lensCanvas {
                return Opening(door: door, window: nil, canvas: canvas,
                               editor: editor, marks: marks)
            }
            guard let window = model.focusedWindowNow() else { return nil }
            return Opening(door: door, window: window, canvas: nil,
                           editor: editor, marks: marks)
        }
        guard let window = model.focusedWindowNow() else { return nil }
        return Opening(door: door, window: window, canvas: nil, editor: nil, marks: [])
    }

    func enter(door: Door = .anchor) -> Bool {
        guard let opening = opening(door: door) else { return false }
        start(opening)
        return true
    }

    func start(_ opening: Opening) {
        guard let event = open(opening) else { return }
        move(event)
    }

    private func open(_ opening: Opening) -> SelectSession.Event? {
        let door = opening.door
        aimMark = nil
        if door == .editor {
            editor = opening.editor
            if let canvas = opening.canvas {
                begin(door: door, frame: canvas, appName: "Lodestar", pid: getpid())
            } else if let window = opening.window {
                begin(door: door, frame: window.frame, appName: window.appName, pid: window.pid)
            }
            labelEditor(opening.marks)
            return .letter
        }
        guard let window = opening.window else { return nil }
        begin(door: door, frame: window.frame, appName: window.appName, pid: window.pid)
        readWindow = window
        return .read
    }

    private func capture(_ window: WindowModel.Window) -> Capture {
        AXWarmer.warmAside(window.pid)
        let display = Displays.display(containing: window.frame)?.bounds ?? window.frame
        var captured: CGImage?
        var stack: [CGRect] = []
        if mayReadScreen() {
            captured = WindowCapture.image(display, .optionOnScreenOnly,
                                           kCGNullWindowID, [.bestResolution])
            stack = Self.windowStack()
        } else if door != .click {
            askForScreen()
        }
        if captured != nil {
            windowFrame = display
        }
        frozen = door == .anchor ? captured : nil
        overlay.showScanning(over: windowFrame)
        showPill(text: nil)
        return Capture(image: captured, display: display, windows: stack)
    }

    private func askForScreen() {
        guard let requestScreen, !screenAccessPrompted, !mayReadScreen() else { return }
        screenAccessPrompted = true
        requestScreen()
        owesScreenNote = true
    }

    fileprivate struct Capture {
        let image: CGImage?
        let display: CGRect
        let windows: [CGRect]
    }

    func exit() {
        close()
        move(.close)
        if ghost == nil, aimMark == nil {
            overlay.hide()
        }
        pill?.hide()
        if owesScreenNote {
            owesScreenNote = false
            flash("⚠ Lodestar reads only some windows\nAllow Screen Recording in Privacy & Security to read every window")
        }
    }

    private func close() {
        if let modeEnteredAt, door != .aim, door != .editor {
            observations?.selected(
                app: appName, action: committedOutcome == nil ? "abandoned" : "completed",
                source: ocrAdopted ? "ocr" : "ax", outcome: committedOutcome,
                typed: typedInMode, seconds: modeEnteredAt.secondsElapsed,
                matches: lastMatchCount,
                firstKey: firstKeyAt.map { modeEnteredAt.duration(to: $0).inSeconds },
                entryChips: door == .click ? entryChipsAtEntry : nil,
                pointerOn: pointerOnWindow,
            )
        }
        clearSession()
    }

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
        searching = false
        bestMatch = nil
        heldReturn = nil
        lettersDrawnAt = nil
        lettersBeforeRescan = [:]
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
        case .anchor: "select"
        case .click: "hints"
        case .aim: "aim"
        case .editor: "editor"
        }
    }

    private func showPill(text: String?, anchored: String? = nil, offer: ModePill.Offer? = nil) {
        let mode: ModePill.Mode = switch door {
        case .anchor: .select
        case .click: .click
        case .aim: .scroll
        case .editor: .editor
        }
        pill?.show(ModePill.State(mode: mode, app: appName,
                                  icon: NSRunningApplication(processIdentifier: focusedPid)?.icon,
                                  listening: door != .click || searching, text: text, anchored: anchored,
                                  offer: offer))
    }

    private func anchoredWord(_ anchor: SelectCore.Match?, in units: [Unit]) -> String? {
        guard let anchor, units.indices.contains(anchor.element) else { return nil }
        let text = units[anchor.element].run.text as NSString
        guard NSMaxRange(anchor.range) <= text.length else { return nil }
        let word = text.substring(with: anchor.range).trimmingCharacters(in: .whitespacesAndNewlines)
        return word.isEmpty ? nil : String(word.prefix(24))
    }

    private func replayPendingKeys() {
        guard !pendingKeys.isEmpty else { return }
        let queued = pendingKeys
        pendingKeys = []
        guard core != nil else { return }
        for entry in queued {
            if case .updated = core!.key(entry.key, shift: entry.shift, allowAutoAnchor: false) {
                typedInMode += 1
            }
        }
        lastMatchCount = core!.totalMatches
    }

    func paste(_ text: String) {
        let query = Clipboard.pastedQuery(text)
        guard !query.isEmpty else { return }
        heldReturn = nil
        if firstKeyAt == nil {
            firstKeyAt = ContinuousClock.now
        }
        if door == .click {
            entryTyped = ""
            searching = true
            searchWasTyped = true
        }
        guard core != nil else {
            for character in query where pendingKeys.count < 32 {
                let key = character == " " ? "space" : String(character).lowercased()
                if SelectCore.isSearchKey(key) {
                    pendingKeys.append((key: key, shift: false))
                }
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
            if aimIfAnchored() {
                return
            }
        }
        render()
    }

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
            if settling {
                holdDelete(); return
            }
            if !entryTyped.isEmpty {
                entryTyped.removeLast()
                renderEditor()
            }
            return
        }
        if door == .click, !searching {
            _ = entryTyped.popLast()
            renderEntry()
            return
        }
        if door == .click, core?.query.isEmpty != false, pendingKeys.isEmpty {
            leaveSearch()
            return
        }
        heldReturn = nil
        guard core != nil else {
            _ = pendingKeys.popLast()
            return
        }
        _ = core?.backspace()
        render()
    }

    func key(_ key: String, shift: Bool, option: Bool = false) -> SelectStep {
        if firstKeyAt == nil {
            firstKeyAt = ContinuousClock.now
        }
        if door == .click, !searching {
            return letterKey(key, shift: shift)
        }
        if door == .editor {
            if settling {
                return hold(key, shift: shift, option: option)
            }
            if editorMarks.isEmpty {
                handingBack = true
                return .pending
            }
            if key == "return", !shift, !option {
                return editorFixAll()
            }
            guard key.count == 1, key.first?.isLetter == true else { return .pending }
            return editorPick(letter: key, answer: option ? .learn : shift ? .ignore : .fix)
        }
        if key == "return" {
            return takeBest(shift: shift)
        }
        heldReturn = nil
        searchWasTyped = true
        let letter = key.count == 1 && key.first?.isLetter == true
        guard core != nil else {
            if !option, pendingKeys.count < 32, SelectCore.isSearchKey(key) {
                pendingKeys.append((key: key, shift: shift && !letter))
                if door == .click {
                    renderSearch()
                }
            }
            return .pending
        }
        let labelUnderway = !core!.typedLabel.isEmpty
        let queryBefore = (core!.query as NSString).length
        let picks = letter && option
        let typed = !picks && !labelUnderway
        let effect = core!.key(key, shift: letter ? option : shift)
        if typed {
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
        case let .selected(pieces):
            if typed {
                startTail(core?.lastAutoContinuation)
            }
            commit(pieces: pieces)
            return .done
        case .anchored:
            if door == .click, let anchor = core!.anchor {
                performClick(on: anchor)
                return .done
            }
            if door == .aim, let anchor = core!.anchor {
                if typed {
                    startTail(core?.anchorContinuation)
                }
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

    private func begin(door: Door, frame: CGRect, appName: String, pid: pid_t) {
        clearSession()
        self.door = door
        dissolveGhost()
        windowFrame = frame
        focusedFrame = frame
        self.appName = appName
        let mouse = NSEvent.mouseLocation
        let primaryHeight = Screens.primaryHeight
        let read = Displays.display(containing: frame)?.bounds ?? frame
        pointerOnWindow = read.contains(CGPoint(x: mouse.x, y: primaryHeight - mouse.y))
        copyGeneration += 1
        focusedPid = pid
        modeEnteredAt = ContinuousClock.now
        observations?.verbUsed(Self.verbName(for: door))
    }

    private var answered: [EditorIssue] = []

    var rescansSettled: Bool {
        session.state != .relooking
    }

    private func labelEditor(_ marks: [EditorController.Mark]) {
        editorMarks = marks
        shiftedFrom = [:]
        entryTyped = ""
        entryLabels = HintLabels.labels(count: marks.count, alphabet: letters)
        renderEditor()
    }

    private func renderEditor() {
        let chips: [SelectOverlay.Chip] = zip(entryLabels, editorMarks).compactMap { label, mark in
            guard entryTyped.isEmpty || label.hasPrefix(entryTyped) else { return nil }
            return SelectOverlay.Chip(label: label, frames: [mark.rect], style: .tag(mark.issue.shown))
        }
        showPill(text: nil, offer: Self.fixAllOffer(count: editorMarks.count))
        overlay.show(chips: chips, anchor: [], over: windowFrame, typed: entryTyped)
    }

    private func relabelEditor() {
        guard door == .editor, let editor else { return }
        let moved = Dictionary(editorMarks.map { (shiftedFrom[$0.issue] ?? $0.issue, $0) },
                               uniquingKeysWith: { first, _ in first })
        let marks = editor.lensMarks.filter { !answered.contains($0.issue) }.map { moved[$0.issue] ?? $0 }
        if marks.isEmpty {
            editorMarks = []
            overlay.hide()
            return
        }
        let kept = shiftedFrom.filter { shifted, _ in marks.contains { $0.issue == shifted } }
        labelEditor(marks)
        shiftedFrom = kept
    }

    static let relookAfter: Duration = .milliseconds(350)

    private var shiftedFrom: [EditorIssue: EditorIssue] = [:]

    var holdsFix: (pid_t) -> Bool = { pid in
        EditorAX.fixesByTyping(bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, pid: pid)
    }

    private final class Hold {
        let pid: pid_t
        var keys: [HeldKey] = []
        var landed = false
        var ended = false
        var closes = false
        init(pid: pid_t) {
            self.pid = pid
        }
    }

    private var live: Hold?
    private var settling: Bool {
        live != nil
    }

    static let settleLimit: TimeInterval = 1.5
    static let heldCapacity = 32

    enum HeldKey: Equatable {
        case text(String)
        case delete
        case enter

        var length: Int {
            if case let .text(characters) = self {
                return characters.count
            }
            return 1
        }
    }

    var onLensDone: (() -> Void)?

    var keyFlags: CGEventFlags = []

    var replay: (pid_t, [HeldKey], Bool, @escaping () -> Void) -> Void = { pid, keys, paced, done in
        func put() {
            var text = ""
            func flush() {
                if !text.isEmpty {
                    AXFieldSource.type(text, to: pid, pace: paced ? 15000 : 0)
                }
                text = ""
            }
            for key in keys {
                switch key {
                case let .text(characters): text += characters
                case .delete: flush(); AXFieldSource.strike(51, to: pid, pace: paced ? 15000 : 0)
                case .enter: flush(); AXFieldSource.strike(36, to: pid, pace: paced ? 15000 : 0)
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

    private func holdKeys() -> () -> Void {
        let hold = Hold(pid: focusedPid)
        live = hold
        let lift = { [weak self] in
            guard let self, !hold.landed, !hold.ended else { return }
            hold.landed = true
            drain(hold)
        }
        onMain(after: .seconds(Self.settleLimit)) { lift() }
        return lift
    }

    private func drain(_ hold: Hold) {
        let keys = hold.keys
        hold.keys = []
        guard !keys.isEmpty else {
            hold.ended = true
            guard live === hold else { return }
            live = nil
            if hold.closes, editorMarks.isEmpty {
                onLensDone?()
            }
            return
        }
        replay(hold.pid, keys, true) { [weak self] in
            guard let self, !hold.ended else { return }
            drain(hold)
        }
    }

    private func keep(_ key: HeldKey) -> Bool {
        guard let hold = live, hold.keys.count < Self.heldCapacity else { return false }
        if case let .text(more) = key, case let .text(before)? = hold.keys.last {
            hold.keys[hold.keys.count - 1] = .text(before + more)
        } else {
            hold.keys.append(key)
        }
        return true
    }

    private var heldCount: Int {
        live?.keys.reduce(0) { $0 + $1.length } ?? 0
    }

    private var keyIsPlain: Bool {
        !keyFlags.contains(.maskCommand) && !keyFlags.contains(.maskControl) && !keyFlags.contains(.maskAlternate)
    }

    private func hold(_ key: String, shift: Bool, option: Bool) -> SelectStep {
        if keyIsPlain, !option, heldCount < Self.heldCapacity {
            if key == "return" {
                _ = keep(.enter); return .pending
            }
            if let character = Keys.character(for: key, shift: shift) {
                _ = keep(.text(character)); return .pending
            }
        }
        endHold()
        handingBack = true
        return .pending
    }

    private func holdDelete() {
        if keyIsPlain, heldCount < Self.heldCapacity {
            _ = keep(.delete)
            return
        }
        let pid = live?.pid ?? focusedPid
        endHold()
        AXFieldSource.strike(51, to: pid, pace: 0, flags: keyFlags)
    }

    private func endHold() {
        guard let hold = live else { return }
        let keys = hold.keys
        hold.keys = []
        hold.ended = true
        live = nil
        guard !keys.isEmpty else { return }
        replay(hold.pid, keys, false) {}
    }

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

    private func closeWhenLanded() -> SelectStep {
        guard let hold = live else {
            firedTextInput = true
            return .done
        }
        hold.closes = true
        showPill(text: nil, offer: nil)
        return .pending
    }

    private var handingBack = false

    private func editorPick(letter: String, answer: EditorAnswer) -> SelectStep {
        let candidate = entryTyped + letter.lowercased()
        switch HintLabels.match(typed: candidate, labels: entryLabels) {
        case let .exact(index):
            let mark = editorMarks[index]
            answered.append(shiftedFrom[mark.issue] ?? mark.issue)
            entryTyped = ""
            editorMarks.remove(at: index)
            entryLabels = HintLabels.labels(count: editorMarks.count, alphabet: letters)
            let last = editorMarks.isEmpty
            let holds = last && answer == .fix && holdsFix(focusedPid)
            switch answer {
            case .fix:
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
            firedTextInput = last
            if last {
                overlay.hide()
            } else {
                renderEditor()
            }
            return .done
        case .partial:
            entryTyped = candidate
            renderEditor()
            return .pending
        case .none:
            entryTyped = ""
            renderEditor()
            return .pending
        }
    }

    func clickKey(_ letter: String, shift: Bool, control: Bool, option: Bool = false) -> HintStep {
        let command = keyFlags.contains(.maskCommand)
        if door == .click, command, !commandClicks(letter, option: option) {
            return .handBack
        }
        pressAtPick = ClickPress(control: control, command: command)
        firedTextInput = false
        defer { pressAtPick = .plain }
        let step = key(letter, shift: shift, option: option)
        if handingBack {
            handingBack = false
            return .handBack
        }
        switch step {
        case .done:
            if firedTextInput {
                return .firedFocus
            }
            return door == .editor || shift ? .firedStaying : .fired
        case .pending: return .pending
        }
    }

    private var pressAtPick = ClickPress.plain
    private var firedTextInput = false

    private func commandClicks(_ key: String, option: Bool) -> Bool {
        let letter = key.count == 1 && key.first?.isLetter == true
        if searching {
            return key == "return" || (letter && option)
        }
        return letter && !entryLabels.isEmpty
            && HintLabels.match(typed: entryTyped + key, labels: entryLabels) != .none
    }

    private func letterKey(_ key: String, shift: Bool) -> SelectStep {
        if key == "/", !shift {
            entryTyped = ""
            searching = true
            searchWasTyped = false
            renderSearch()
            return .pending
        }
        guard key.count == 1, key.first?.isLetter == true, lettersHaveLanded else { return .pending }
        return entryPick(letter: key)
    }

    private var lettersHaveLanded: Bool {
        guard !entryLabeled.isEmpty else { return false }
        return lettersDrawnAt.map { Ambient.current.clock.now >= $0.advanced(by: Self.lettersLand) } ?? true
    }

    var queryForTesting: String? {
        core?.query
    }

    private func leaveSearch() {
        searching = false
        pendingKeys = []
        bestMatch = nil
        boundsGeneration += 1
        _ = core?.seed(query: "")
        if searchWasTyped {
            lettersDrawnAt = Ambient.current.clock.now
        }
        renderEntry()
    }

    private func takeBest(shift: Bool) -> SelectStep {
        guard let core else {
            if !pendingKeys.isEmpty {
                heldReturn = HeldReturn(generation: nil, shift: shift, press: pressAtPick)
            }
            return .pending
        }
        guard !core.query.isEmpty else { return .pending }
        guard let bestMatch else {
            heldReturn = HeldReturn(generation: boundsGeneration, shift: shift, press: pressAtPick)
            return .pending
        }
        heldReturn = nil
        switch self.core?.take(bestMatch) {
        case let .selected(pieces)?:
            commit(pieces: pieces)
            return .done
        case .anchored?:
            guard let anchor = self.core?.anchor else { return .pending }
            switch door {
            case .click:
                performClick(on: anchor)
                return .done
            case .aim:
                performAim(on: anchor)
                return .done
            case .anchor, .editor:
                render()
                return .pending
            }
        default:
            return .pending
        }
    }

    private func settleHeldReturn(at generation: Int) {
        guard let held = heldReturn else { return }
        if held.generation == nil, bestMatch == nil {
            return
        }
        heldReturn = nil
        guard held.generation.map({ $0 == generation }) ?? true, bestMatch != nil else { return }
        pressAtPick = held.press
        firedTextInput = false
        defer { pressAtPick = .plain }
        guard takeBest(shift: held.shift) == .done else { return }
        switch door {
        case .click where held.shift && !firedTextInput: rescanClick()
        case .aim: onAimLanded?()
        case .click, .anchor, .editor: onLensDone?()
        }
    }

    private func renderSearch() {
        showPill(text: pendingKeys.map { Keys.character(for: $0.key, shift: $0.shift) ?? $0.key }.joined())
        overlay.show(chips: [], anchor: [], over: windowFrame)
    }

    private func entryPick(letter: String) -> SelectStep {
        let candidate = entryTyped + letter.lowercased()
        switch HintLabels.match(typed: candidate, labels: entryLabels) {
        case let .exact(index):
            let target = entryLabeled[index]
            let press = pressAtPick
            firedTextInput = target.isTextInput && press != .right
            entryTyped = ""
            committedOutcome = "entry"
            Log.info("select", ["outcome": "entry-fired", "press": press.rawValue])
            let window = focusedFrame
            OffTap.run { HintTargets.fire(target, within: window, press: press) }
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

    private func labelEntry(force: Bool = false) {
        guard door == .click, let found = entryHarvest, HintLabels.spendChipsNow(harvested: found.count, alphabet: letters.count,
                                                                                 words: units.count, forced: force) else { return }
        let words = units.map(\.frame)
        var wordless = 0
        let unreachable = found.map { target -> Bool in
            if target.viaAction || target.isTextInput {
                return true
            }
            if HintLabels.paintsWord(target: target.frame, words: words) {
                return false
            }
            wordless += 1
            return true
        }
        let chipped = HintLabels.chipped(unreachable: unreachable, alphabet: letters)
        let labels = HintLabels.labels(count: chipped.count, alphabet: letters)
        let sameChips = labels == entryLabels
            && chipped.map { found[$0].frame } == entryLabeled.map(\.frame)
        entryLabeled = chipped.map { found[$0] }
        entryLabels = labels
        entryChipsSettled = true
        Log.info("hints", ["harvested": found.count, "chips": chipped.count,
                           "byAction": found.filter(\.viaAction).count,
                           "wordless": wordless, "words": units.count,
                           "alphabet": letters.count])
        if firstKeyAt == nil {
            entryChipsAtEntry = chipped.count
        }
        let drawn = Dictionary(zip(labels, entryLabeled.map(\.frame)), uniquingKeysWith: { first, _ in first })
        lettersDrawnAt = drawn == lettersBeforeRescan ? nil : Ambient.current.clock.now
        if !sameChips {
            renderEntry()
        }
    }

    func landPressables(_ found: [HintTargets.Target]) {
        guard door == .click else { return }
        entryTargets = found
        entryHarvest = found
        guard !entryChipsSettled else { return }
        labelEntry()
    }

    private func renderEntry() {
        guard door == .click, !searching else { return }
        let chips: [SelectOverlay.Chip] = zip(entryLabels, entryLabeled).compactMap {
            label, target in
            guard entryTyped.isEmpty || label.hasPrefix(entryTyped) else { return nil }
            return SelectOverlay.Chip(label: label, frames: [target.frame],
                                      style: .target)
        }
        showPill(text: nil)
        overlay.show(chips: chips, anchor: [], over: windowFrame, typed: entryTyped)
    }

    private func performClick(on match: SelectCore.Match) {
        guard units.indices.contains(match.element) else { return }
        let unit = units[match.element]
        let range = match.range
        let owners = entryTargets
        let press = pressAtPick
        committedOutcome = "clicked"
        var resolvedPoint: CGPoint?
        if case .ocr = unit.geometry,
           let rect = boundsRects(unit: unit, range: range).first
        {
            let point = CGPoint(x: rect.midX, y: rect.midY)
            resolvedPoint = point
            let owner = HintTargets.owner(of: point, among: owners)
            firedTextInput = (owner?.isTextInput ?? false) && press != .right
        }
        Log.info("select", ["outcome": "clicked", "chars": range.length,
                            "press": press.rawValue])
        OffTap.run { [weak self] in
            guard let self else { return }
            let point: CGPoint
            if let resolvedPoint {
                point = resolvedPoint
            } else if let rect = boundsRects(unit: unit, range: range).first {
                point = CGPoint(x: rect.midX, y: rect.midY)
            } else {
                return
            }
            Pointer.post(press.steps(at: point))
            Log.info("hint", ["action": press.rawValue,
                              "text": HintTargets.owner(of: point, among: owners)?.isTextInput ?? false])
        }
    }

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
                self.aimMark = rect
                self.overlay.hold(spans: [rect], over: frame)
            }
        }
        if case .ocr = unit.geometry,
           let rect = boundsRects(unit: unit, range: range).first
        {
            land(rect)
            return
        }
        OffTap.run { [weak self] in
            guard let self, let rect = boundsRects(unit: unit, range: range).first else { return }
            land(rect)
        }
    }

    func rescanClick() {
        move(.fired)
    }

    static let rescanAfter: Duration = .milliseconds(500)

    private func rescanned() -> SelectSession.Event? {
        guard let opening = opening(door: .click) else { return nil }
        let standing = Dictionary(zip(entryLabels, entryLabeled.map(\.frame)), uniquingKeysWith: { first, _ in first })
        close()
        let event = open(opening)
        lettersBeforeRescan = standing
        return event
    }

    var holdsKeys: Bool {
        ghost != nil || pickedEarly != nil
    }

    private func finishesEarlyPick(key: String, held: Bool, flags: CGEventFlags) -> Bool {
        guard let tail = pickedEarly else { return false }
        let now = Ambient.current.clock.now
        pickedEarly = nil
        guard now < tail.fedAt.advanced(by: Self.tailPatience), !held,
              !flags.contains(.maskCommand), !flags.contains(.maskControl) else { return false }
        let option = flags.contains(.maskAlternate)
        let letter = key.count == 1 && key.first?.isLetter == true
        var rest = tail.rest
        if key == "return" || (option && letter && rest?.consumePlannedPick() == true) {
            Log.info("select", ["auto": "planned-pick", "swallowed": true])
            return true
        }
        guard !option, letter || !flags.contains(.maskShift),
              let character = SelectCore.searchCharacter(for: key), rest?.consume(character) == true else { return false }
        pickedEarly = Tail(rest: rest?.exhausted == true ? nil : rest, fedAt: now)
        return true
    }

    func ghostHandleKey(key: String, held: Bool, flags: CGEventFlags) -> Bool {
        if finishesEarlyPick(key: key, held: held, flags: flags) {
            return true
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
        if let note {
            flash(note)
        }
        guard ghostClickMonitor == nil else { return }
        ghostClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
        ) { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != SystemEvents.ownMark else { return }
            DispatchQueue.main.async { self?.dissolveGhost() }
        }
    }

    private func dissolveGhost() {
        pickedEarly = nil
        if let monitor = ghostClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        ghostClickMonitor = nil
        guard ghost != nil else { return }
        ghost = nil
        overlay.hide()
    }

    private func gather(_ pieces: [SelectCore.Match]) -> (text: String, rects: [CGRect]) {
        var parts: [String] = []
        var rects: [CGRect] = []
        var bare: [CGRect] = []
        var confirmed = 0, repaired = 0, declined = 0, axRead = 0
        for piece in pieces {
            guard units.indices.contains(piece.element) else { continue }
            let unit = units[piece.element]
            var text = (unit.run.text as NSString).substring(with: piece.range)
            if case .ocr = unit.geometry {
                if let truth = grounding.repair(text) {
                    if truth == text {
                        confirmed += 1
                    } else {
                        repaired += 1
                    }
                    text = truth
                } else {
                    declined += 1
                }
            } else {
                axRead += 1
            }
            parts.append(text)
            if let drawn = SelectCore.highlightRange(piece.range, in: unit.run.text) {
                rects.append(contentsOf: boundsRects(unit: unit, range: drawn))
            } else {
                bare.append(contentsOf: boundsRects(unit: unit, range: piece.range))
            }
        }
        groundingNote = "confirmed=\(confirmed) repaired=\(repaired) declined=\(declined) ax=\(axRead)"
        return (parts.joined(separator: "\n"), rects.isEmpty ? bare : rects)
    }

    private func commit(pieces: [SelectCore.Match]) {
        guard pieces.count == 1, let only = pieces.first,
              units.indices.contains(only.element)
        else {
            return commitAcross(pieces)
        }
        let unit = units[only.element]
        if let editable = unit.editable {
            AX.set(editable, kAXFocusedAttribute, to: true)
            let range = SelectCore.trimmedRange(only.range, in: unit.run.text)
            var cfRange = CFRange(location: range.location, length: range.length)
            if let value = AXValueCreate(.cfRange, &cfRange) {
                let error = AXUIElementSetAttributeValue(
                    editable, kAXSelectedTextRangeAttribute as CFString, value,
                )
                if error != .success {
                    flash("✕ The app refused the selection")
                }
            }
            Log.info("select", ["outcome": "selected", "chars": only.range.length])
            committedOutcome = "native"
            if copyOnComplete {
                serve(gather(pieces).text)
            }
            return
        }
        let span = gather(pieces)
        if case .ocr = unit.geometry, commitToFocusedEditable(SelectCore.trimmedForCopy(span.text), at: span.rects) {
            Log.info("select", ["outcome": "grounded-selected", "chars": only.range.length])
            committedOutcome = "grounded"
            if copyOnComplete {
                serve(span.text)
            }
            return
        }
        hold(span, pieces: 1)
    }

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
        holdGhost(text: span.text, rects: span.rects,
                  note: copyOnComplete ? "⌖ copied" : nil)
        if copyOnComplete {
            serveVerified(span)
        }
    }

    private func serveVerified(_ span: (text: String, rects: [CGRect])) {
        let pixel = span.text
        serve(pixel)
        copyGeneration += 1
        let token = copyGeneration
        if ghost?.text == pixel {
            ghost?.copy = token
        }
        let began = ContinuousClock.now
        let attempt = VerifiedCopy(pixel: pixel)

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
                let laid = lines.isEmpty ? nil : OCRSense.overlay(reading: text, onto: pixel)
                let usable = laid.map { OCRSense.agrees(pixel, $0) } ?? false
                DispatchQueue.main.async { [weak self] in
                    guard let self, copyGeneration == token else { return }
                    attempt.reread = usable ? laid : nil
                    attempt.rereadDone = true
                    settleCopy(attempt, token: token, began: began)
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
            guard watched == .scheduleEnded, let self, copyGeneration == token else { return }
            attempt.appDone = true
            settleCopy(attempt, token: token, began: began)
        }
    }

    private final class VerifiedCopy {
        let pixel: String
        var reread: String?
        var rereadDone = false
        var appText: String?
        var appDone = false
        var settled = false
        init(pixel: String) {
            self.pixel = pixel
        }
    }

    private func settleCopy(_ attempt: VerifiedCopy, token: Int, began: ContinuousClock.Instant) {
        guard copyGeneration == token, !attempt.settled else { return }
        let elapsed = Int(began.secondsElapsed * 1000)
        if attempt.appDone, let app = attempt.appText {
            if let truth = OCRSense.reconcile(pixel: attempt.pixel, app: app) {
                attempt.settled = true
                committedOutcome = "dragged"
                let flavors = (SystemEvents.pasteboard.types ?? []).map(\.rawValue)
                let stands = SelectCore.appCopyStands(app: app, truth: truth, flavors: flavors)
                if !stands {
                    serve(truth)
                }
                Log.info("select", ["copy": "app", "chars": (truth as NSString).length,
                                    "pixelChars": (attempt.pixel as NSString).length,
                                    "changed": truth != attempt.pixel, "trimmed": truth != app,
                                    "richReplaced": !stands && SelectCore.trimmedForCopy(truth) == app,
                                    "ms": elapsed])
                dissolveGhost()
                return
            }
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
        if ghost?.copy == token {
            ghost?.text = final
        }
        if final != attempt.pixel
            || SystemEvents.pasteboard.string(forType: .string) != SelectCore.trimmedForCopy(final)
        {
            serve(final)
        }
        Log.info("select", ["copy": attempt.reread == nil ? "pixel" : "reread",
                            "changed": final != attempt.pixel, "ms": elapsed])
    }

    private static let dragSafeRoles: Set<String> = [
        "AXStaticText", "AXTextArea", "AXTextField", "AXWebArea", "AXGroup", "AXScrollArea",
        "AXCell", "AXRow", "AXTable", "AXOutline", "AXList", "AXLayoutArea", "AXLayoutItem",
        "AXSplitGroup", "AXWindow", "AXHeading", "AXGenericElement", "AXParagraph",
    ]

    private static func textLike(at point: CGPoint) -> Bool {
        guard let system = AX.systemWide() else { return false }
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
              let element else { return false }
        AXUIElementSetMessagingTimeout(element, 0.25)
        guard let role = AX.string(element, kAXRoleAttribute) else { return false }
        return dragSafeRoles.contains(role)
    }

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
            event.setIntegerValueField(.eventSourceUserData, value: SystemEvents.ownMark)
            SystemEvents.post(event, tap: .cghidEventTap)
        }
    }

    private func serve(_ text: String) {
        SystemEvents.pasteboard.clearContents()
        SystemEvents.pasteboard.setString(SelectCore.trimmedForCopy(text), forType: .string)
    }

    func copySelection() -> SelectStep {
        guard let anchor = core?.anchor, units.indices.contains(anchor.element) else {
            flash("✕ Nothing is selected yet\nType a word and [⏎] selects, then [⌘][C] copies")
            return .pending
        }
        return copy(anchor: anchor, via: nil)
    }

    var escapeCopies: Bool {
        guard copyOnComplete, door == .anchor, let anchor = core?.anchor else { return false }
        return units.indices.contains(anchor.element)
    }

    func copyOnEscape() {
        guard escapeCopies, let anchor = core?.anchor else { return }
        _ = copy(anchor: anchor, via: "escape")
    }

    private func copy(anchor: SelectCore.Match, via: String?) -> SelectStep {
        let span = gather([anchor])
        guard !span.text.isEmpty else {
            if via == nil {
                flash("✕ That text moved before it was picked")
            }
            return .pending
        }
        serve(span.text)
        commit(pieces: [anchor])
        let chars = (span.text as NSString).length
        if let via {
            Log.info("select", ["outcome": "anchor-copied", "chars": chars, "via": via])
        } else {
            Log.info("select", ["outcome": "anchor-copied", "chars": chars])
        }
        return .done
    }

    static func isPicked(_ picked: [CGRect], in field: CGRect, foundAt found: CGRect?) -> Bool {
        guard !picked.isEmpty, picked.allSatisfy({ field.contains(CGPoint(x: $0.midX, y: $0.midY)) }) else { return false }
        guard let found, found.width > 0, found.height > 0 else { return true }
        return picked.contains { $0.insetBy(dx: -Grid.tight, dy: -Grid.tight).intersects(found) }
    }

    private static func bounds(of range: CFRange, in element: AXUIElement) -> CGRect? {
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &out,
        ) == .success, let raw = out, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(raw as! AXValue, .cgRect, &rect) ? rect : nil
    }

    private func commitToFocusedEditable(_ text: String, at picked: [CGRect]) -> Bool {
        guard !text.contains("\n"), focusedPid != 0 else { return false }
        let app = AXUIElementCreateApplication(focusedPid)
        guard let focused = AX.element(app, kAXFocusedUIElementAttribute) else { return false }
        var flag: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(
                  focused, kAXSelectedTextRangeAttribute as CFString, &flag,
              ) == .success,
              flag.boolValue,
              let value = AX.string(focused, kAXValueAttribute) else { return false }
        let haystack = value as NSString
        let first = haystack.range(of: text)
        guard first.location != NSNotFound else { return false }
        let next = haystack.range(
            of: text,
            range: NSRange(location: first.location + 1,
                           length: haystack.length - first.location - 1),
        )
        guard next.location == NSNotFound else { return false }
        var cfRange = CFRange(location: first.location, length: first.length)
        guard let origin = AX.point(focused, kAXPositionAttribute), let size = AX.size(focused, kAXSizeAttribute),
              Self.isPicked(picked, in: CGRect(origin: origin, size: size),
                            foundAt: Self.bounds(of: cfRange, in: focused)),
              let boxed = AXValueCreate(.cfRange, &cfRange) else { return false }
        return AXUIElementSetAttributeValue(
            focused, kAXSelectedTextRangeAttribute as CFString, boxed,
        ) == .success
    }

    private func landOCR(_ lines: [OCRSense.Line], windows: [CGRect],
                         level: OCRSense.Level, ms elapsed: Int)
    {
        guard !lines.isEmpty else {
            Log.info("select", ["sense": "ocr-empty", "ms": elapsed])
            return
        }
        guard core?.anchor == nil else { return }
        adoptOCR(lines, windows: windows, level: level)
        if level == .accurate {
            observations?.latency(surface: "select-ocr", seconds: Double(elapsed) / 1000)
        }
        Log.info("select", ["sense": level == .fast ? "ocr-fast" : "ocr",
                            "lines": lines.count,
                            "units": units.count, "ms": elapsed,
                            "windows": windows.count,
                            "app": appName])
    }

    private static func windowStack() -> [CGRect] {
        let own = ProcessInfo.processInfo.processIdentifier
        let overlayLevel = Int(CGWindowLevelForKey(.screenSaverWindow))
        return CGWindows.list(onScreenOnly: true)
            .filter { $0.pid != own && $0.layer >= 0 && $0.layer < overlayLevel
                && $0.bounds.width >= 4 && $0.bounds.height >= 4
            }
            .map(\.bounds)
    }

    private var capturedAt: ContinuousClock.Instant?

    private func noteCaptured() {
        guard capturedAt == nil else { return }
        let now = ContinuousClock.now
        capturedAt = now
        observations?.latency(surface: "select-capture",
                              seconds: modeEnteredAt.map { $0.duration(to: now).inSeconds } ?? 0)
    }

    private func adoptOCR(_ lines: [OCRSense.Line], windows: [CGRect],
                          level: OCRSense.Level)
    {
        noteCaptured()
        ocrAdopted = true
        var leaves = lines.enumerated().map { index, line in
            SelectRuns.Leaf(id: index, text: line.text, frame: line.frame)
        }
        leaves.sort { a, b in
            let dy = a.frame.minY - b.frame.minY
            if abs(dy) > SelectRuns.lineTolerance {
                return dy < 0
            }
            return a.frame.minX < b.frame.minX
        }
        let byID = Dictionary(uniqueKeysWithValues: lines.enumerated().map { ($0.offset, $0.element) })
        var units: [Unit] = []
        for run in SelectRuns.merge(leaves, windows: windows) {
            let used = Set(run.fragments.map(\.leaf))
            let lines = Dictionary(uniqueKeysWithValues: used.compactMap { id in
                byID[id].map { (id, $0) }
            })
            units.append(Unit(run: run, leaves: [:], ocrLines: lines,
                              editable: nil, geometry: .ocr,
                              frame: lines.values.reduce(.null) { $0.union($1.frame) }))
        }
        units.sort(by: Self.readingOrder)
        let query = core?.query ?? ""
        self.units = units
        if door == .click, !entryChipsSettled {
            labelEntry()
        }
        let settled = level == .accurate
        world = settled ? .ocr : .ocrFast
        var rebuilt = SelectCore(
            elements: units.enumerated().map {
                SelectCore.Element(id: $0.offset, text: $0.element.run.text,
                                   frame: $0.element.frame)
            },
            alphabet: letters, autoAnchor: autoAnchorAllowed && settled,
        )
        var seeded = SelectCore.Effect.none
        if !query.isEmpty {
            seeded = rebuilt.seed(query: query, settled: settled)
        }
        core = rebuilt
        if case .anchored = seeded {
            Log.info("select", ["auto": "anchor", "query": (query as NSString).length,
                                "world": world.rawValue, "seeded": true])
            if aimIfAnchored() {
                return
            }
        }
        replayPendingKeys()
        render()
    }

    fileprivate struct HarvestPass {
        let found: [Found]
        let visited: Int
        let ms: Int
        let grounding: OCRSense.Grounding
    }

    typealias Found = (element: AXUIElement, frame: CGRect, text: String,
                       settable: Bool, bounded: Bool, lineTier: Bool)

    static let harvestPasses = 5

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
                      parameter, &out,
                  ) == .success,
                  let raw = out, CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
            var rect = CGRect.zero
            guard AXValueGetValue(raw as! AXValue, .cgRect, &rect) else { return false }
            return rect.width > 0 && rect.height > 0
        }

        func settable(_ element: AXUIElement) -> Bool {
            var flag: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(
                element, kAXSelectedTextRangeAttribute as CFString, &flag,
            ) == .success
            else { return false }
            return flag.boolValue
        }

        func walk(_ element: AXUIElement, depth: Int) {
            guard depth < 50, visited < 40000, found.count < 600,
                  totalChars < 200_000, ContinuousClock.now < deadline else { return }
            visited += 1

            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(
                      element, batch, AXCopyMultipleAttributeOptions(rawValue: 0),
                      &values,
                  ) == .success,
                  let array = values as? [CFTypeRef], array.count == 4 else { return }

            let role = array[0] as? String
            if let role, Self.skipRoles.contains(role) {
                return
            }
            var frame: CGRect?
            if CFGetTypeID(array[1]) == AXValueGetTypeID(),
               CFGetTypeID(array[2]) == AXValueGetTypeID()
            {
                var point = CGPoint.zero
                var size = CGSize.zero
                if AXValueGetValue(array[1] as! AXValue, .cgPoint, &point),
                   AXValueGetValue(array[2] as! AXValue, .cgSize, &size)
                {
                    frame = CGRect(origin: point, size: size)
                }
            }
            if let frame, frame.width > 1, frame.height > 1,
               !frame.intersects(windowFrame.insetBy(dx: -Grid.close, dy: -Grid.close))
            {
                return
            }

            if let role, Self.textRoles.contains(role), role != "AXWebArea",
               let frame, frame.width >= 4, frame.height >= 4,
               frame.intersects(windowFrame),
               let text = AX.string(element, kAXValueAttribute),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                let editable = settable(element)
                let bounded = boundsWork(element, (text as NSString).length)
                var lineTier = false
                if !bounded, !editable, role == "AXTextArea" {
                    var lines = 0
                    (text as NSString).enumerateSubstrings(
                        in: NSRange(location: 0, length: (text as NSString).length),
                        options: [.byLines, .substringNotRequired],
                    ) { _, _, _, _ in lines += 1 }
                    let cell = frame.height / CGFloat(max(1, lines))
                    lineTier = lines >= 3 && cell >= 8 && cell <= 40
                }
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
        found.sort { (a: Found, b: Found) -> Bool in
            let dy: CGFloat = a.frame.minY - b.frame.minY
            if abs(dy) > SelectRuns.lineTolerance {
                return dy < 0
            }
            return a.frame.minX < b.frame.minX
        }
        let elapsed = Int(began.secondsElapsed * 1000)
        return HarvestPass(found: found, visited: visited, ms: elapsed,
                           grounding: OCRSense.Grounding(found.map(\.text)))
    }

    private func landHarvest(_ pass: HarvestPass, attempt: Int) -> Bool {
        let found = pass.found
        grounding = pass.grounding
        let grew = found.count > lastPassLeaves
        if !ocrAdopted, core?.anchor == nil, grew || core == nil {
            if !found.isEmpty {
                noteCaptured()
            }
            adopt(found)
        }
        Log.info("select", ["leaves": found.count, "units": units.count,
                            "visited": pass.visited, "ms": pass.ms,
                            "attempt": attempt, "app": appName])
        let unsettled = attempt < Self.harvestPasses && found.count != lastPassLeaves
        lastPassLeaves = found.count
        return unsettled
    }

    func adopt(_ found: [Found]) {
        func standalone(_ item: Found, editable: Bool, geometry: Unit.Geometry) -> Unit {
            let length = (item.text as NSString).length
            return Unit(
                run: SelectRuns.Run(
                    text: item.text,
                    fragments: [SelectRuns.Fragment(
                        leaf: 0,
                        range: NSRange(location: 0, length: length),
                        localRange: NSRange(location: 0, length: length),
                    )],
                ),
                leaves: [0: item.element],
                ocrLines: [:],
                editable: editable ? item.element : nil,
                geometry: geometry,
                frame: item.frame,
            )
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
        units.sort(by: Self.readingOrder)

        let query = core?.query ?? ""
        self.units = units
        if door == .click, !entryChipsSettled {
            labelEntry()
        }
        world = .ax
        var rebuilt = SelectCore(
            elements: units.enumerated().map {
                SelectCore.Element(id: $0.offset, text: $0.element.run.text,
                                   frame: $0.element.frame)
            },
            alphabet: letters, autoAnchor: autoAnchorAllowed && frozen == nil,
        )
        var seeded = SelectCore.Effect.none
        if !query.isEmpty {
            seeded = rebuilt.seed(query: query)
        }
        core = rebuilt
        if case .anchored = seeded, aimIfAnchored() {
            return
        }
        replayPendingKeys()
        render()
    }

    private func boundsRects(unit: Unit, range: NSRange) -> [CGRect] {
        if case .ocr = unit.geometry {
            return unit.run.slices(of: range).flatMap { slice -> [CGRect] in
                unit.ocrLines[slice.leaf]?.rects(for: slice.localRange) ?? []
            }
        }
        if case let .interpolated(frame) = unit.geometry {
            let length = max(1, (unit.run.text as NSString).length)
            let charWidth = frame.width / CGFloat(length)
            return [CGRect(x: frame.minX + charWidth * CGFloat(range.location),
                           y: frame.minY,
                           width: max(Grid.close, charWidth * CGFloat(range.length)),
                           height: frame.height)]
        }
        if case let .lines(frame) = unit.geometry {
            let text = unit.run.text as NSString
            var starts = [0]
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length),
                                     options: [.byLines, .substringNotRequired])
            {
                _, _, enclosingRange, _ in
                let next = enclosingRange.location + enclosingRange.length
                if next < text.length {
                    starts.append(next)
                }
            }
            let lineCount = max(1, starts.count)
            let cell = frame.height / CGFloat(lineCount)
            func line(of offset: Int) -> Int {
                var index = 0
                for (i, start) in starts.enumerated() where start <= offset {
                    index = i
                }
                return index
            }
            let first = line(of: range.location)
            let last = line(of: max(range.location, range.location + range.length - 1))
            return (first ... last).map { row in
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
                      parameter, &out,
                  ) == .success,
                  let raw = out, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
            var rect = CGRect.zero
            guard AXValueGetValue(raw as! AXValue, .cgRect, &rect),
                  rect.width > 0 else { return nil }
            return rect
        }
    }

    private func render() {
        guard let core else { return }
        boundsGeneration += 1
        bestMatch = nil
        if door == .click, !searching {
            renderEntry()
            return
        }
        if door == .click, core.query.isEmpty {
            renderSearch()
            return
        }
        let expected = boundsGeneration
        let matches = core.matches
        let labels = core.labels
        let anchor = core.anchor
        let snapshot = units
        let clicking = door == .click
        showPill(text: core.query.isEmpty ? nil : core.query, anchored: anchoredWord(anchor, in: units))
        let typed = core.typedLabel
        let pressables = clicking ? entryTargets.filter { !$0.isTextInput } : []

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            func rects(_ match: SelectCore.Match) -> [CGRect] {
                guard snapshot.indices.contains(match.element) else { return [] }
                return self?.boundsRects(unit: snapshot[match.element],
                                         range: match.range) ?? []
            }

            let placed = matches.map(rects)
            let best = typed.isEmpty ? HintLabels.best(among: zip(matches, placed).map { match, frames in
                HintLabels.Candidate(
                    visible: !frames.isEmpty,
                    preferred: core.followsAnchor(match) || frames.first.map {
                        HintTargets.owner(of: CGPoint(x: $0.midX, y: $0.midY), among: pressables) != nil
                    } ?? false,
                    startsWord: HintLabels.startsWord(match.range, in: snapshot[match.element].run.text as NSString),
                )
            }) : nil
            let chips: [SelectOverlay.Chip] = zip(labels, placed).enumerated().compactMap { index, pair in
                guard !pair.1.isEmpty else { return nil }
                return SelectOverlay.Chip(label: pair.0, frames: pair.1, style: index == best ? .best : .match,
                                          modifier: typed.isEmpty ? "⌥" : "")
            }
            let anchorFrames = anchor.map(rects) ?? []

            DispatchQueue.main.async { [weak self] in
                guard let self, boundsGeneration == expected else { return }
                overlay.show(chips: chips, anchor: anchorFrames,
                             over: windowFrame, typed: typed)
                bestMatch = best
                settleHeldReturn(at: expected)
            }
        }
    }
}

private extension SelectController {
    struct Visit {
        weak var controller: SelectController?

        @discardableResult
        func inVisit<T>(_ body: @escaping (SelectController) -> T) async -> T? {
            await MainActor.run {
                guard !Task.isCancelled, let controller else { return nil }
                return body(controller)
            }
        }

        func offMain<T>(_ work: @escaping () -> T) async -> T? {
            guard !Task.isCancelled else { return nil }
            let (answers, answer) = AsyncStream<T>.makeStream(bufferingPolicy: .bufferingNewest(1))
            DispatchQueue.global(qos: .userInitiated).async {
                answer.yield(work())
                answer.finish()
            }
            for await value in answers {
                return value
            }
            return nil
        }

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

        private func harvest(_ window: WindowModel.Window) async {
            var window = window
            for attempt in 1 ... SelectController.harvestPasses {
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

        private func chipsWithoutWords() async {
            do { try await Ambient.sleep(for: .milliseconds(400)) } catch { return }
            await inVisit { controller in
                guard controller.door == .click, !controller.entryChipsSettled else { return }
                controller.labelEntry(force: true)
            }
        }

        func rescan(_ sender: StateMachine<SelectSession.State, SelectSession.Event>.Sender) async {
            do { try await Ambient.sleep(for: SelectController.rescanAfter) } catch { return }
            await inVisit { controller in
                sender.send(controller.rescanned() ?? .nothingToRead)
            }
        }

        func relook(_ sender: StateMachine<SelectSession.State, SelectSession.Event>.Sender) async {
            do { try await Ambient.sleep(for: SelectController.relookAfter) } catch { return }
            await inVisit { controller in
                controller.relabelEditor()
                sender.send(.looked)
            }
        }
    }
}
