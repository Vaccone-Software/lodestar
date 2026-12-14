import AppKit
import LodestarCore
import LodestarLanguage
import LodestarRecords
import LodestarShell
import Stoic

package protocol EditorLens: AnyObject {
    var enabled: Bool { get }
    var lensMarks: [EditorController.Mark] { get }
    var lensCanvas: CGRect? { get }
    func fix(_ mark: EditorController.Mark, completion: @escaping (Bool) -> Void)
    func fixAll(_ marks: [EditorController.Mark], completion: @escaping (Int) -> Void)
    func ignore(_ mark: EditorController.Mark)
    func learn(_ mark: EditorController.Mark)
}

package extension EditorLens {
    var lensCanvas: CGRect? {
        nil
    }
}

package final class EditorController: EditorLens {
    package struct Mark: Equatable {
        package let issue: EditorIssue
        package let rect: CGRect

        package init(issue: EditorIssue, rect: CGRect) {
            self.issue = issue
            self.rect = rect
        }
    }

    package var flash: (String) -> Void = { _ in }
    package var observations: ObservationStore?
    package var onMarked: () -> Void = {}
    package var onFixed: () -> Void = {}
    package var learnName: (String) -> Void = { _ in }

    package private(set) var enabled = false
    private var languageSent = false
    private var skipApps: Set<String> = []
    private let session = EditorSession()
    private var language = ""
    private var computing = false
    private var pendingCompute: (read: EditorField, issues: Bool, paused: Bool)?
    package private(set) var engine = EditorEngine.standard

    private let source: EditorFieldSource
    private let axQueue: DispatchQueue
    package let proofreader: EditorProofreader
    private let drawing: EditorMarksDrawing
    let hover: EditorHover?
    private let clock: Clock
    private let polls: Bool

    private var timer: DispatchSourceTimer?
    private var pressure: DispatchSourceMemoryPressure?
    private let memoryLevel: () -> MemoryLevel
    private let watch: EditorWatch
    private var readQueued = false
    private var readAgain = false
    private let modelReady: (EditorEngine) -> Bool
    private var modelReadyNow = false
    private var lastPrepare = Date.distantPast
    private(set) var field: EditorField?
    private var fieldTextSeen = ""
    private var caretSeen: Int?
    private var lastTextChange = Date.distantPast
    private var pauseWork: DispatchWorkItem?
    private(set) var issues: [EditorIssue] = []
    private var issuesRead: String?
    private var issuesText = ""
    private var marks: [Mark] = []
    private var inFlight: Set<String> = []
    private var queue: [String] = []
    private var working = false
    var asking: Bool {
        working
    }

    private var lastGeometry = Date.distantPast
    private var lastCompute = Date.distantPast
    private var lastComputePaused = false
    private var lastComputeModelReady = false
    private var geometryGeneration = 0
    private var ledger = EditorMarkLedger()
    private var shelf = EditorMarkShelf()
    var parkedFields: Int {
        shelf.count
    }

    private var lastRead = Date.distantPast
    private var editedSinceRead = false
    private var settles = 0
    private var silentSince: Date?
    private var unanswered = 0
    private var toldSilent = false

    static let maxLength = 20000
    package static let pause: TimeInterval = 0.6
    static let beat: TimeInterval = 1.0
    // Chromium rebuilds AX elements behind the same text; a field silent for less than this is the same field.
    static let grace: TimeInterval = 1.5
    static let silentAfter = 3
    static let silentLine = "Grammar checking is paused. Spelling still works"

    package init(source: EditorFieldSource = AXFieldSource(), queue: DispatchQueue = EditorAX.queue,
                 proofreader: EditorProofreader = EditorModel(engine: .standard),
                 drawing: EditorMarksDrawing = EditorMarks(), hover: EditorHover? = EditorHover(),
                 clock: Clock = .live, polls: Bool = true,
                 modelReady: @escaping (EditorEngine) -> Bool = EditorModels.isReady,
                 memoryLevel: @escaping () -> MemoryLevel = { .current })
    {
        self.memoryLevel = memoryLevel
        self.source = source
        watch = EditorWatch(queue: queue)
        self.modelReady = modelReady
        axQueue = queue
        self.proofreader = proofreader
        self.drawing = drawing
        self.hover = hover
        self.clock = clock
        self.polls = polls
        hover?.marks = { [weak self] in self?.marks ?? [] }
        hover?.accept = { [weak self] mark in self?.fix(mark, via: "mouse") { _ in } }
        hover?.ignore = { [weak self] mark in self?.ignore(mark, via: "mouse") }
        hover?.learn = { [weak self] mark in self?.learn(mark, via: "mouse") }
        hover?.learnable = { [weak self] mark in self.map { Self.isName(mark.issue, language: $0.language) } ?? false }
        Task { [settings, proofreader] in
            for await setting in settings {
                switch setting {
                case let .language(language): await proofreader.setLanguage(language)
                case let .engine(engine): await proofreader.setEngine(engine)
                }
            }
        }
    }

    deinit { settings.finish() }

    private enum Setting: Sendable {
        case language(String)
        case engine(EditorEngine)
    }

    private let settings = Channel<Setting>(capacity: 64, label: "editor.settings")

    private func tell(_ setting: Setting) {
        if !settings.trySend(setting) {
            Log.error("editor: a setting could not be told to the model, \(settings.count) are waiting")
        }
    }

    package func apply(enabled: Bool, engine: EditorEngine, language: String, vocabulary: [String],
                       skipApps: Set<String>)
    {
        if language != self.language || !languageSent {
            languageSent = true
            tell(.language(language))
        }
        self.language = language
        let session = session
        let guards = EditorGuards(vocabulary: Set(vocabulary))
        axQueue.async {
            session.language = language
            session.guards = guards
        }
        self.skipApps = skipApps
        if engine != self.engine {
            self.engine = engine
            tell(.engine(engine))
            queue = []
            inFlight = []
            unanswered = 0
            toldSilent = false
        }
        modelReadyNow = engine.usesModel && modelReady(engine)
        issuesText = ""
        if enabled != self.enabled {
            self.enabled = enabled
            enabled ? start() : stop()
        }
    }

    private func start() {
        if polls {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + 0.2, repeating: Self.beat, leeway: .milliseconds(200))
            timer.setEventHandler { [weak self] in
                guard let self, !SessionActivity.shared.isQuiet else { return }
                poll()
            }
            timer.resume()
            self.timer = timer
            watch.changed = { [weak self] name in self?.noticed(name) }
            watch.start()
            let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
            pressure.setEventHandler { [weak self] in self?.memoryPressure() }
            pressure.resume()
            self.pressure = pressure
            hover?.start()
        }
        Log.info("editor", ["enabled": true, "engine": engine.rawValue])
    }

    private func stop() {
        if let summary = readCost.flush() {
            logReadCost(summary)
        }
        timer?.cancel()
        timer = nil
        pauseWork?.cancel()
        pauseWork = nil
        watch.stop()
        pressure?.cancel()
        pressure = nil
        clearField()
        record(shelf.drain(at: clock.now()))
        queue = []
        inFlight = []
        hover?.stop()
        let proofreader = proofreader
        Task { await proofreader.release(reason: "editor off") }
        Log.info("editor", ["enabled": false])
    }

    func memoryPressure() {
        let proofreader = proofreader
        proofreader.memoryHold.pressed(at: clock.now())
        Task { await proofreader.release(reason: "memory pressure") }
    }

    private func modelHeld(at now: Date) -> Bool {
        proofreader.memoryHold.holds(at: now, level: memoryLevel())
    }

    func noticed(_ name: String) {
        if field == nil, !readQueued,
           name == kAXValueChangedNotification || name == kAXSelectedTextChangedNotification
        {
            return
        }
        poll()
    }

    package func refreshModel() {
        modelReadyNow = engine.usesModel && modelReady(engine)
        issuesText = ""
    }

    func poll() {
        record(shelf.expire(at: clock.now()))
        guard !readQueued else {
            readAgain = true
            return
        }
        let front = frontmostApp()
        if let front, Self.neverReads(bundleID: front.bundleID, name: front.name, skipApps: skipApps) {
            if field != nil {
                clearField()
            }
            return
        }
        readQueued = true
        let source = source
        let frontmost = front?.pid, frontName = front?.name
        axQueue.async { [weak self] in
            let started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let read = source.focusedField(frontmost: frontmost)
            let ms = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - started) / 1e6
            DispatchQueue.main.async {
                guard let self else { return }
                self.readQueued = false
                self.noteReadCost(ms, read: read, frontName: frontName)
                self.receive(read)
                if self.readAgain {
                    self.readAgain = false
                    self.poll()
                }
            }
        }
    }

    private var readCost = EditorReadCost()

    private func noteReadCost(_ ms: Double, read: EditorField?, frontName: String?) {
        let app = read?.appName ?? frontName ?? "?"
        if let summary = readCost.add(app: app, ms: ms) {
            logReadCost(summary)
        }
    }

    private func logReadCost(_ s: EditorReadCost.Summary) {
        Log.info("editor", ["read-cost": s.app, "reads": s.reads,
                            "p50-ms": (s.p50 * 10).rounded() / 10, "p90-ms": (s.p90 * 10).rounded() / 10,
                            "max-ms": Int(s.max.rounded()), "total-ms": Int(s.totalMs.rounded())])
    }

    private func clearField() {
        if let field {
            let now = clock.now()
            record(shelf.park(ledger, of: field, issues: issues, hiddenAt: silentSince ?? now, at: now))
        }
        ledger = EditorMarkLedger()
        silentSince = nil
        field = nil
        issues = []
        issuesRead = nil
        issuesText = ""
        marks = []
        geometryGeneration += 1
        drawing.hide()
        hover?.hide()
    }

    var frontmostApp: () -> (pid: pid_t, bundleID: String?, name: String?)? = {
        FrontmostApp.shared.current.map { ($0.pid, $0.bundleID, $0.name) }
    }

    static let neverReadBundles: Set<String> = [
        "com.apple.loginwindow", "com.mitchellh.ghostty", "com.apple.terminal",
        "com.googlecode.iterm2", "com.github.wez.wezterm", "org.alacritty", "net.kovidgoyal.kitty",
    ]

    static func neverReads(bundleID: String?, name: String?, skipApps: Set<String>) -> Bool {
        let bundle = bundleID?.lowercased() ?? ""
        let app = name?.lowercased() ?? ""
        return neverReadBundles.contains(bundle) || skipApps.contains(bundle) || skipApps.contains(app)
    }

    func reads(_ field: EditorField) -> Bool {
        (field.text.utf16.count <= Self.maxLength
            || (EditorText.quoteStart(in: field.text) ?? field.text.utf16.count) <= Self.maxLength)
            && !skipApps.contains(field.bundleID?.lowercased() ?? "")
            && !skipApps.contains(field.appName.lowercased())
    }

    func receive(_ read: EditorField?) {
        guard enabled else { return }
        let now = clock.now()
        record(shelf.expire(at: now))
        if let silent = silentSince, now.timeIntervalSince(silent) >= Self.grace {
            Log.info("editor", ["field": "none"])
            clearField()
        }
        guard var read, reads(read) else {
            guard field != nil else { return }
            if read == nil {
                if silentSince == nil {
                    silentSince = now
                    holdMarks()
                }
            } else {
                clearField()
            }
            return
        }
        var resumed = silentSince != nil
        let continues = field.map { $0.isSame(as: read) || Self.continues($0, read, silent: now.timeIntervalSince(lastRead)) }
        if continues == true {
            if field.map({ !$0.isSame(as: read) }) == true {
                resumed = true
            }
            silentSince = nil
            if read.text != fieldTextSeen {
                if Self.similar(fieldTextSeen, read.text) {
                    ledger.edit(from: fieldTextSeen, to: read.text, at: now)
                } else {
                    record(ledger.clear(text: fieldTextSeen, all: issues, at: now, how: .replaced), app: read.appName)
                    ledger = EditorMarkLedger()
                }
            }
        } else {
            Log.info("editor", ["field": read.appName, "chars": read.text.utf16.count,
                                "caret": read.caret.map(String.init) ?? "selection",
                                "framed": read.frame != nil, "window": read.windowFrame != nil])
            clearField()
            lastTextChange = now
            schedulePauseRead()
            resumed = false
            let back = shelf.resume(for: read, at: now)
            record(back.ended)
            if let held = back.parked {
                ledger = held.ledger
                if held.field.text != read.text {
                    ledger.edit(from: held.field.text, to: read.text, at: now)
                }
            }
        }
        lastRead = now
        editedSinceRead = false
        if read.text != fieldTextSeen {
            lastTextChange = now
            schedulePauseRead()
            if modelReadyNow, !modelHeld(at: now), now.timeIntervalSince(lastPrepare) > 20 {
                lastPrepare = now
                let proofreader = proofreader
                Task { await proofreader.prepare() }
            }
        }
        let previousFrame = field?.frame
        let previousWindowFrame = field?.windowFrame
        let paused = now.timeIntervalSince(lastTextChange) >= Self.pause
        let changed = read.text != issuesText || read.caret != caretSeen
        fieldTextSeen = read.text
        caretSeen = read.caret
        read.caret = read.caret.map { min($0, read.text.utf16.count) }
        field = read

        if changed {
            if read.text != issuesText {
                hover?.hide()
            }
            issuesText = read.text
        }
        let geometryMoved = read.frame != previousFrame || read.windowFrame != previousWindowFrame
        if resumed || geometryMoved || (!changed && (!issues.isEmpty || !marks.isEmpty) && now.timeIntervalSince(lastGeometry) > 0.5) {
            placeMarks()
        }
        let modelReady = modelReadyNow && !modelHeld(at: now)
        if changed || paused != lastComputePaused || modelReady != lastComputeModelReady
            || now.timeIntervalSince(lastCompute) >= 5.0
        {
            lastCompute = now
            lastComputePaused = paused
            lastComputeModelReady = modelReady
            compute(read, issues: changed, paused: paused)
        }
    }

    private func schedulePauseRead() {
        pauseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.poll() }
        pauseWork = work
        clock.after(Self.pause, work)
    }

    static func continues(_ field: EditorField, _ read: EditorField, silent: TimeInterval) -> Bool {
        field.pid == read.pid && field.bundleID == read.bundleID && silent <= grace
            && similar(field.text, read.text)
    }

    static func similar(_ a: String, _ b: String) -> Bool {
        if a == b {
            return true
        }
        let x = Array(a.utf16), y = Array(b.utf16)
        let longer = max(x.count, y.count)
        guard longer > 0 else { return true }
        var p = 0
        while p < x.count, p < y.count, x[p] == y[p] {
            p += 1
        }
        var s = 0
        while s < x.count - p, s < y.count - p, x[x.count - 1 - s] == y[y.count - 1 - s] {
            s += 1
        }
        return (p + s) * 5 >= longer * 4
    }

    private func holdMarks() {
        marks = []
        geometryGeneration += 1
        lowerMarks()
        hover?.hide()
    }

    private func lowerMarks() {
        drawing.hide()
        ledger.hide(at: clock.now())
    }

    private func compute(_ read: EditorField, issues wantIssues: Bool, paused: Bool) {
        guard !computing else {
            pendingCompute = (read, wantIssues || (pendingCompute?.issues ?? false), paused)
            return
        }
        computing = true
        let session = session
        let modelReady = modelReadyNow && !modelHeld(at: clock.now())
        let settlesAtRead = settles
        axQueue.async { [weak self] in
            let issues = wantIssues ? session.issues(text: read.text, caret: read.caret) : nil
            let toCheck = modelReady ? session.sentencesToCheck(text: read.text, caret: read.caret, paused: paused) : []
            DispatchQueue.main.async {
                guard let self else { return }
                self.computing = false
                if issues != nil, settlesAtRead != self.settles {
                    let waiting = self.pendingCompute
                    self.pendingCompute = (waiting?.read ?? read, true, waiting?.paused ?? paused)
                }
                if self.enabled, !self.editedSinceRead, self.field?.text == read.text {
                    if let issues, settlesAtRead == self.settles {
                        self.issues = issues
                        self.issuesRead = read.text
                        self.placeMarks()
                    }
                    let fresh = toCheck.filter { !self.inFlight.contains($0) }
                    self.inFlight.formUnion(fresh)
                    self.queue = fresh + self.queue
                    self.drain()
                }
                if let next = self.pendingCompute {
                    self.pendingCompute = nil
                    self.compute(next.read, issues: next.issues, paused: next.paused)
                }
            }
        }
    }

    private func drain() {
        guard !working, !modelHeld(at: clock.now()), let next = queue.first else { return }
        queue.removeFirst()
        guard let text = field?.text, Self.holds(text, sentence: next) else {
            inFlight.remove(next)
            drain()
            return
        }
        working = true
        let proofreader = proofreader
        Task { @MainActor [weak self] in
            let corrected = await proofreader.correct(next)
            guard let self else { return }
            working = false
            if corrected != nil || !modelHeld(at: clock.now()) {
                noteAnswer(corrected != nil)
            }
            let session = session
            axQueue.async {
                session.record(sentence: next, corrected: corrected)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    inFlight.remove(next)
                    issuesText = ""
                    if editedSinceRead {
                        poll()
                    } else if let field, !self.readQueued {
                        compute(field, issues: true,
                                paused: clock.now().timeIntervalSince(lastTextChange) >= Self.pause)
                    }
                }
            }
            drain()
        }
    }

    package static func holds(_ text: String, sentence: String) -> Bool {
        guard text.contains(sentence) else { return false }
        let ns = text as NSString
        return EditorText.sentences(in: text).contains { ns.substring(with: $0) == sentence }
    }

    private func noteAnswer(_ answered: Bool) {
        if answered {
            unanswered = 0
            toldSilent = false
            return
        }
        unanswered += 1
        if unanswered >= Self.silentAfter, !toldSilent {
            toldSilent = true
            flash(Self.silentLine)
        }
    }

    private func placeMarks() {
        guard let field, silentSince == nil, issuesRead == field.text else { return }
        lastGeometry = clock.now()
        geometryGeneration += 1
        let expected = geometryGeneration
        let issues = issues
        guard !issues.isEmpty else {
            marks = []
            lowerMarks()
            hover?.marksChanged()
            stand(drawn: [], all: [])
            return
        }
        let source = source
        axQueue.async { [weak self] in
            let rects = source.rects(for: issues.map(\.range), in: field)
            DispatchQueue.main.async {
                guard let self, self.geometryGeneration == expected, self.enabled,
                      !self.editedSinceRead, let now = self.field, now.text == field.text else { return }
                if now.frame != field.frame || now.windowFrame != field.windowFrame {
                    self.placeMarks()
                    return
                }
                self.marks = zip(issues, rects).compactMap { issue, rect in rect.map { Mark(issue: issue, rect: $0) } }
                self.stand(drawn: self.marks.map(\.issue), all: issues)
                self.hover?.marksChanged()
                self.redraw(over: field)
            }
        }
    }

    /// Telegram's composer reports no AXWindow, so the field's own frame is the canvas.
    private func redraw(over field: EditorField) {
        if let canvas = field.windowFrame ?? field.frame?.insetBy(dx: -Grid.close, dy: -Grid.close), !marks.isEmpty {
            drawing.show(marks.map(\.rect), over: canvas)
            ledger.show(at: clock.now())
        } else {
            lowerMarks()
        }
    }

    private func stand(drawn: [EditorIssue], all: [EditorIssue]) {
        guard let field else { return }
        let now = clock.now()
        let quiet = now.timeIntervalSince(lastTextChange) >= Self.pause
        let result = ledger.sync(drawn: drawn, all: all, text: field.text, caret: field.caret, quiet: quiet, at: now)
        record(result.endings, app: field.appName)
        for _ in 0 ..< result.appeared {
            onMarked()
        }
    }

    private func record(_ ended: [EditorMarkShelf.Ended]) {
        for one in ended {
            record(one.endings, app: one.app)
        }
    }

    private func record(_ endings: [EditorMarkLedger.Ending], app: String) {
        let now = clock.now()
        for ending in endings {
            let kind = ending.kind.rawValue
            if ending.shown {
                observations?.edited(action: "stood", kind: kind, app: app, sort: ending.sort, at: now)
            }
            switch ending.outcome {
            case let .fixed(via):
                observations?.edited(action: "applied", kind: kind, app: app, via: via, stood: ending.stood, sort: ending.sort, at: now)
            case let .answered(learned, via):
                observations?.edited(action: "dismissed", kind: learned ? "name" : "sentence", app: app, via: via,
                                     mark: kind, stood: ending.stood, sort: ending.sort, at: now)
            case .byHand:
                observations?.edited(action: "byhand", kind: kind, app: app, stood: ending.stood, sort: ending.sort, at: now)
            case .edited:
                observations?.edited(action: "changed", kind: kind, app: app, stood: ending.stood, sort: ending.sort, at: now)
            case .withdrawn:
                observations?.edited(action: "withdrawn", kind: kind, app: app, stood: ending.stood, sort: ending.sort, at: now)
            case .replaced:
                observations?.edited(action: "replaced", kind: kind, app: app, stood: ending.stood, sort: ending.sort, at: now)
            case .away:
                observations?.edited(action: "away", kind: kind, app: app, stood: ending.stood, sort: ending.sort, at: now)
            }
        }
    }

    package var lensMarks: [Mark] {
        Self.nearestFirst(marks, caret: field?.caret)
    }

    package static func nearestFirst(_ marks: [Mark], caret: Int?) -> [Mark] {
        guard let caret else { return marks }
        func rank(_ range: NSRange) -> (Int, Int) {
            if caret < range.location {
                return (range.location - caret, 1)
            }
            return (max(0, caret - (range.location + range.length)), 0)
        }
        return marks.enumerated().sorted { a, b in
            let (ra, rb) = (rank(a.element.issue.range), rank(b.element.issue.range))
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    package func fix(_ mark: Mark, completion: @escaping (Bool) -> Void) {
        fix(mark, via: "keys", completion: completion)
    }

    func fix(_ mark: Mark, via: String, completion: @escaping (Bool) -> Void) {
        guard let field else { completion(false); return }
        let issue = mark.issue
        let source = source
        axQueue.async { [weak self] in
            let done = source.replace(issue.range, expected: issue.original, with: issue.replacement, in: field)
            DispatchQueue.main.async {
                guard let self else { return }
                if done {
                    self.editedSinceRead = true
                    self.marks.removeAll { $0.issue == issue }
                    self.issues.removeAll { $0 == issue }
                    self.hover?.marksChanged()
                    self.redraw(over: field)
                    self.issuesText = ""
                    self.record([self.ledger.answer(issue, .fixed(via: via), at: self.clock.now())], app: field.appName)
                    self.onFixed()
                } else {
                    self.flash("✕ The text changed before the fix landed")
                }
                completion(done)
            }
        }
    }

    package func fixAll(_ marks: [Mark], completion: @escaping (Int) -> Void) {
        guard let field, !marks.isEmpty else { completion(0); return }
        let order = Self.fixOrder(marks.map(\.issue))
        let source = source
        axQueue.async { [weak self] in
            let landed = order.filter {
                source.replace($0.range, expected: $0.original, with: $0.replacement, in: field)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if landed.isEmpty {
                    self.flash("✕ The text changed before the fixes landed")
                    completion(0)
                    return
                }
                self.editedSinceRead = true
                self.record(landed.map { self.ledger.answer($0, .fixed(via: "all"), at: self.clock.now()) },
                            app: field.appName)
                self.marks.removeAll { mark in landed.contains(mark.issue) }
                self.issues.removeAll { landed.contains($0) }
                self.hover?.marksChanged()
                self.redraw(over: field)
                self.issuesText = ""
                self.onFixed()
                completion(landed.count)
            }
        }
    }

    package static func fixOrder(_ issues: [EditorIssue]) -> [EditorIssue] {
        var taken: [EditorIssue] = []
        for issue in issues.sorted(by: { $0.range.location > $1.range.location }) {
            if let lower = taken.last, issue.range.location + issue.range.length > lower.range.location {
                continue
            }
            taken.append(issue)
        }
        return taken
    }

    package func ignore(_ mark: Mark) {
        ignore(mark, via: "keys")
    }

    package func learn(_ mark: Mark) {
        learn(mark, via: "keys")
    }

    func ignore(_ mark: Mark, via: String) {
        settle(mark, learning: false, via: via)
    }

    func learn(_ mark: Mark, via: String) {
        settle(mark, learning: true, via: via)
    }

    private func settle(_ mark: Mark, learning: Bool, via: String) {
        guard let field else { return }
        let issue = mark.issue
        let learns = learning && Self.isName(issue, language: language)
        if learns {
            learnName(Self.word(issue))
        } else {
            let session = session
            let text = field.text
            axQueue.async { session.dismissOnce(issue, in: text) }
        }
        settles += 1
        geometryGeneration += 1
        marks.removeAll { $0.issue == issue }
        issues.removeAll { $0 == issue }
        hover?.marksChanged()
        redraw(over: field)
        issuesText = ""
        record([ledger.answer(issue, .answered(learned: learns, via: via), at: clock.now())], app: field.appName)
    }

    package static func word(_ issue: EditorIssue) -> String {
        issue.original.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    package static func isName(_ issue: EditorIssue, language: String) -> Bool {
        let word = word(issue)
        return issue.kind == .spelling && !word.contains(" ")
            && (word.first?.isUppercase == true || EditorSpelling.isMisspelled(word, language: language))
    }
}
