import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import LodestarClipboard
import LodestarCore
import LodestarEars
import LodestarLanguage
import LodestarRecords
import LodestarShell
import LodestarText
import LodestarWindows
import Stoic

package final class DraftController {
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }

    package var flash: ((String) -> Void)?
    package var observations: ObservationStore?
    package var words: [String] = [] {
        didSet {
            if words != oldValue {
                rebuildMatcher()
            }
        }
    }

    private var settler = Draft.Settler(isOrdinary: { CommonWords.isCommon($0) },
                                        removesFillers: Locale.current.language.languageCode == .english)
    private var lastSpoken: (range: Range<Int>, text: String)?
    private var handSinceSpeech = false {
        didSet {
            if !handSinceSpeech {
                resultStepOpen = true
            }
        }
    }

    private var resultStepOpen = false
    private var handBaseline: String?
    package var learnWord: (String) -> Void = { _ in }
    package var onNamesUsed: ([String]) -> Void = { _ in }
    private var revised: [(range: Range<Int>, text: String)] = []
    package var codeRepository: (Destination) -> URL? = { _ in nil }
    var readCodeNames: (URL, @escaping (CodeNames.Index?) -> Void) -> Void = { root, done in
        RepoNames.index(for: root, done: done)
    }

    package var ear: SettlingEar?
    package var earContext: [String] = []
    private var run: (start: Int, time: Double, upper: Int, end: Double, heard: Heard)?
    static let runSeconds: Double = 15
    private var runFrom: Double = 0
    private var lastPhraseEnd: Double?
    private var lastPhraseStart: Double?
    private var runContext: Double?
    static let seamContextSeconds: Double = 6
    static let seamContextPause: Double = 3
    static let runLeadSeconds: Double = 3.0

    static let previousTailSeconds: Double = 0.5

    static func audioStart(of start: Double, after previous: Double?) -> Double {
        let latest = start - 0.2
        var from = start - runLeadSeconds
        if let previous {
            from = max(from, previous + previousTailSeconds)
        }
        return max(0, min(latest, from))
    }

    private var earGeneration = 0
    private struct EarJob {
        let ear: SettlingEar
        let samples: [Float]
        let context: [String]
        let apple: Heard
        let landed: (range: Range<Int>, text: String)
        let session: Int
        let generation: Int
        var acrossSeam = false
    }

    private var earRunning = false
    private var earNext: EarJob?
    private var earPending: Int {
        (earRunning ? 1 : 0) + (earNext == nil ? 0 : 1)
    }

    static var earWaitSeconds: TimeInterval {
        Draft.Lifecycle.earSeconds
    }

    package var backgroundEar: SettlingEar?
    private var backgroundRunning = false
    private var backgroundNext: EarJob?
    private var backgroundGeneration = 0
    private var backgroundPending: Int {
        (backgroundRunning ? 1 : 0) + (backgroundNext == nil ? 0 : 1)
    }

    package var journal: DictationJournal?
    private(set) var earChanged = 0
    package var intend: ((String) async -> String?)?
    package var intentNames: [String] = []
    private var intentWanted = false
    private var intentInFlight = false
    private var intentGeneration = 0
    private var intentAsking: (range: Range<Int>, text: String)?
    private let intentSlot = TaskSlot<IntentAnswer, Never>(label: "draft.intent")
    fileprivate struct IntentAnswer: Sendable {
        let answer: String?
        let text: String?
        let verdict: IntentChecker.Verdict?
        let seconds: Double
    }

    private var intentFloor = 0
    private var intentFrom: Int?
    private var intentSent: Set<String> = []
    static var intentWaitSeconds: TimeInterval {
        Draft.Lifecycle.intentSeconds
    }

    var intentTimes: [Double] = []
    static let intentTimesKept = 20
    private var intentSentAt: Date?
    static let intentWords = 60
    private(set) var intentChanged = 0
    private(set) var settled = (names: 0, ellipses: 0, joins: 0, fillers: 0, corrections: 0)
    package var editingStyle = Draft.EditingStyle.standard
    package private(set) var sessionStyle = Draft.EditingStyle.standard
    package var inputDevice: String?
    var frontmost: () -> Destination?
    package var writePasteboard: (String) -> Void
    var postKey: (String, CGEventFlags) -> Void
    var readField: (pid_t, Bool) -> Field?
    var selectAll: (pid_t) -> Bool
    var probeTarget: (pid_t, @escaping (Draft.Target) -> Void) -> Void
    static var targetWaitSeconds: TimeInterval {
        Draft.Lifecycle.probeSeconds
    }

    var readPasteboard: () -> String?
    package var onActivity: (() -> Void)?
    package var onListen: (() -> Void)?
    package var onClosed: (() -> Void)?
    package var onLanded: (() -> Void)?
    var enumerateInputs: (@escaping ([String], String?) -> Void) -> Void
    private static let inputQueue = DispatchQueue(label: "com.vaccone.lodestar.draft-inputs",
                                                  qos: .userInitiated)
    package var chooseInput: ((String?) -> Void)?
    var microphoneGranted: () -> Bool = { AVCaptureDevicePermission.granted }
    var openSettings: (URL) -> Void = { SystemEvents.open($0) }
    static let microphoneSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
    package var playback: PlaybackPause?
    package var stash: ((String?) -> Void)?
    private var stashWork: DispatchWorkItem?
    package var replaceClip: ((Clipboard.Clip, String) -> Void)?
    package var fileClip: ((Clipboard.Clip, String) -> Void)?
    package var onClipDoorClosed: (() -> Void)?
    let clock: Clock

    package struct Destination: Equatable {
        package let pid: pid_t
        let name: String
        package let bundleID: String?
        var icon: NSImage?
        package static func == (a: Destination, b: Destination) -> Bool {
            a.pid == b.pid
        }
    }

    struct Field {
        var selection: String?
        var value: String?
        var cursor: Int?
        var token: AnyHashable?
        var tooLong = false
    }

    let panel = DraftPanel()

    package var onTextChange: ((String, Int, Bool) -> [NSRange])?
    private(set) var editorMarks: [NSRange] = []
    package var onSpellKey: ((NSRange, Bool) -> Void)?
    private var editorTextSeen = ""
    private var editorGhostCleared = true

    func setEditorMarks(_ marks: [NSRange]) {
        guard marks != editorMarks else { return }
        editorMarks = marks
        render()
    }

    func editorRects(for ranges: [NSRange]) -> [CGRect?] {
        buffer.ghost.isEmpty ? panel.screenRects(for: ranges) : ranges.map { _ in nil }
    }

    var editorCanvas: CGRect? {
        isOpen ? panel.quartzFrame : nil
    }

    @discardableResult
    func editorReplace(_ range: NSRange, expected: String, with text: String) -> Bool {
        guard isOpen, buffer.ghost.isEmpty else { return false }
        let settled = buffer.text
        guard let span = Range(range, in: settled), String(settled[span]) == expected else { return false }
        let lower = settled.distance(from: settled.startIndex, to: span.lowerBound)
        let upper = settled.distance(from: settled.startIndex, to: span.upperBound)
        vim.replaceKeepingCursor(lower ..< upper, with: text, buffer: &buffer)
        rewrote(lower ..< upper, with: text)
        run = nil
        render()
        return true
    }

    func editorReplace(_ edits: [(range: NSRange, expected: String, text: String)]) -> [Bool] {
        guard isOpen, buffer.ghost.isEmpty else { return edits.map { _ in false } }
        let settled = buffer.text
        var spans: [(range: Range<Int>, text: String)] = []
        let landed = edits.map { edit -> Bool in
            guard let span = Range(edit.range, in: settled), String(settled[span]) == edit.expected else { return false }
            let lower = settled.distance(from: settled.startIndex, to: span.lowerBound)
            let upper = settled.distance(from: settled.startIndex, to: span.upperBound)
            spans.append((lower ..< upper, edit.text))
            return true
        }
        guard !spans.isEmpty else { return landed }
        vim.replaceKeepingCursor(spans, buffer: &buffer)
        for span in spans.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            rewrote(span.range, with: span.text)
        }
        run = nil
        render()
        return landed
    }

    var keysShown: Bool {
        panel.keysShown
    }

    package func toggleKeys(_ sections: [CheatSheet.Section]) {
        panel.toggleKeys(sections)
    }

    package func hideKeys() {
        panel.hideKeys()
    }

    private let speech: SpeechSession
    private let lifecycle = StateMachine<Draft.Lifecycle.State, Draft.Lifecycle.Event>(
        initial: .closed, label: "lodestar.draft",
    ) { state, event in
        switch Draft.Lifecycle.transition(from: state, on: event) {
        case let .to(next, _): .to(next)
        case let other: other
        }
    }

    private var lifecycleWait: DispatchWorkItem?
    package var isOpen: Bool {
        lifecycle.state != .closed
    }

    private var isLanding: Bool {
        if case .landing = lifecycle.state {
            return true
        }
        return false
    }

    private var isRestarting: Bool {
        if case .open(_, _, .restarting) = lifecycle.state {
            return true
        }
        return false
    }

    private var mic: Draft.Lifecycle.Mic? {
        switch lifecycle.state {
        case let .open(_, _, mic), let .landing(_, _, mic): mic
        case .closed: nil
        }
    }

    private var sessionStarted: Bool {
        mic?.started ?? false
    }

    private var listening: Bool {
        if case .listening = mic {
            return true
        }
        return false
    }

    private var sessionSpoke: Bool {
        guard let mic, mic.started else { return false }
        if case .asking = mic {
            return false
        }
        return true
    }

    private var heardAlive: Bool {
        mic?.take?.heard ?? false
    }

    private var sessionOwesWords: Bool {
        sessionStarted && (mic?.take?.owes ?? false)
    }

    private var retries: Int {
        mic?.attempt ?? 0
    }

    private var pendingLanding: (text: String, destination: Destination?, ending: Draft.Ending)?
    private(set) var buffer = Draft.Buffer()
    private(set) var mode: Draft.Mode = .insert
    package private(set) var vim = Vim()
    private var door: Draft.Door = .speak
    private var micWanted = false
    private(set) var speechState: SpeechState?
    private(set) var inputName: String?
    private var level: Float = 0
    private var session = 0
    private var origin: Origin?
    private var clipOrigin: (clip: Clipboard.Clip, original: String)?
    private var clipIcon: NSImage??
    private var doorWidth: CGFloat?
    private var standsAbove: CGFloat = 0
    private var finishing = false
    private var finishingWork: DispatchWorkItem?
    static let finishingShownSeconds: TimeInterval = 0.15
    private var expanded = false
    static var listenWatchdogSeconds: TimeInterval {
        Draft.Lifecycle.listenSeconds
    }

    private var departing: [Int: (copy: Departure, keep: () -> Void)] = [:]
    static let departBackstopSeconds: TimeInterval = 1.0
    private var endings = 0
    static var landBackstopSeconds: TimeInterval {
        Draft.Lifecycle.stopSeconds
    }

    private var reservation = Draft.Reservation.none
    private var ghostSession = 0
    private struct SpokenState {
        var buffer: Draft.Buffer
        var vim: Vim
        var settler: Draft.Settler
        var lastSpoken: (range: Range<Int>, text: String)?
        var handSinceSpeech: Bool
        var spokenWords: Int
        var settled: (names: Int, ellipses: Int, joins: Int, fillers: Int, corrections: Int)
        var reservation: Draft.Reservation
        var anchor: Int?
    }

    private struct LandedGhost {
        var session: Int
        var text: String
        var before: SpokenState
        var after: Draft.Buffer
    }

    private var ghostLanded: LandedGhost?
    private var lastVoiceAt: Date?
    static let voiceFloor: Float = 0.08
    static let voiceRecencySeconds: TimeInterval = 1.5
    static var speechAnchorSeconds: TimeInterval {
        Draft.Reservation.anchorSeconds
    }

    private struct Origin {
        package let pid: pid_t
        let pulled: Bool
        let wholeField: Bool
        let token: AnyHashable?
    }

    private var inputs: [String] = []
    private var systemInputName: String?

    private var openedAt = Date.distantPast
    private var typedCharacters = 0
    private var spokenWords = 0
    private var spokenText: String?

    private func noteSpeech(endingAt upper: Int) {
        if upper <= buffer.count, buffer.slice(upper ..< buffer.count).allSatisfy(\.isWhitespace) {
            spokenText = buffer.text
        }
    }

    package var measuresVoice = false
    private var inputsHeard: Set<String> = []
    private var listens = 0
    private var backspaces = 0
    private var modeSwitches = 0
    private var pointerActs = 0
    private var firstKeyAt: Date?
    private var firstWordAt: Date?
    private var wasWarm = false
    var layoutTyper = LayoutTyper()

    static let pullCap = 20000
    package static let clipCap = 250_000
    package var editingClip: Clipboard.Clip? {
        clipOrigin?.clip
    }

    private var pasteRefused = false

    private func pasteboardForDraft() -> String? {
        guard let text = readPasteboard() else { return nil }
        guard text.count <= Self.pullCap else {
            pasteRefused = true
            return nil
        }
        return String(Draft.lines(text))
    }

    private func flashPasteVerdict(_ text: String) {
        flash?(pasteRefused ? "✕ Too much text to paste here" : text)
        pasteRefused = false
    }

    private var activateObserver: NSObjectProtocol?

    deinit {
        if let activateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activateObserver)
        }
    }

    package init(speech: SpeechSession, clock: Clock = .live) {
        self.speech = speech
        self.clock = clock
        frontmost = Self.systemFrontmost
        writePasteboard = { text in
            let board = SystemEvents.pasteboard
            board.clearContents()
            board.setString(text, forType: .string)
        }
        postKey = Self.post
        readField = Self.readFieldAX
        selectAll = Self.selectAllAX
        probeTarget = Self.probeTargetAX
        readPasteboard = { SystemEvents.pasteboard.string(forType: .string) }
        enumerateInputs = { done in
            Self.inputQueue.async {
                let names = AudioInput.inputDevices().map(\.name)
                let system = AudioInput.defaultInputName
                DispatchQueue.main.async { done(names, system) }
            }
        }
        panel.onChooseInput = { [weak self] name in self?.selectInput(name) }
        panel.onPointer = { [weak self] event in
            guard let self else { return }
            switch event.kind {
            case .down: pointerDown(at: event.point, clicks: event.clicks, shift: event.shift)
            case .dragged: pointerDragged(to: event.point)
            case .up: pointerUp()
            }
        }
        activateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
        ) { [weak self] _ in self?.focusChanged() }
    }

    package func warmSpeech() {
        speech.warm(input: inputDevice)
    }

    package func justOpened(_ now: Date) -> Bool {
        let doorKeyAutorepeatTail = 0.75
        return now.timeIntervalSince(openedAt) < doorKeyAutorepeatTail
    }

    var wetRange: Range<Int>? {
        guard earPending > 0 || backgroundPending > 0 || intentInFlight, let last = lastSpoken,
              last.range.upperBound <= buffer.count, buffer.slice(last.range) == last.text else { return nil }
        var start = last.range.lowerBound
        if let run, run.start <= start {
            start = run.start
        }
        return start ..< last.range.upperBound
    }

    var revisedRanges: [Range<Int>] {
        revised.compactMap { mark in
            mark.range.upperBound <= buffer.count && buffer.slice(mark.range) == mark.text ? mark.range : nil
        }
    }

    private func learnFromTheHand() {
        guard let before = handBaseline else { return }
        handBaseline = nil
        guard spokenWords > 0, clipOrigin == nil, before != buffer.text else { return }
        let after = buffer.text
        let known = Set(words)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let learned = Corrections.learned(
                before: before, after: after, known: known, pronouncer: DictationLexicon.pronouncer,
                isCommon: { CommonWords.isCommon($0) }, isFrequent: { CommonWords.isFrequent($0) },
            )
            guard !learned.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                for word in learned {
                    Log.info("draft", ["learned": word.count])
                    self.journal?.note("learned", before: "", after: word, at: self.clock.now())
                    self.learnWord(word)
                }
            }
        }
    }

    private func markRevision(at start: Int, old: String, new: String) {
        let a = Array(old), b = Array(new)
        var prefix = 0
        while prefix < min(a.count, b.count), a[prefix] == b[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < min(a.count, b.count) - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        let shift = b.count - a.count
        revised = revised.compactMap { mark in
            if mark.range.upperBound <= start + prefix {
                return mark
            }
            if mark.range.lowerBound >= start + a.count - suffix {
                return ((mark.range.lowerBound + shift) ..< (mark.range.upperBound + shift), mark.text)
            }
            return nil
        }
        var lower = start + prefix, upper = start + b.count - suffix
        let chars = buffer.characters
        if upper <= lower {
            if lower < chars.count, !chars[lower].isWhitespace {
                upper = lower + 1
            } else {
                var before = lower
                while before > 0, chars[before - 1].isWhitespace {
                    before -= 1
                }
                guard before > 0 else { return }
                lower = before - 1
                upper = before
            }
        }
        while lower > 0, !chars[lower - 1].isWhitespace {
            lower -= 1
        }
        while upper < chars.count, !chars[upper].isWhitespace, !".,;:!?".contains(chars[upper]) {
            upper += 1
        }
        while lower < upper, chars[lower].isWhitespace {
            lower += 1
        }
        revised.append((lower ..< upper, buffer.slice(lower ..< upper)))
    }

    package var state: [String: Any] {
        var out: [String: Any] = ["open": isOpen]
        guard isOpen else { return out }
        out["text"] = buffer.text
        out["cursor"] = buffer.cursor
        out["ghost"] = buffer.ghost
        out["mode"] = mode == .insert ? "insert" : "normal"
        out["door"] = door.rawValue
        out["style"] = sessionStyle.rawValue
        switch vim.mode {
        case .insert: out["editor"] = "insert"
        case .normal: out["editor"] = "normal"
        case let .visual(line): out["editor"] = line ? "visual-line" : "visual"
        }
        out["listening"] = listening
        out["silent"] = hearsNothing
        out["retrying"] = retrying
        out["finishing"] = finishing
        out["mic"] = micWanted
        if let inputName {
            out["input"] = inputName
        }
        out["expanded"] = expanded
        if let wet = wetRange {
            out["wet"] = buffer.slice(wet)
        }
        out["revised"] = revisedRanges.map { buffer.slice($0) }
        out["words"] = spokenWords
        out["typed"] = typedCharacters
        return out
    }

    package func feedAudio(path: String) -> Bool {
        guard isOpen, sessionStarted else { return false }
        return speech.feed(file: URL(fileURLWithPath: path))
    }

    package func open(door: Draft.Door) {
        guard !isOpen else { posture(door: door); return }
        send(.opened(door, draft: endings))
        self.door = door
        sessionStyle = editingStyle
        buffer = Draft.Buffer()
        vim = Vim()
        expanded = false
        revised = []
        handBaseline = nil
        vim.visualLine = { [weak self] buffer, index, down in
            self?.panel.visualMove(from: index, down: down, in: buffer)
        }
        speechState = nil
        reservation = .none
        openedAt = clock.now()
        typedCharacters = 0; spokenWords = 0; spokenText = nil; backspaces = 0; modeSwitches = 0; pointerActs = 0
        firstKeyAt = nil; firstWordAt = nil; peakDb = nil; inputsHeard = []; listens = 0
        resetMicrophoneRecord()
        resetPointer()
        layoutTyper.reset()

        let front = frontmost()
        var pulled = false
        var whole = false
        var fieldToken: AnyHashable?
        if let front, let field = readField(front.pid, door == .edit) {
            fieldToken = field.token
            if let selection = field.selection, !selection.isEmpty {
                buffer = Draft.Buffer(text: selection)
                pulled = true
            } else if door == .edit, field.tooLong {
                flash?("✕ Too much text to edit here")
            } else if door == .edit, let value = field.value, !value.isEmpty {
                if value.count > Self.pullCap {
                    flash?("✕ Too much text to edit here")
                } else {
                    buffer = Draft.Buffer(text: value, cursor: field.cursor ?? value.count)
                    pulled = true
                    whole = true
                }
            }
        }
        origin = front.map { Origin(pid: $0.pid, pulled: pulled, wholeField: whole, token: fieldToken) }
        refreshInputs()

        mode = .insert
        vim.startInsert(buffer)
        switch door {
        case .speak:
            micWanted = true
            startListening()
        case .edit, .clip:
            micWanted = false
        }
        Log.info("draft", ["open": door.rawValue, "pulled": pulled, "whole": whole])
        render()
    }

    package func openClip(_ clip: Clipboard.Clip, text: String, standsAbove: CGFloat) {
        guard !isOpen else { return }
        send(.opened(.clip, draft: endings))
        door = .clip
        sessionStyle = editingStyle
        clipOrigin = (clip, String(Draft.lines(text)))
        clipIcon = nil
        buffer = Draft.Buffer(text: text, cursor: 0)
        vim = Vim()
        expanded = true
        revised = []
        handBaseline = nil
        vim.visualLine = { [weak self] buffer, index, down in
            self?.panel.visualMove(from: index, down: down, in: buffer)
        }
        speechState = nil
        reservation = .none
        origin = nil
        micWanted = false
        self.standsAbove = standsAbove
        doorWidth = panel.width(for: text, style: sessionStyle)
        openedAt = clock.now()
        typedCharacters = 0; spokenWords = 0; spokenText = nil; backspaces = 0; modeSwitches = 0; pointerActs = 0
        firstKeyAt = nil; firstWordAt = nil; peakDb = nil; inputsHeard = []; listens = 0
        resetMicrophoneRecord()
        resetPointer()
        layoutTyper.reset()
        mode = .insert
        vim.startInsert(buffer)
        Log.info("draft", ["open": Draft.Door.clip.rawValue, "characters": text.count])
        render()
    }

    package func posture(door: Draft.Door) {
        guard isOpen else { open(door: door); return }
        guard !isLanding else { return }
        if self.door == .clip {
            if door == .speak {
                flash?("Keep has no microphone")
            }
            return
        }
        switch door {
        case .speak:
            micWanted = true
            if speechState == .denied, !microphoneGranted() {
                openSettings(Self.microphoneSettings)
            } else if !sessionStarted || speechState == .denied || (sessionSpoke && speechState?.asksAgain == true) {
                listenAgain()
            }
            if mode != .insert {
                setMode(.insert)
            } else {
                resumeIfWanted()
            }
        case .edit, .clip:
            micWanted = false
            pauseSpeech()
            settleGhostAsSeen()
        }
        render()
    }

    private func landGhost() {
        guard !buffer.ghost.isEmpty else { return }
        let ghost = buffer.ghost
        let before = SpokenState(buffer: buffer, vim: vim, settler: settler, lastSpoken: lastSpoken,
                                 handSinceSpeech: handSinceSpeech, spokenWords: spokenWords, settled: settled,
                                 reservation: reservation,
                                 anchor: reservation.anchor(for: session, now: clock.now(), count: buffer.count))
        settle(Heard(ghost))
        if ghostSession == session {
            ghostLanded = LandedGhost(session: session, text: ghost, before: before, after: buffer)
        }
    }

    private func settle(_ heard: Heard, overLanded landed: LandedGhost) {
        guard !heard.text.allSatisfy(\.isWhitespace) else { return }
        ghostLanded = nil
        let owed = Draft.Reserved.stillOwed(of: landed.text, after: heard)
        guard buffer == landed.after else {
            if let rest = Draft.Reserved.added(by: heard, to: landed.text) {
                settle(rest)
            }
            if !owed.isEmpty {
                ghostLanded = LandedGhost(session: landed.session, text: owed, before: landed.before, after: landed.after)
            }
            return
        }
        buffer = landed.before.buffer
        vim = landed.before.vim
        settler = landed.before.settler
        lastSpoken = landed.before.lastSpoken
        handSinceSpeech = landed.before.handSinceSpeech
        spokenWords = landed.before.spokenWords
        settled = landed.before.settled
        reservation = landed.before.anchor.map {
            Draft.Reservation.none.after(.pastEdit(at: $0, now: clock.now(), session: session))
        } ?? landed.before.reservation
        settle(heard)
        guard !owed.isEmpty else { return }
        if let anchor = landed.before.anchor {
            let end = anchor + buffer.count - landed.before.buffer.count
            reservation = reservation.after(.pastEdit(at: end, now: clock.now(), session: session))
        }
        buffer.showGhost(owed)
        landGhost()
    }

    private func settleGhostAsSeen() {
        guard !buffer.ghost.isEmpty else { return }
        let ghost = buffer.ghost
        let start = buffer.cursor
        buffer.settle(ghost)
        let text = buffer.slice(start ..< buffer.cursor)
        if ghostSession == session {
            reservation = reservation.after(.reserve(range: start ..< buffer.cursor, text: text,
                                                     base: buffer.characters, session: session))
        }
        vim.typed(text)
    }

    private func setMode(_ next: Draft.Mode) {
        if next == .normal {
            settleGhostAsSeen()
        }
        switch next {
        case .insert: vim.startInsert(buffer)
        case .normal: vim.leaveInsert(&buffer)
        }
        guard mode != next else { return }
        mode = next
        modeSwitches += 1
        if next == .normal {
            pauseSpeech()
        } else {
            resumeIfWanted()
        }
    }

    private struct Press {
        var range: Range<Int>
        var grain: Draft.Pointer.Grain
        var character: Int?
        var line = false
    }

    private var press: Press?
    private var grain = Draft.Pointer.Grain.character
    private var pressedUnit: Range<Int>?
    private var dragPoint: NSPoint?
    private var dragHit: Draft.Pointer.Hit?
    private var autoscroll: Timer?
    private var caretMoved = false

    static let autoscrollInterval: TimeInterval = 0.06

    private func resetPointer() {
        stopAutoscroll()
        press = nil
        grain = .character
        pressedUnit = nil
        dragPoint = nil
        dragHit = nil
        caretMoved = false
    }

    var autoscrolling: Bool {
        autoscroll != nil
    }

    func pointerDown(at point: NSPoint, clicks: Int, shift: Bool) {
        guard isOpen, !isLanding else { return }
        pointerActs += 1
        layoutTyper.reset()
        settleGhostAsSeen()
        handActed()
        panel.adoptVisibleWindow()
        render()
        let hit = panel.hit(atWindowPoint: point)
        if !shift {
            grain = Draft.Pointer.Grain(clicks: clicks)
        }
        var began = Press(range: hit.insertion ..< hit.insertion, grain: grain)
        let reached: Range<Int>? = {
            let current = sessionStyle == .standard ? buffer.selection : vim.selection(in: buffer)
            guard let unit = pressedUnit, let current,
                  current.lowerBound <= unit.lowerBound, unit.upperBound <= current.upperBound else { return current }
            return unit
        }()
        if sessionStyle == .standard {
            if shift {
                if grain == .character {
                    let held = buffer.anchor ?? buffer.cursor
                    began.range = held ..< held
                } else {
                    began.range = reached ?? buffer.cursor ..< buffer.cursor
                }
            } else {
                began.range = Draft.Pointer.range(at: hit, grain: grain, in: buffer)
            }
        } else if shift {
            if mode == .insert {
                began.range = buffer.cursor ..< buffer.cursor
            } else if grain == .character {
                if case let .visual(linewise) = vim.mode {
                    began.character = vim.visualAnchor
                    began.line = linewise
                } else {
                    began.character = buffer.cursor
                }
            } else {
                began.range = reached ?? buffer.cursor ..< buffer.cursor + 1
            }
        } else {
            began.range = Draft.Pointer.range(at: hit, grain: grain, in: buffer)
        }
        if !shift {
            pressedUnit = grain == .character ? nil : began.range
        }
        press = began
        dragHit = hit
        dragPoint = point
        if sessionStyle == .vim, !shift, grain == .character {
            vim.point(at: mode == .insert ? hit.insertion : hit.character, buffer: &buffer)
            matchSpeechToSelection()
        } else {
            extend(to: hit)
        }
        if mode == .insert {
            caretMoved = true
        }
        render()
    }

    func pointerDragged(to point: NSPoint) {
        guard isOpen, !isLanding, press != nil else { return }
        dragPoint = point
        if panel.edge(atWindowPoint: point) != nil, autoscroll != nil {
            return
        }
        let hit = panel.hit(atWindowPoint: point)
        dragHit = hit
        extend(to: hit)
        render()
        if panel.edge(atWindowPoint: point) != nil {
            startAutoscroll()
        } else {
            stopAutoscroll()
        }
    }

    func pointerUp() {
        press = nil
        dragPoint = nil
        dragHit = nil
        stopAutoscroll()
    }

    private func extend(to hit: Draft.Pointer.Hit) {
        guard let press else { return }
        if sessionStyle == .standard {
            let s = Draft.Pointer.selection(press: press.range, to: hit, grain: press.grain, in: buffer)
            buffer.select(anchor: s.anchor, cursor: s.head)
            return
        }
        let line = press.line || press.grain == .line
        if let held = press.character {
            let last = max(0, buffer.count - 1)
            leaveInsertForPointer()
            vim.visual(anchor: held, cursor: min(hit.character, last), line: line, buffer: &buffer)
            matchSpeechToSelection()
            return
        }
        let s = Draft.Pointer.selection(press: press.range, to: hit, grain: press.grain, in: buffer)
        guard let span = Draft.Pointer.visualSpan(anchor: s.anchor, head: s.head) else {
            if case .visual = vim.mode {
                vim.point(at: hit.character, buffer: &buffer)
            }
            matchSpeechToSelection()
            return
        }
        leaveInsertForPointer()
        vim.visual(anchor: span.anchor, cursor: span.cursor, line: line, buffer: &buffer)
        matchSpeechToSelection()
    }

    private func leaveInsertForPointer() {
        if mode == .insert {
            setMode(.normal)
        }
    }

    private func startAutoscroll() {
        guard autoscroll == nil else { return }
        let timer = Timer(timeInterval: Self.autoscrollInterval, repeats: true) { [weak self] _ in
            self?.autoscrollStep()
        }
        RunLoop.main.add(timer, forMode: .common)
        autoscroll = timer
    }

    private func stopAutoscroll() {
        autoscroll?.invalidate()
        autoscroll = nil
    }

    func autoscrollStep() {
        guard isOpen, !isLanding, press != nil, let point = dragPoint,
              let edge = panel.edge(atWindowPoint: point), let from = dragHit
        else {
            stopAutoscroll()
            return
        }
        guard buffer.ghost.isEmpty else { return }
        let down = edge == .below
        let index = panel.visualMove(from: from.character, down: down, in: buffer)
            ?? (down ? buffer.count : 0)
        let hit = Draft.Pointer.Hit(at: index)
        dragHit = hit
        extend(to: hit)
        render()
    }

    private func markCaretBoundary() {
        guard caretMoved else { return }
        caretMoved = false
        vim.markInsertBoundary(buffer)
    }

    func selectInput(_ name: String?) {
        inputDevice = name
        chooseInput?(name)
        refreshInputs()
        guard isOpen, !isLanding, sessionStarted else { render(); return }
        speechState = nil
        inputName = nil
        listenAgain(evenMuted: true)
        render()
    }

    private func refreshInputs() {
        enumerateInputs { [weak self] names, system in
            guard let self, isOpen else { return }
            inputs = names
            systemInputName = system
            render()
        }
    }

    package var sounds = true
    private var peakDb: Double?
    private var voiceSeconds: TimeInterval = 0
    private var lastLevelAt: Date?
    static let levelStep: TimeInterval = 0.25
    private var micWasPaused = false
    private var pausedSince: Date?
    static let pauseNote: TimeInterval = 1
    private var lastStartFailure: String?
    private(set) var inputClassName: String?
    var classifyInput: @Sendable (String) -> String? = { AudioInput.transportClass(named: $0) }
    private static let classQueue = DispatchQueue(label: "lodestar.draft.input-class", qos: .utility)
    static var silenceNoteSeconds: TimeInterval {
        Draft.Lifecycle.silenceSeconds
    }

    private var hearsNothing: Bool {
        if case let .listening(take) = mic {
            return take.silent
        }
        return false
    }

    static var retrySeconds: [TimeInterval] {
        Draft.Lifecycle.retrySeconds
    }

    private var retrying: Bool {
        retries > 0 && micWanted && speechState?.retries == true
    }

    private func notePause() {
        if pausedSince == nil {
            pausedSince = clock.now()
        }
    }

    private func noteResume() {
        guard let since = pausedSince else { return }
        pausedSince = nil
        if clock.now().timeIntervalSince(since) >= Self.pauseNote {
            micWasPaused = true
        }
    }

    private func resetMicrophoneRecord() {
        voiceSeconds = 0; lastLevelAt = nil; micWasPaused = false; pausedSince = nil
        lastStartFailure = nil; inputClassName = nil
    }

    private func classify(_ input: String) {
        let ending = endings
        let classify = classifyInput
        Self.classQueue.async { [weak self] in
            let kind = classify(input)
            DispatchQueue.main.async {
                guard let self, self.endings == ending else { return }
                self.inputClassName = kind
            }
        }
    }

    private func startListening() {
        guard speech.isAvailable else {
            Log.info("draft", ["speech": "unavailable on this machine"])
            speechState = .unavailable
            return
        }
        wasWarm = AVCaptureDevicePermission.granted
        session += 1
        let mine = session
        reservation = reservation.after(.sessionBegan(mine))
        if sessionStarted || isRestarting {
            Log.error("draft", ["speech": "a session was asked for over a running one", "listens": listens])
        }
        send(.asked(session: mine))
        onListen?()
        if listens == 0 {
            journal?.begin(app: frontmost()?.name, at: clock.now())
        }
        settler.reset()
        run = nil
        lastPhraseEnd = nil
        lastPhraseStart = nil
        earNext = nil
        backgroundNext = nil
        lastSpoken = nil
        handSinceSpeech = false
        resetIntent()
        settler.codeNames = nil
        if let destination = frontmost(), let root = codeRepository(destination) {
            readCodeNames(root) { [weak self] index in
                guard let self, session == mine else { return }
                settler.codeNames = index
            }
        }
        listens += 1
        speech.listen(input: inputDevice, onState: { [weak self] state in
            guard let self, isOpen, session == mine else { return }
            let was = speechState
            let listenedBefore = mic?.take?.listened ?? false
            speechState = state
            if case let .failed(why) = state {
                lastStartFailure = why
            }
            if state == .wedged {
                lastStartFailure = "the audio system is not answering"
            }
            send(.said(Self.said(state), session: mine))
            if state == .wedged, was != .wedged {
                Log.error("draft", ["speech": "audio is wedged, not asking again on a timer",
                                    "retries": self.retries, "listens": self.listens])
            }
            if case let .listening(input) = state {
                let first = !listenedBefore && (mic?.take?.listened ?? false)
                inputName = input
                if let input {
                    inputsHeard.insert(input)
                    classify(input)
                }
                playback?.dictationBegan(input: input ?? inputDevice)
                if first {
                    observations?.latency(surface: "draft-listen",
                                          seconds: clock.now().timeIntervalSince(openedAt))
                }
                micRunning = mode != .normal && micWanted
                if !micRunning {
                    notePause()
                    speech.pause()
                }
            }
            render()
        }, onLevel: { [weak self] level, db in
            guard let self, isOpen, session == mine else { return }
            self.level = level
            if db.isFinite {
                peakDb = max(peakDb ?? db, db)
            }
            let now = clock.now()
            if level > Self.voiceFloor {
                lastVoiceAt = now
                if let before = lastLevelAt {
                    voiceSeconds += min(max(0, now.timeIntervalSince(before)), Self.levelStep)
                }
            }
            lastLevelAt = now
            panel.setLevel(level)
        }, onAlive: { [weak self] in
            guard let self, isOpen, session == mine else { return }
            let heardBefore = heardAlive
            let silentBefore = hearsNothing
            send(.alive(session: mine))
            guard !heardBefore, heardAlive else { return }
            Log.info("draft", ["microphone": "alive"])
            if sounds, micWanted {
                Sounds.play(.listening)
            }
            if silentBefore {
                render()
            }
        }, onVolatile: { [weak self] text in
            if let self, isOpen, session == mine {
                send(.delivered(session: mine))
            }
            guard let self, isOpen, session == mine, mode == .insert, micWanted,
                  !self.reservation.isReserved,
                  buffer.selection == nil else { return }
            if firstWordAt == nil {
                firstWordAt = clock.now()
                observations?.latency(surface: "draft-first-word",
                                      seconds: firstWordAt!.timeIntervalSince(openedAt))
            }
            buffer.showGhost(text)
            ghostSession = mine
            onActivity?()
            render()
        }, onSettled: { [weak self] heard in
            guard let self else { return }
            if let leaving = departing[mine] {
                leaving.copy.take(heard); return
            }
            guard isOpen, session == mine else { return }
            send(.delivered(session: mine))
            if let landed = ghostLanded, landed.session == mine {
                settle(heard, overLanded: landed)
                return
            }
            settle(heard)
        })
    }

    private static func said(_ state: SpeechState) -> Draft.Lifecycle.Said {
        switch state {
        case .listening: .listening
        case .wedged: .wedged
        case .failed where state.retries: .failed
        case .failed, .denied, .unavailable: .refused
        case .preparing, .paused: .other
        }
    }

    private func listenAgain(evenMuted: Bool = false) {
        guard !isRestarting else { return }
        guard sessionStarted else { startListening(); return }
        let mine = session
        send(.restart(session: mine, evenMuted: evenMuted))
        speech.stop { [weak self] in self?.restartStopped(mine) }
    }

    private func restartStopped(_ mine: Int) {
        departing[mine]?.keep()
        switch lifecycle.state {
        case let .open(_, _, .restarting(take, _, _)) where take.session == mine:
            send(.restarted(session: mine))
        case let .landing(.stopping, draft, _) where session == mine:
            landGhost()
            send(.stopped(draft: draft))
        default:
            break
        }
    }

    var buildMatcher: (@escaping () -> NameMatcher?, @escaping (NameMatcher?) -> Void) -> Void = { build, done in
        DispatchQueue.global(qos: .utility).async {
            let matcher = build()
            DispatchQueue.main.async { done(matcher) }
        }
    }

    private func rebuildMatcher() {
        let words = words
        buildMatcher({
            words.isEmpty ? nil : NameMatcher(
                terms: words.map { NameMatcher.Term($0) }, pronouncer: DictationLexicon.pronouncer,
                isCommon: { CommonWords.isCommon($0) }, isFrequent: { CommonWords.isFrequent($0) },
            )
        }, { [weak self] matcher in
            guard let self, self.words == words else { return }
            settler.matcher = matcher
        })
    }

    private func landing(_ heard: Heard, at point: Int) -> Draft.Settler.Landing {
        let before = buffer.slice(max(0, point - 200) ..< point)
        let reachBack = lastSpoken.map { last in
            !handSinceSpeech && last.range.upperBound <= point
                && buffer.slice(last.range) == last.text
                && buffer.slice(last.range.upperBound ..< point).allSatisfy(\.isWhitespace)
        } ?? false
        let landing = settler.land(heard, after: before, typedBetween: handSinceSpeech, canReachBack: reachBack)
        settled.names += landing.names
        if !landing.terms.isEmpty {
            onNamesUsed(landing.terms)
        }
        settled.ellipses += landing.ellipses
        settled.joins += landing.joins
        settled.fillers += landing.fillers
        settled.corrections += landing.corrections
        return landing
    }

    private func applyBefore(_ change: Draft.Settler.Landing.Before, at point: Int) -> Int {
        buffer.applyBefore(change, at: point)
    }

    private func settle(_ heard: Heard, beyondEdit: Bool = false) {
        learnFromTheHand()
        let writing = mode == .insert && micWanted
        let reserved = reservation.reserved(for: session)
        if micWanted, listening, reserved == nil, !beyondEdit,
           let range = vim.selection(in: buffer), !heard.text.trimmingCharacters(in: .whitespaces).isEmpty
        {
            settler.handInterrupted()
            let repaired = settler.land(heard, after: "", canReachBack: false).text
            spokenWords += repaired.split(whereSeparator: \.isWhitespace).count
            if firstWordAt == nil {
                firstWordAt = clock.now()
            }
            onActivity?()
            spendReservation()
            lastSpoken = nil
            run = nil
            vim.speakOver(range, with: repaired, buffer: &buffer)
            if press != nil {
                pointerUp()
            }
            setMode(.insert)
            render()
            return
        }
        if let standing = reserved, buffer.slice(standing.range) != standing.text {
            buffer.clearGhost()
            spendReservation()
            if writing, let rest = Draft.Reserved.remainder(of: heard, after: standing.text) {
                let end = Draft.Reserved.end(of: standing.range, was: standing.base, now: buffer.characters)
                Log.info("draft", ["speech": "final kept past the edit", "words": rest.text.split(whereSeparator: \.isWhitespace).count])
                reservation = reservation.after(.pastEdit(at: end, now: clock.now(), session: session))
                settle(rest, beyondEdit: true)
                return
            }
            Log.info("draft", ["speech": "final dropped", "reason": "reserved words were edited"])
            render()
            return
        }
        if let standing = reserved, buffer.slice(standing.range) == standing.text {
            let landing = landing(heard, at: standing.range.lowerBound)
            journal?.heard(heard, landed: landing.text, at: clock.now())
            spokenWords += landing.text.split(whereSeparator: \.isWhitespace).count
            let cursor = buffer.cursor
            var range = standing.range
            let shift = applyBefore(landing.before, at: range.lowerBound)
            range = (range.lowerBound + shift) ..< (range.upperBound + shift)
            let lead = Draft.separator(after: buffer.characters[..<range.lowerBound], before: landing.text)
            let replacement = lead + landing.text
            buffer.replace(range, with: replacement)
            let delta = replacement.count - range.count
            let moved = cursor + shift
            if moved <= range.lowerBound {
                buffer.setCursor(moved)
            } else if moved >= range.upperBound {
                buffer.setCursor(moved + delta)
            } else {
                buffer.setCursor(range.lowerBound + replacement.count)
            }
            if mode == .normal {
                vim.enterNormal(&buffer)
            }
            spendReservation()
            lastSpoken = (range.lowerBound ..< (range.lowerBound + replacement.count), replacement)
            noteSpeech(endingAt: range.lowerBound + replacement.count)
            handSinceSpeech = false
            if let landed = lastSpoken {
                rehear(heard, landed: landed)
                wantIntent(from: landed.range.lowerBound, handActed: true)
            }
        } else if writing {
            let handActed = handSinceSpeech
            if firstWordAt == nil {
                firstWordAt = clock.now()
            }
            onActivity?()
            vim.markInsertBoundary(buffer)
            let anchor = reservation.anchor(for: session, now: clock.now(), count: buffer.count)
            var resume = buffer.cursor
            var point = anchor ?? buffer.cursor
            let cursorAfterPoint = resume >= point
            let landing = landing(heard, at: point)
            journal?.heard(heard, landed: landing.text, at: clock.now())
            spokenWords += landing.text.split(whereSeparator: \.isWhitespace).count
            if landing.replacesLast, let last = lastSpoken {
                let removed = point - last.range.lowerBound
                buffer.replace(last.range.lowerBound ..< point, with: "")
                if resume >= point {
                    resume -= removed
                }
                point = last.range.lowerBound
            } else {
                let shift = applyBefore(landing.before, at: point)
                if resume >= point {
                    resume += shift
                }
                point += shift
            }
            buffer.setCursor(point)
            let start = buffer.cursor
            let before = buffer.count
            buffer.settle(landing.text, isOrdinary: { CommonWords.isCommon($0) })
            var grew = buffer.count - before
            vim.typed(buffer.slice(buffer.cursor - grew ..< buffer.cursor))
            lastSpoken = (start ..< buffer.cursor, buffer.slice(start ..< buffer.cursor))
            noteSpeech(endingAt: buffer.cursor)
            if anchor == nil, let landed = lastSpoken {
                rehear(heard, landed: landed)
                wantIntent(from: landed.range.lowerBound, handActed: handActed)
            }
            if anchor != nil {
                let at = buffer.cursor
                if at < buffer.count, !buffer.characters[at].isWhitespace {
                    buffer.replace(at ..< at, with: " ")
                    grew += 1
                }
                buffer.setCursor(min(buffer.count, cursorAfterPoint ? resume + grew : resume))
                lastSpoken = nil
            }
            handSinceSpeech = false
            spendReservation()
        } else {
            buffer.clearGhost()
            spendReservation()
        }
        render()
    }

    private var micRunning = false

    private func spendReservation() {
        reservation = reservation.after(.landed(session: session))
    }

    private func rewrote(_ range: Range<Int>, with text: String) {
        reservation = reservation.after(.rewrote(range, with: Array(text)))
    }

    private func pauseSpeech() {
        guard listening else { return }
        micRunning = false
        notePause()
        speech.pause()
    }

    private func resumeIfWanted() {
        guard listening, micWanted, mode == .insert || vim.selection(in: buffer) != nil else { return }
        micRunning = true
        noteResume()
        speech.resume()
    }

    private func matchSpeechToSelection() {
        guard isOpen, micWanted, listening, mode != .insert else { return }
        let wanted = vim.selection(in: buffer) != nil
        guard wanted != micRunning else { return }
        if wanted {
            resumeIfWanted()
        } else {
            pauseSpeech()
        }
    }

    static let keypadEnter: Int64 = 76

    package func handleUnnamedKey(_ keycode: Int64, shift: Bool, option: Bool) -> Bool {
        let enters = keycode == Self.keypadEnter
        guard enters || isLanding || layoutTyper.types(keycode: keycode, shift: shift, option: option) else { return false }
        return handleKey(enters ? "return" : "", shift: shift, command: false, option: option, control: false, keycode: keycode)
    }

    package func handleKey(_ key: String, shift: Bool, command: Bool, option: Bool, control: Bool,
                           keycode: Int64? = nil, repeating: Bool = false) -> Bool
    {
        guard isOpen else { return false }
        if case let .landing(stage, draft, _) = lifecycle.state {
            if key == "return", !shift, !repeating, !command, !option, !control,
               [.stopping, .ears, .intent].contains(stage)
            {
                landGhost()
                Log.info("draft", ["commit": "landed by a second return"])
                send(.landNow(draft: draft))
            }
            return true
        }
        pasteRefused = false
        grain = .character
        pressedUnit = nil
        if press != nil {
            pointerUp()
        }
        if sessionStyle == .standard, mode == .insert, !control {
            if shift {
                settleGhostAsSeen()
            }
            if Draft.Standard.move(key, shift: shift, option: option, command: command, lines: eyeLines, in: &buffer) {
                handActed()
                caretMoved = true
                render()
                return true
            }
        }
        if command {
            layoutTyper.reset()
            if mode == .normal, let keys = Self.normalModeChord(key, shift: shift) {
                handActed()
                for k in keys {
                    _ = vim.key(k, buffer: &buffer, pasteboard: pasteboardForDraft)
                }
                render()
                return true
            }
            switch key {
            case "delete":
                if mode == .insert {
                    handActed()
                    settleGhostAsSeen()
                    markSelectionStep(); buffer.deleteToVisualLineStart(panelLines); backspaces += 1
                }
                render(); return true
            case "left":
                buffer.moveVisualLineStart(eyeLines); caretMoved = mode == .insert || caretMoved; render(); return true
            case "right":
                buffer.moveVisualLineEnd(eyeLines); caretMoved = mode == .insert || caretMoved; render(); return true
            case "v":
                handActed()
                if mode == .normal {
                    let effects = vim.key(.char("p"), buffer: &buffer, pasteboard: pasteboardForDraft)
                    for case let .flash(text) in effects {
                        flashPasteVerdict(text)
                    }
                } else if let text = pasteboardForDraft() {
                    settleGhostAsSeen()
                    markSelectionStep()
                    buffer.type(text); vim.typed(text); typedCharacters += text.count
                } else if pasteRefused {
                    flashPasteVerdict("")
                }
                render()
                return true
            case "c":
                if buffer.text.isEmpty {
                    flash?("Nothing to copy")
                } else if let selection = vim.selection(in: buffer) {
                    writePasteboard(buffer.slice(selection)); flash?("⌂ copied")
                } else {
                    writePasteboard(buffer.text); flash?("⌂ draft copied")
                }
                return true
            case "z":
                handActed()
                settleGhostAsSeen()
                let effects = vim.undoInsertRun(&buffer, redo: shift)
                for case let .flash(text) in effects {
                    flash?(text)
                }
                render()
                return true
            case "a":
                if sessionStyle == .standard {
                    settleGhostAsSeen()
                    buffer.selectAll()
                    render()
                    return true
                }
                setMode(.normal)
                for k in [Vim.Key.char("g"), .char("g"), .char("V"), .char("G")] {
                    _ = vim.key(k, buffer: &buffer, pasteboard: pasteboardForDraft)
                }
                render()
                return true
            case "x":
                guard let selection = vim.selection(in: buffer), !selection.isEmpty else {
                    flash?("Nothing selected. ⌘A selects all")
                    return true
                }
                handActed()
                writePasteboard(buffer.slice(selection))
                if case .visual = vim.mode {
                    vim.cutSelection(&buffer)
                } else {
                    markSelectionStep()
                    buffer.deleteSelection()
                }
                render()
                return true
            default:
                return false
            }
        }
        if firstKeyAt == nil, Keys.character(for: key, shift: shift) != nil {
            firstKeyAt = clock.now()
        }
        switch mode {
        case .insert: return insertKey(key, shift: shift, option: option, control: control, keycode: keycode)
        case .normal: return normalKey(key, shift: shift, option: option, control: control, keycode: keycode)
        }
    }

    private static func normalModeChord(_ key: String, shift: Bool) -> [Vim.Key]? {
        switch key {
        case "z": shift ? [.control("r")] : [.char("u")]
        case "a": [.char("g"), .char("g"), .char("V"), .char("G")]
        case "left": [.char("0")]
        case "right": [.char("$")]
        case "delete": [.char("d"), .char("0")]
        default: nil
        }
    }

    private func handActed() {
        revised = []
        if handBaseline == nil {
            handBaseline = buffer.text
        }
        handSinceSpeech = true
        run = nil
        settler.handInterrupted()
    }

    private var panelLines: Draft.Lines {
        Draft.Lines(
            move: { [weak self] buffer, index, down in self?.panel.caretMove(from: index, down: down, in: buffer) },
            bounds: { [weak self] buffer, index in self?.panel.lineBounds(containing: index, in: buffer) },
        )
    }

    private var eyeLines: Draft.Lines? {
        panelLines
    }

    private func markSelectionStep() {
        if resultStepOpen {
            resultStepOpen = false
            vim.markInsertBoundary(buffer)
        }
        markCaretBoundary()
        if buffer.selection != nil {
            vim.markInsertBoundary(buffer)
        }
    }

    private func insertKey(_ key: String, shift: Bool, option: Bool, control: Bool, keycode: Int64?) -> Bool {
        handActed()
        if control || (!key.isEmpty && Keys.character(for: key, shift: false) == nil) {
            layoutTyper.reset()
        }
        let moves = ["escape", "left", "right", "up", "down", "home", "end", "pageup", "pagedown"]
        let editingControl = control && ["h", "w", "u", "k", "d"].contains(key)
        let editingKey = !control && !moves.contains(key) && !(key == "return" && !shift)
        if editingControl || editingKey {
            markSelectionStep()
            if !buffer.ghost.isEmpty {
                settleGhostAsSeen()
            } else if reservation.isNone, micWanted, listening,
                      let heard = lastVoiceAt,
                      clock.now().timeIntervalSince(heard) <= Self.voiceRecencySeconds
            {
                reservation = reservation.after(.cutIn(at: buffer.cursor, now: clock.now(), session: session))
            }
        }
        if control {
            switch key {
            case "a": buffer.moveVisualLineStart(eyeLines); caretMoved = true
            case "e": buffer.moveVisualLineEnd(eyeLines); caretMoved = true
            case "f": buffer.moveRight(); caretMoved = true
            case "b": buffer.moveLeft(); caretMoved = true
            case "n": buffer.moveVisualDown(eyeLines); caretMoved = true
            case "p": buffer.moveVisualUp(eyeLines); caretMoved = true
            case "d": buffer.deleteForward()
            case "h":
                backspaces += 1
                let before = buffer.count
                buffer.deleteBackward()
                for _ in 0 ..< (before - buffer.count) {
                    vim.insertBackspace()
                }
            case "w":
                backspaces += 1
                let before = buffer.count
                buffer.deleteWordBackward()
                for _ in 0 ..< (before - buffer.count) {
                    vim.insertBackspace()
                }
            case "u":
                backspaces += 1
                let before = buffer.count
                buffer.deleteToLineStart()
                for _ in 0 ..< (before - buffer.count) {
                    vim.insertBackspace()
                }
            case "k":
                buffer.deleteToLineEnd()
            default: return true
            }
            render()
            return true
        }
        switch key {
        case "escape":
            if sessionStyle == .standard {
                cancel(reason: "escape"); return true
            }
            setMode(.normal)
        case "return":
            if shift {
                buffer.newline(); vim.typed("\n"); typedCharacters += 1
            } else {
                commit(); return true
            }
        case "delete":
            backspaces += 1
            let before = buffer.count
            if option {
                buffer.deleteWordBackward()
            } else {
                buffer.backspace()
            }
            for _ in 0 ..< (before - buffer.count) {
                vim.insertBackspace()
            }
        case "forwarddelete":
            buffer.deleteForward()
        case "left":
            if option {
                buffer.moveWordLeft()
            } else {
                buffer.moveLeft()
            }
            caretMoved = true
        case "right":
            if option {
                buffer.moveWordRight()
            } else {
                buffer.moveRight()
            }
            caretMoved = true
        case "up":
            buffer.moveVisualUp(eyeLines)
            caretMoved = true
        case "down":
            buffer.moveVisualDown(eyeLines)
            caretMoved = true
        case "tab":
            buffer.type("\t"); vim.typed("\t"); typedCharacters += 1
        default:
            var typed = Keys.character(for: key, shift: shift) ?? ""
            guard !control, !typed.isEmpty || keycode != nil else { return true }
            if let keycode, let laid = layoutTyper.type(keycode: keycode, shift: shift, option: option, named: !key.isEmpty) {
                guard !laid.isEmpty else { render(); return true }
                typed = laid
            }
            guard !typed.isEmpty else { render(); return true }
            vim.typed(buffer.type(typed, joining: true))
            typedCharacters += 1
        }
        render()
        return true
    }

    private func normalKey(_ key: String, shift: Bool, option _: Bool, control: Bool, keycode: Int64?) -> Bool {
        handActed()
        if key == "return" {
            commit(); return true
        }
        let vimKey: Vim.Key
        switch key {
        case "escape": vimKey = .escape
        case "delete": vimKey = .delete
        case "left": vimKey = .left
        case "right": vimKey = .right
        case "up": vimKey = .up
        case "down": vimKey = .down
        default:
            let laid = key.isEmpty ? keycode.flatMap { layoutTyper.type(keycode: $0, shift: shift, option: false, named: false) } : nil
            guard let typed = Keys.character(for: key, shift: shift) ?? laid, let c = typed.first else { return true }
            vimKey = control ? .control(c) : .char(c)
        }
        if editorMarks.isEmpty {
            vim.spellMarks = []
        } else {
            let needsSpellMarks = switch vimKey {
            case .char("["), .char("]"), .char("z"), .char("s"), .char("="), .char("g"): true
            default: false
            }
            if needsSpellMarks {
                let offsets = Draft.UTF16Offsets(buffer.characters)
                vim.spellMarks = editorMarks.compactMap { mark -> Range<Int>? in
                    guard mark.location >= 0, mark.location + mark.length <= offsets.total else { return nil }
                    let lower = offsets.character(atUTF16: mark.location)
                    let upper = offsets.character(atUTF16: mark.location + mark.length)
                    return lower <= upper ? (lower ..< upper) : nil
                }
            }
        }
        let marksAtKey = editorMarks
        let effects = vim.key(vimKey, buffer: &buffer, pasteboard: pasteboardForDraft)
        for effect in effects {
            switch effect {
            case .enterInsert:
                setMode(.insert)
            case let .yank(text):
                writePasteboard(text)
                flash?("⌂ copied")
            case let .flash(text):
                flashPasteVerdict(text)
            case let .spellFix(index), let .spellKeep(index):
                if marksAtKey.indices.contains(index) {
                    var keep = false
                    if case .spellKeep = effect {
                        keep = true
                    }
                    onSpellKey?(marksAtKey[index], keep)
                }
            case let .view(whole):
                expanded = whole
            case .unhandled:
                if vimKey == .escape {
                    cancel(reason: "escape"); return true
                }
            }
        }
        matchSpeechToSelection()
        render()
        return true
    }

    package func releaseHold() {
        guard isOpen, !isLanding, door == .speak else { return }
        if buffer.text.isEmpty, buffer.ghost.isEmpty, speechUnavailable {
            return
        }
        commit()
    }

    private var speechUnavailable: Bool {
        switch speechState {
        case .denied, .unavailable, .failed, .wedged: true
        case .preparing, .listening, .paused, nil: false
        }
    }

    package func commit() {
        guard case let .open(_, draft, _) = lifecycle.state else { return }
        if clipOrigin != nil {
            send(.end(draft: draft))
            landClip(exit: "return", commit: true)
            return
        }
        let showing = DispatchWorkItem { [weak self] in
            guard let self, isLanding else { return }
            finishing = true
            render()
        }
        finishingWork = showing
        clock.after(Self.finishingShownSeconds, showing)
        let writing = mode == .insert && micWanted
        let restarting = isRestarting && writing
        let stopping = sessionOwesWords && writing
        send(.commit(draft: draft))
        if restarting {
            return
        }
        if stopping {
            speech.stop { [weak self] in
                guard let self, case .landing(.stopping, draft, _) = self.lifecycle.state else { return }
                landGhost()
                send(.stopped(draft: draft))
            }
        } else {
            if sessionStarted {
                speech.stop {}
            }
            if !listening {
                landGhost()
            }
            send(.stopped(draft: draft))
        }
    }

    private func micEntered(_ mic: Draft.Lifecycle.Mic, from was: Draft.Lifecycle.Mic, by event: Draft.Lifecycle.Event) {
        switch (mic, event) {
        case (.off, .restarted):
            guard case let .restarting(_, evenMuted, _) = was, micWanted || evenMuted else { return render() }
            startListening()
            render()
        case (.resting, .unanswered):
            Log.info("draft", ["speech": "no listening state", "seconds": Int(Self.listenWatchdogSeconds)])
            speechState = .failed("the microphone did not start")
            lastStartFailure = "the microphone did not start"
            speech.stop {}
            Log.info("draft", ["speech": "retry scheduled", "seconds": Draft.Lifecycle.retryWait(attempt: mic.attempt)])
            render()
        case let (.listening(take), .unheard) where take.silent:
            Log.info("draft", ["microphone": "hearing nothing", "input": inputName ?? "unknown",
                               "seconds": Int(Self.silenceNoteSeconds)])
            render()
        case (.failed, .said):
            Log.info("draft", ["speech": "retry scheduled", "seconds": Draft.Lifecycle.retryWait(attempt: mic.attempt)])
        case (.stalled, .retryDue), (.off, .retryDue):
            guard micWanted else { return render() }
            Log.info("draft", ["speech": "trying the microphone again", "attempt": mic.attempt])
            listenAgain()
        default:
            break
        }
    }

    private func send(_ event: Draft.Lifecycle.Event) {
        let from = lifecycle.state
        let step = Draft.Lifecycle.transition(from: from, on: event)
        lifecycle.send(event)
        guard case let .to(next, timeout) = step else { return }
        if Draft.Lifecycle.keepsWait(from: from, to: next, on: event) {
            return entered(next, from: from, by: event)
        }
        lifecycleWait?.cancel()
        lifecycleWait = nil
        if let timeout {
            let wait = DispatchWorkItem { [weak self] in self?.send(timeout.event) }
            lifecycleWait = wait
            let parts = timeout.after.components
            clock.after(Double(parts.seconds) + Double(parts.attoseconds) / 1e18, wait)
        }
        entered(next, from: from, by: event)
    }

    private func entered(_ state: Draft.Lifecycle.State, from: Draft.Lifecycle.State, by event: Draft.Lifecycle.Event) {
        if case let .open(_, _, mic) = state, case let .open(_, _, was) = from {
            return micEntered(mic, from: was, by: event)
        }
        guard case let .landing(stage, draft, _) = state else { return }
        switch stage {
        case .stopping, .closing:
            break
        case .ears:
            if case .timedOut(.stopping, _) = event {
                Log.info("draft", ["commit": "landed by backstop", "ghost": !buffer.ghost.isEmpty])
                landGhost()
            }
            if earPending == 0 {
                send(.earsHeard(draft: draft))
            }
        case .intent:
            guard intentInFlight else { return send(.intentAnswered(draft: draft)) }
            if let median = Self.median(intentTimes) {
                let elapsed = intentSentAt.map { clock.now().timeIntervalSince($0) } ?? 0
                if median - elapsed > Self.intentWaitSeconds {
                    Log.info("draft", ["intent wait": "skipped", "median ms": Int(median * 1000),
                                       "elapsed ms": Int(elapsed * 1000)])
                    send(.intentAnswered(draft: draft))
                }
            }
        case .probing:
            land(draft: draft)
        }
        if stage == .closing, let landing = pendingLanding {
            pendingLanding = nil
            var target: Draft.Target?
            if case let .probed(answer, _) = event {
                target = answer
            }
            if case .timedOut = event {
                target = .unknown
            }
            finishLanding(text: landing.text, destination: landing.destination, ending: landing.ending, target: target)
        }
    }

    private func rehear(_ heard: Heard, landed: (range: Range<Int>, text: String)) {
        guard let start = heard.start, let end = heard.end, end > start else { return }
        if let current = run, current.start <= landed.range.lowerBound, end - current.time <= Self.runSeconds {
            run = (current.start, current.time, landed.range.upperBound, end, heard)
        } else {
            let wentOn = run.map { $0.start <= landed.range.lowerBound } ?? false
            run = (landed.range.lowerBound, start, landed.range.upperBound, end, heard)
            runFrom = Self.audioStart(of: start, after: lastPhraseEnd)
            runContext = nil
            if wentOn, let before = lastPhraseStart, let ended = lastPhraseEnd, ended <= start,
               start - ended <= Self.seamContextPause
            {
                runContext = max(before, ended - Self.seamContextSeconds)
            }
        }
        lastPhraseStart = start
        lastPhraseEnd = end
        backgroundGeneration += 1
        backgroundNext = nil
        if let ear, ear.isLoaded {
            hearRun(with: ear)
        } else {
            hearRunBehind()
        }
    }

    package func earLoaded() {
        guard isOpen, sessionStarted, run != nil else { return }
        if let ear, ear.isLoaded {
            if earPending == 0 {
                hearRun(with: ear)
            }
        } else {
            hearRunBehind()
        }
    }

    private func hearRun(with ear: SettlingEar) {
        guard let job = runJob(for: ear, generation: earGeneration + 1) else { return }
        earGeneration += 1
        if earRunning {
            earNext = job
        } else {
            launch(job)
        }
    }

    private func runJob(for ear: SettlingEar, generation: Int) -> EarJob? {
        guard let run, run.upper <= buffer.count else { return nil }
        let range = run.start ..< run.upper
        let whole = (range: range, text: buffer.slice(range))
        let samples = speech.held.slice(from: runContext ?? runFrom, to: run.end + 0.3)
        guard samples.count >= 8000 else { return nil }
        return EarJob(ear: ear, samples: samples, context: earContext, apple: run.heard, landed: whole,
                      session: session, generation: generation, acrossSeam: runContext != nil)
    }

    private func hearRunBehind() {
        guard !isLanding, let ear = backgroundEar, ear.isLoaded,
              let job = runJob(for: ear, generation: backgroundGeneration + 1) else { return }
        backgroundGeneration += 1
        if backgroundRunning {
            backgroundNext = job
        } else {
            launchBehind(job)
        }
    }

    private func launch(_ job: EarJob) {
        earRunning = true
        Task(priority: .medium) { [weak self] in
            let began = ContinuousClock.now
            let again = try? await job.ear.transcribe(job.samples, context: job.context)
            let seconds = began.secondsElapsed
            await MainActor.run { [weak self] in
                self?.earHeard(again, job: job, seconds: seconds)
            }
        }
    }

    private func launchBehind(_ job: EarJob) {
        backgroundRunning = true
        Task(priority: .utility) { [weak self] in
            let began = ContinuousClock.now
            let again = try? await job.ear.transcribe(job.samples, context: job.context)
            let seconds = began.secondsElapsed
            await MainActor.run { [weak self] in
                self?.heardBehind(again, job: job, seconds: seconds)
            }
        }
    }

    private func earHeard(_ again: Heard?, job: EarJob, seconds: Double) {
        earRunning = false
        let newest = job.generation == earGeneration
        defer {
            if let next = earNext {
                earNext = nil
                if isOpen, next.session == session {
                    launch(next)
                }
            }
            if earPending == 0 {
                if newest, isOpen, job.session == session {
                    hearRunBehind()
                }
                startIntentIfReady()
                if case let .landing(.ears, draft, _) = lifecycle.state {
                    send(.earsHeard(draft: draft))
                }
                render()
            }
        }
        guard newest else { return }
        apply(again, job: job, seconds: seconds)
    }

    private func heardBehind(_ again: Heard?, job: EarJob, seconds: Double) {
        backgroundRunning = false
        defer {
            if let next = backgroundNext {
                backgroundNext = nil
                if isOpen, next.session == session {
                    launchBehind(next)
                }
            }
            if backgroundPending == 0 {
                startIntentIfReady()
                render()
            }
        }
        guard job.generation == backgroundGeneration, earPending == 0 else { return }
        apply(again, job: job, seconds: seconds)
    }

    private func apply(_ again: Heard?, job: EarJob, seconds: Double) {
        let landed = job.landed
        guard session == job.session, isOpen, let again, landed.range.upperBound <= buffer.count,
              buffer.slice(landed.range) == landed.text else { return }
        if job.acrossSeam {
            applyAcrossSeam(again, job: job, seconds: seconds); return
        }
        var lead = String(landed.text.prefix { $0.isWhitespace })
        let core = String(landed.text.dropFirst(lead.count))
        let before = buffer.slice(max(0, landed.range.lowerBound - 200) ..< landed.range.lowerBound) + lead
        let resettled = settler.resettled(again, landed: core, after: before, context: earContext)
        journal?.earHeard(job.ear.name, heard: again.text, stood: core,
                          placed: resettled == core ? nil : resettled, seconds: seconds, at: clock.now())
        guard let text = resettled, text != core else { return }
        if lead.isEmpty {
            lead = Draft.separator(after: buffer.characters[..<landed.range.lowerBound], before: text)
        }
        let replacement = lead + text
        learnFromTheHand()
        let spokenEnd = spokenText == buffer.text
        vim.replaceKeepingCursor(landed.range, with: replacement, buffer: &buffer)
        rewrote(landed.range, with: replacement)
        if spokenEnd {
            spokenText = buffer.text
        }
        markRevision(at: landed.range.lowerBound, old: landed.text, new: replacement)
        earChanged += 1
        let newEnd = landed.range.lowerBound + replacement.count
        if let last = lastSpoken, last.range.upperBound == landed.range.upperBound {
            let from = min(last.range.lowerBound, newEnd)
            let spoken = buffer.slice(from ..< newEnd)
            lastSpoken = (from ..< newEnd, spoken)
            settler.relanded(spoken)
        }
        if let current = run, current.start == landed.range.lowerBound, current.upper == landed.range.upperBound {
            run = (current.start, current.time, newEnd, current.end, current.heard)
        }
        Log.info("draft", ["ear": job.ear.name, "changed": true, "ms": Int(seconds * 1000)])
        render()
    }

    private func applyAcrossSeam(_ again: Heard, job: EarJob, seconds: Double) {
        let landed = job.landed
        let lower = landed.range.lowerBound
        let before = buffer.slice(max(0, lower - 400) ..< lower)
        let lead = String(landed.text.prefix { $0.isWhitespace })
        let core = String(landed.text.dropFirst(lead.count))
        guard let split = Draft.Seams.split(heard: again.text, before: before, run: core) else {
            journal?.earHeard(job.ear.name, heard: again.text, stood: core, placed: nil, seconds: seconds, at: clock.now())
            return
        }
        let chars = buffer.characters
        var wordsEnd = lower
        while wordsEnd > 0, chars[wordsEnd - 1].isWhitespace {
            wordsEnd -= 1
        }
        var markStart = wordsEnd
        while markStart > 0, ".?!,".contains(chars[markStart - 1]) {
            markStart -= 1
        }
        guard markStart > 0, wordsEnd - markStart <= 1 else { return }
        let gap = buffer.slice(wordsEnd ..< lower)
        let marked = buffer.slice(max(0, markStart - 400) ..< markStart) + split.mark
        guard let text = settler.resettled(Heard(split.run), landed: core, after: marked + gap + lead,
                                           context: earContext) else { return }
        let old = buffer.slice(markStart ..< landed.range.upperBound)
        var spacing = gap + lead
        if spacing.isEmpty {
            spacing = Draft.separator(after: Array(marked), before: text)
        }
        let replacement = split.mark + spacing + text
        journal?.earHeard(job.ear.name, heard: again.text, stood: old, placed: replacement == old ? nil : replacement,
                          seconds: seconds, at: clock.now())
        guard replacement != old else { return }
        learnFromTheHand()
        let spokenEnd = spokenText == buffer.text
        let range = markStart ..< landed.range.upperBound
        vim.replaceKeepingCursor(range, with: replacement, buffer: &buffer)
        rewrote(range, with: replacement)
        if spokenEnd {
            spokenText = buffer.text
        }
        markRevision(at: markStart, old: old, new: replacement)
        earChanged += 1
        let newEnd = markStart + replacement.count
        let newStart = markStart + split.mark.count + spacing.count - lead.count
        if let last = lastSpoken, last.range.upperBound == landed.range.upperBound {
            let from = min(max(newStart, last.range.lowerBound + (newStart - lower)), newEnd)
            let spoken = buffer.slice(from ..< newEnd)
            lastSpoken = (from ..< newEnd, spoken)
            settler.relanded(spoken)
        }
        if let current = run, current.start == lower, current.upper == landed.range.upperBound {
            run = (newStart, current.time, newEnd, current.end, current.heard)
        }
        Log.info("draft", ["ear": job.ear.name, "changed": true, "ms": Int(seconds * 1000), "seam": split.mark.isEmpty ? "none" : split.mark])
        render()
    }

    private func resetIntent() {
        intentGeneration += 1
        intentInFlight = false
        intentAsking = nil
        intentWanted = false
        intentFrom = nil
        intentFloor = 0
        intentSent = []
    }

    private func wantIntent(from: Int, handActed: Bool) {
        guard intend != nil else { return }
        if handActed {
            intentFloor = max(intentFloor, from)
        }
        intentFrom = min(intentFrom ?? from, from)
        intentWanted = true
        startIntentIfReady()
    }

    private func sentenceStart(before point: Int, floor: Int) -> Int {
        let chars = buffer.characters
        var i = point
        while i > floor {
            let c = chars[i - 1]
            if c == "\n" {
                break
            }
            if c.isWhitespace, i - 1 > floor, ".!?".contains(chars[i - 2]) {
                break
            }
            i -= 1
        }
        while i < point, chars[i].isWhitespace {
            i += 1
        }
        return i
    }

    private func startIntentIfReady() {
        guard intentWanted, earPending == 0, backgroundPending == 0 || isLanding, let intend, isOpen, settler.removesFillers,
              mode == .insert, reservation.isNone,
              let last = lastSpoken, last.range.upperBound <= buffer.count, buffer.slice(last.range) == last.text
        else { return }
        let end = last.range.upperBound
        let floor = min(intentFloor, end)
        var from = sentenceStart(before: min(max(intentFrom ?? last.range.lowerBound, floor), end), floor: floor)
        var back = from
        while back > floor, buffer.characters[back - 1].isWhitespace {
            back -= 1
        }
        if back > floor {
            from = sentenceStart(before: back - 1, floor: floor)
        }
        var words = 0
        var i = end
        while i > from {
            if !buffer.characters[i - 1].isWhitespace, i - 1 == from || buffer.characters[i - 2].isWhitespace {
                words += 1
                if words == Self.intentWords {
                    from = i - 1; break
                }
            }
            i -= 1
        }
        let range = from ..< end
        let sent = buffer.slice(range)
        let lead = String(sent.prefix { $0.isWhitespace })
        let core = String(sent.dropFirst(lead.count))
        if intentInFlight {
            guard IntentPass.wants(core), !intentSent.contains(core), replaces(intentAsking, with: range) else { return }
        }
        intentWanted = false
        intentFrom = nil
        guard IntentPass.wants(core), !intentSent.contains(core) else { return }
        intentSent.insert(core)
        intentInFlight = true
        intentAsking = (range, sent)
        intentSentAt = clock.now()
        intentGeneration += 1
        let generation = intentGeneration
        let mine = session
        let ears = earGeneration
        let names = intentNames
        MainActor.assumeIsolated {
            intentSlot.run(for: self) { [weak self] in
                await Self.ask(intend, core: core, names: names) { seconds in
                    await MainActor.run { self?.noteAsk(seconds) }
                }
            } deliver: { @MainActor draft, result in
                let heard = result.get()
                draft.intentHeard(heard.answer, judged: (heard.text, heard.verdict), sent: (range, sent), lead: lead,
                                  session: mine, generation: generation, ears: ears, seconds: heard.seconds)
            }
        }
    }

    private func replaces(_ asking: (range: Range<Int>, text: String)?, with range: Range<Int>) -> Bool {
        guard let asking, asking.range.upperBound <= buffer.count, buffer.slice(asking.range) == asking.text else { return true }
        return range.lowerBound <= asking.range.lowerBound && range.upperBound >= asking.range.upperBound
    }

    @concurrent
    private static func ask(_ intend: @escaping (String) async -> String?, core: String, names: [String],
                            took: @escaping @Sendable (Double) async -> Void) async -> IntentAnswer
    {
        let began = ContinuousClock.now
        let answer = await intend(core)
        let judged = IntentPass.judge(said: core, answer: answer ?? "", names: names)
        let seconds = began.secondsElapsed
        if answer != nil {
            await took(seconds)
        }
        return IntentAnswer(answer: answer, text: judged.text, verdict: judged.verdict, seconds: seconds)
    }

    private func noteAsk(_ seconds: Double) {
        intentTimes.append(seconds)
        if intentTimes.count > Self.intentTimesKept {
            intentTimes.removeFirst(intentTimes.count - Self.intentTimesKept)
        }
    }

    private func intentHeard(_ answer: String?, judged: (text: String?, verdict: IntentChecker.Verdict?),
                             sent: (range: Range<Int>, text: String), lead: String, session mine: Int,
                             generation: Int, ears: Int, seconds: Double)
    {
        guard generation == intentGeneration else { return }
        intentInFlight = false
        intentAsking = nil
        defer {
            startIntentIfReady()
            if !intentInFlight, case let .landing(.intent, draft, _) = lifecycle.state {
                send(.intentAnswered(draft: draft))
            }
            render()
        }
        let core = String(sent.text.dropFirst(lead.count))
        let stands = session == mine && isOpen && ears == earGeneration && earPending == 0 && mode == .insert
            && reservation.isNone && sent.range.upperBound <= buffer.count
            && buffer.slice(sent.range) == sent.text
        let refused = judged.verdict.flatMap { $0.ok ? nil : $0.reason }
        guard stands, let meant = judged.text else {
            journal?.intent(sent: core, answer: answer, placed: nil, refused: refused ?? (stands ? nil : "moved on"),
                            seconds: seconds, at: clock.now())
            Log.info("intent", ["changed": false, "ms": Int(seconds * 1000),
                                "why": refused ?? (answer == nil ? "no answer" : stands ? "same" : "moved on")])
            return
        }
        let before = buffer.slice(max(0, sent.range.lowerBound - 200) ..< sent.range.lowerBound) + lead
        let replacement = lead + settler.reshaped(meant, like: core, after: before)
        learnFromTheHand()
        let spokenEnd = spokenText == buffer.text
        vim.replaceKeepingCursor(sent.range, with: replacement, buffer: &buffer)
        rewrote(sent.range, with: replacement)
        if spokenEnd {
            spokenText = buffer.text
        }
        markRevision(at: sent.range.lowerBound, old: sent.text, new: replacement)
        intentChanged += 1
        journal?.intent(sent: core, answer: answer, placed: replacement, refused: nil, seconds: seconds, at: clock.now())
        Log.info("intent", ["changed": true, "ms": Int(seconds * 1000),
                            "edits": judged.verdict?.edits.map(\.kind).joined(separator: ",") ?? ""])
        lastSpoken = nil
        settler.handInterrupted()
        run = nil
        render()
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    private func land(draft: Int) {
        learnFromTheHand()
        let text = Draft.ended(buffer.text, endedBySpeech: spokenText == buffer.text)
        let destination = frontmost()
        let ending = Draft.ending(
            hasDestination: destination != nil,
            destinationIsOrigin: destination?.pid == origin?.pid,
            pulledFromOrigin: origin?.pulled ?? false,
        )
        pendingLanding = (text, destination, ending)
        if !text.isEmpty, ending == .paste, let pid = destination?.pid {
            probeTarget(pid) { [weak self] target in self?.send(.probed(target, draft: draft)) }
            return
        }
        send(.probed(nil, draft: draft))
    }

    private func finishLanding(text: String, destination: Destination?, ending: Draft.Ending,
                               target: Draft.Target?)
    {
        guard isOpen else { return }
        var action = "empty"
        var row: String? = nil
        if !text.isEmpty {
            writePasteboard(text)
            let secure = ending != .clipboard && secureInput()
            switch ending {
            case .clipboard:
                flash?("⌂ copied, nothing to paste into")
                action = "copied"; row = "clipboard"
            case _ where secure:
                flash?("Press ⌘V to paste. This field blocks typed text from other apps")
                action = "copied"; row = "secure"
            case .paste where target.map { !Draft.pastes(into: $0) } ?? false:
                flash?("⌂ copied, no field there takes a paste")
                action = "copied"; row = "no field"
            case .replace where origin?.wholeField == true
                && origin.flatMap { readField($0.pid, false) }?.token != origin?.token:
                paste()
                action = "pasted"; row = "paste"
            case .replace:
                if origin?.wholeField == true, let pid = origin?.pid, !selectAll(pid) {
                    postKey("a", .maskCommand)
                }
                paste()
                action = "replaced"; row = "replace"
            case .paste:
                paste()
                action = "pasted"; row = "paste"
            }
        }
        close()
        record(action: action, row: row, destination: destination)
        if action == "pasted" || action == "replaced" {
            onLanded?()
        }
    }

    private func paste() {
        if sounds, heardAlive {
            Sounds.play(.landed)
        }
        postKey("v", .maskCommand)
    }

    package func cancel(reason: String) {
        if reason == "quit" {
            for mine in departing.keys.sorted() {
                departing[mine]?.keep()
            }
        }
        guard case let .open(_, draft, _) = lifecycle.state else { return }
        let restarting = isRestarting
        send(.end(draft: draft))
        learnFromTheHand()
        if clipOrigin != nil {
            landClip(exit: reason, commit: false); return
        }
        let text = buffer.text + (buffer.ghost.isEmpty ? "" : Draft.separator(after: buffer.characters, before: buffer.ghost) + buffer.ghost)
        let destination = frontmost()
        if sessionOwesWords || restarting, mode == .insert, micWanted, reason != "quit" {
            let mine = session
            let endedBefore = endings
            var leftWith = reservation
            if case .anchor = leftWith, leftWith.anchor(for: mine, now: clock.now(), count: buffer.count) == nil {
                leftWith = .none
            }
            let leaving = Departure(buffer: buffer, settler: settler, reservation: leftWith, session: mine)
            var kept = false
            let keep = { [weak self] in
                guard let self, !kept else { return }
                kept = true
                departing[mine] = nil
                keepDeparted(leaving.text, reason: reason, endedBefore: endedBefore)
            }
            departing[mine] = (leaving, keep)
            if !restarting {
                speech.stop { keep() }
            }
            clock.after(Self.departBackstopSeconds, DispatchWorkItem { keep() })
        } else {
            if sessionStarted {
                speech.stop {}
            }
            if !text.isEmpty {
                writePasteboard(text)
                if reason == "escape" {
                    flash?("⌂ draft kept in the clipboard")
                }
            }
        }
        close()
        record(action: text.isEmpty ? "empty" : "cancelled", row: reason, destination: destination)
    }

    private func keepDeparted(_ text: String, reason: String, endedBefore: Int) {
        guard !text.isEmpty else { return }
        guard endings <= endedBefore + 1 else {
            Log.info("draft", ["cancel": "clip not written", "reason": "a later draft has ended"])
            return
        }
        writePasteboard(text)
        if reason == "escape" {
            flash?("⌂ draft kept in the clipboard")
        }
    }

    private func landClip(exit: String, commit: Bool) {
        guard let origin = clipOrigin else { return }
        let text = buffer.text
        let outcome = Draft.clipOutcome(original: origin.original, current: text, commit: commit)
        switch outcome {
        case .unchanged: break
        case .saved: replaceClip?(origin.clip, text)
        case .kept: fileClip?(origin.clip, text)
        case .empty: flash?("✕ An empty card is not saved\nThe card is unchanged")
        }
        close()
        record(action: outcome.rawValue, row: exit, destination: nil)
        Log.info("draft", ["clip": outcome.rawValue, "exit": exit])
        onClipDoorClosed?()
    }

    private func close() {
        defer { onClosed?() }
        endings += 1
        send(.closed)
        pendingLanding = nil
        finishing = false
        finishingWork?.cancel()
        finishingWork = nil
        clipOrigin = nil
        clipIcon = nil
        doorWidth = nil
        standsAbove = 0
        stashWork?.cancel()
        stashWork = nil
        stash?(nil)
        playback?.dictationEnded()
        inputName = nil
        level = 0
        reservation = reservation.after(.closed)
        lastVoiceAt = nil
        session += 1
        earNext = nil
        backgroundNext = nil
        run = nil
        resetIntent()
        resetPointer()
        panel.hide()
    }

    private func record(action: String, row: String?, destination: Destination?) {
        let now = clock.now()
        noteResume()
        journal?.finish(action, text: buffer.text, at: now)
        observations?.drafted(
            app: destination?.name ?? "clipboard", door: door.rawValue, action: action, row: row,
            seconds: now.timeIntervalSince(openedAt), typed: typedCharacters, words: spokenWords,
            backspaces: backspaces, switches: modeSwitches, pointerActs: pointerActs,
            firstKey: firstKeyAt.map { $0.timeIntervalSince(openedAt) },
            firstWord: firstWordAt.map { $0.timeIntervalSince(openedAt) },
            warm: wasWarm, peakDb: peakDb.map { $0.rounded() }, editing: sessionStyle, at: now,
        )
        Log.info("draft", ["end": action, "words": spokenWords, "typed": typedCharacters,
                           "seconds": Int(now.timeIntervalSince(openedAt)),
                           "peakDb": peakDb.map { Int($0) } ?? "none",
                           "voiceSeconds": Self.tenths(voiceSeconds),
                           "firstWord": firstWordAt.map { Self.tenths($0.timeIntervalSince(openedAt)) } ?? "none",
                           "paused": micWasPaused,
                           "startFailure": lastStartFailure ?? "none",
                           "input": inputsHeard.isEmpty ? "none" : (inputClassName ?? "unknown")])
        measureVoice(app: destination?.name ?? "clipboard")
    }

    private static func tenths(_ seconds: TimeInterval) -> Double {
        (seconds * 10).rounded() / 10
    }

    private func measureVoice(app: String) {
        guard measuresVoice, spokenWords > 0, listens == 1, let observations else { return }
        let held = speech.held
        let samples = held.slice(from: 0, to: held.seconds)
        let words = spokenWords
        let start = openedAt
        let inputs = inputsHeard
        let last = inputName
        DispatchQueue.global(qos: .utility).async {
            let mic = last.flatMap(AudioInput.transportClass(named:))
            guard let stats = VoiceStats.analyse(samples, words: words, mic: mic,
                                                 mixed: inputs.count > 1 ? true : nil) else { return }
            DispatchQueue.main.async { observations.voice(stats, app: app, at: start) }
        }
    }

    private func render() {
        guard isOpen else { return }
        let text = buffer.text
        if text != editorTextSeen || buffer.ghost.isEmpty != editorGhostCleared {
            editorTextSeen = text
            editorGhostCleared = buffer.ghost.isEmpty
            let caret = (String(buffer.characters[..<buffer.cursor]) as NSString).length
            if let marks = onTextChange?(text, caret, !buffer.ghost.isEmpty) {
                editorMarks = marks
            }
        }
        if stash != nil, clipOrigin == nil, stashWork == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                stashWork = nil
                guard isOpen else { return }
                let ghost = buffer.ghost
                stash?(buffer.text + (ghost.isEmpty ? "" : " " + ghost))
            }
            stashWork = work
            clock.after(0.5, work)
        }
        if !buffer.ghost.isEmpty {
            expanded = false
        }
        let front = frontmost()
        let card: DraftView.Card? = clipOrigin.map { origin in
            let detail = Caption.line([origin.clip.sourceHost, Clipboard.age(of: origin.clip)])
            return DraftView.Card(name: origin.clip.sourceAppName ?? "Clipboard",
                                  icon: clipSourceIcon(origin.clip),
                                  detail: detail)
        }
        panel.show(DraftView(
            buffer: buffer, mode: mode, editor: vim.mode, selection: vim.selection(in: buffer),
            findTargets: vim.pendingFind.map { Vim.findTargets(kind: $0, in: buffer) } ?? [],
            editorMarks: buffer.ghost.isEmpty ? editorMarks : [],
            pending: vim.isPending, speech: speechState, input: inputName, level: level,
            inputs: inputs, systemInput: systemInputName, chosenInput: inputDevice,
            micOn: micWanted, silent: hearsNothing, retrying: retrying, finishing: finishing,
            destination: card == nil ? front.map { ($0.name, $0.icon) } : nil,
            replacing: (origin?.pulled ?? false) && front?.pid == origin?.pid,
            card: card, width: doorWidth, standsAbove: standsAbove, expanded: expanded,
            wet: wetRange, revised: revisedRanges, style: sessionStyle,
        ))
    }

    private func clipSourceIcon(_ clip: Clipboard.Clip) -> NSImage? {
        if let clipIcon {
            return clipIcon
        }
        let icon = clip.sourceBundleID.flatMap(Self.appIcon)
        clipIcon = .some(icon)
        return icon
    }

    private static func appIcon(_ bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    func focusChanged() {
        guard isOpen else { return }
        render()
    }

    private static func systemFrontmost() -> Destination? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return Destination(pid: app.processIdentifier,
                           name: app.localizedName ?? "app",
                           bundleID: app.bundleIdentifier, icon: app.icon)
    }

    private static func post(_ key: String, _ flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let code = Keys.codes[key] else { return }
        let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false)
        down?.flags = flags
        up?.flags = flags
        let lazyPasteboardReaderSettle: Duration = .milliseconds(20)
        onMain(after: lazyPasteboardReaderSettle) {
            SystemEvents.post(down, tap: .cgSessionEventTap)
            SystemEvents.post(up, tap: .cgSessionEventTap)
        }
    }

    private static let axTimeout: Float = 0.3

    private static func readFieldAX(pid: pid_t, wholeValue: Bool) -> Field? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axTimeout)
        guard let focused = AX.element(app, kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(focused, axTimeout)
        var field = Field()
        field.token = focused
        field.selection = AX.string(focused, kAXSelectedTextAttribute)
        if wholeValue {
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(focused, kAXValueAttribute as CFString, &settable) == .success,
               settable.boolValue
            {
                if let length = AX.int(focused, kAXNumberOfCharactersAttribute as String), length > pullCap {
                    field.tooLong = true
                    return field
                }
                field.value = AX.string(focused, kAXValueAttribute)
                if let value = field.value, let boxed = AX.copy(focused, kAXSelectedTextRangeAttribute),
                   CFGetTypeID(boxed) == AXValueGetTypeID()
                {
                    var range = CFRange()
                    if AXValueGetValue(boxed as! AXValue, .cfRange, &range) {
                        let utf16 = (value as NSString)
                        let clamped = max(0, min(range.location, utf16.length))
                        field.cursor = utf16.substring(to: clamped).count
                    }
                }
            }
        }
        return field
    }

    private static let targetQueue = DispatchQueue(label: "com.vaccone.lodestar.draft-target", qos: .userInitiated)

    private static func probeTargetAX(pid: pid_t, done: @escaping (Draft.Target) -> Void) {
        targetQueue.async {
            if let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL, hostsWebEngine(bundle) {
                DispatchQueue.main.async { done(.unknown) }
                return
            }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, axTimeout)
            var target = Draft.Target.unknown
            var ref: CFTypeRef?
            switch AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &ref) {
            case .success:
                if let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() {
                    let focused = ref as! AXUIElement
                    AXUIElementSetMessagingTimeout(focused, axTimeout)
                    if let role = AX.string(focused, kAXRoleAttribute) {
                        var settable: DarwinBoolean = false
                        let takesValue = AXUIElementIsAttributeSettable(focused, kAXValueAttribute as CFString, &settable) == .success
                            && settable.boolValue
                        let hasCaret = AX.copy(focused, kAXSelectedTextRangeAttribute) != nil
                        target = .focus(role: role, text: takesValue || hasCaret)
                    }
                }
            case .noValue:
                if AX.string(app, kAXRoleAttribute) != nil {
                    target = .noFocus
                }
            default:
                break
            }
            DispatchQueue.main.async { done(target) }
        }
    }

    static func hostsWebEngine(_ bundle: URL) -> Bool {
        let frameworks = bundle.appendingPathComponent("Contents/Frameworks")
        if FileManager.default.fileExists(atPath: frameworks.appendingPathComponent("Electron Framework.framework").path)
            || FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Contents/MacOS/XUL").path)
        {
            return true
        }
        return AXWarmer.isChromiumBrowser(bundle)
    }

    private static func selectAllAX(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axTimeout)
        guard let focused = AX.element(app, kAXFocusedUIElementAttribute) else { return false }
        AXUIElementSetMessagingTimeout(focused, axTimeout)
        guard let value = AX.string(focused, kAXValueAttribute) else { return false }
        var range = CFRange(location: 0, length: (value as NSString).length)
        guard let boxed = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString, boxed) == .success
    }
}

package enum AVCaptureDevicePermission {
    package static var granted: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
}
