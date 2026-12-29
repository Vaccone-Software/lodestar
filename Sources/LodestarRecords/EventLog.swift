import Foundation
import LodestarCore
import Stoic
import StoicStore
import StoicTime

public struct ObservationEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case chain
        case abandon
        case wrongKey
        case reach
        case launcherAbandon
        case verb
        case web
        case focus
        case epoch
        case meeting
        case coach
        case select
        case pulse
        case window
        case clicks
        case latency
        case draft
        case paste
        case scroll
        case era
        case blind
        case voice
        case compose
        case editor
    }

    public static let healthKinds: Set<Kind> = [.pulse, .window, .era, .clicks, .blind, .voice]

    public var t: Date
    public var kind: Kind
    public var chain: [String]?
    public var gaps: [Double]?
    public var peeked: Bool?
    public var hover: Double?
    public var pressed: String?
    public var app: String?
    public var category: String?
    public var declaredCategory: String?
    public var route: String?
    public var apps: [String]?
    public var typed: Int?
    public var queryPrefix: String?
    public var rank: Int?
    public var listLength: Int?
    public var openToFirstKey: Double?
    public var openToCommit: Double?
    public var verb: String?
    public var host: String?
    public var profile: String?
    public var source: String?
    public var row: String?
    public var address: String?
    public var change: String?
    public var epoch: Int?
    public var action: String?
    public var rec: String?
    public var lead: Double?
    public var seconds: Double?
    public var keys: Int?
    public var backspaces: Int?
    public var bsRuns: [Int]?
    public var bsRunKeys: [Int]?
    public var clicks: Int?
    public var scrolls: Int?
    public var activeMinutes: Int?
    public var ikN: Int? {
        get { rhythm.read { $0.ikN }.flatMap(\.self) }
        set { setRhythm(\.ikN, newValue) }
    }

    public var ikSum: Double? {
        get { rhythm.read { $0.ikSum }.flatMap(\.self) }
        set { setRhythm(\.ikSum, newValue) }
    }

    public var ikSumSq: Double? {
        get { rhythm.read { $0.ikSumSq }.flatMap(\.self) }
        set { setRhythm(\.ikSumSq, newValue) }
    }

    public var trips: Int?
    public var roles: [String: Int]?
    public var pointer: PointerMoments? {
        get { pointerBox.value }
        set { pointerBox.value = newValue }
    }

    public var scrollSeconds: Double?
    public var pages: Int?
    public var ends: Int?
    public var aims: Int?
    public var aimsLanded: Int?
    public var aimsAway: Int?
    public var words: Int?
    public var switches: Int?
    public var pointerActs: Int?
    public var firstWord: Double?
    public var matches: Int?
    public var visible: Int?
    public var recents: Int?
    public var depth: Int?
    public var closed: String?
    public var after: String?
    public var pulled: Bool?
    public var pointerOn: Bool?
    public var warm: Bool?
    public var editing: String?
    public var peakDb: Double?
    public var holdN: Int? {
        get { rhythm.read { $0.holdN }.flatMap(\.self) }
        set { setRhythm(\.holdN, newValue) }
    }

    public var holdSum: Double? {
        get { rhythm.read { $0.holdSum }.flatMap(\.self) }
        set { setRhythm(\.holdSum, newValue) }
    }

    public var holdSumSq: Double? {
        get { rhythm.read { $0.holdSumSq }.flatMap(\.self) }
        set { setRhythm(\.holdSumSq, newValue) }
    }

    public var holdHist: Histogram?
    public var ikHist: Histogram?
    public var ikTailN: Int? {
        get { rhythm.read { $0.ikTailN }.flatMap(\.self) }
        set { setRhythm(\.ikTailN, newValue) }
    }

    public var ikTailSum: Double? {
        get { rhythm.read { $0.ikTailSum }.flatMap(\.self) }
        set { setRhythm(\.ikTailSum, newValue) }
    }

    public var boutIndex: Int? {
        get { rhythm.read { $0.boutIndex }.flatMap(\.self) }
        set { setRhythm(\.boutIndex, newValue) }
    }

    public var boutSeconds: Double? {
        get { rhythm.read { $0.boutSeconds }.flatMap(\.self) }
        set { setRhythm(\.boutSeconds, newValue) }
    }

    public var window: WindowStats? {
        get { windowBox.value }
        set { windowBox.value = newValue }
    }

    public var voice: VoiceStats? {
        get { voiceBox.value }
        set { voiceBox.value = newValue }
    }

    public var keyboards: [String]?
    public var jitterN: Int? {
        get { rhythm.read { $0.jitterN }.flatMap(\.self) }
        set { setRhythm(\.jitterN, newValue) }
    }

    public var jitterSum: Double? {
        get { rhythm.read { $0.jitterSum }.flatMap(\.self) }
        set { setRhythm(\.jitterSum, newValue) }
    }

    public var jitterSumSq: Double? {
        get { rhythm.read { $0.jitterSumSq }.flatMap(\.self) }
        set { setRhythm(\.jitterSumSq, newValue) }
    }

    public var tapResets: Int? {
        get { rhythm.read { $0.tapResets }.flatMap(\.self) }
        set { setRhythm(\.tapResets, newValue) }
    }

    public var fixN: Int? {
        get { rhythm.read { $0.fixN }.flatMap(\.self) }
        set { setRhythm(\.fixN, newValue) }
    }

    public var fixSum: Double? {
        get { rhythm.read { $0.fixSum }.flatMap(\.self) }
        set { setRhythm(\.fixSum, newValue) }
    }

    public var fixSumSq: Double? {
        get { rhythm.read { $0.fixSumSq }.flatMap(\.self) }
        set { setRhythm(\.fixSumSq, newValue) }
    }

    public var scrollPrecise: Int? {
        get { rhythm.read { $0.scrollPrecise }.flatMap(\.self) }
        set { setRhythm(\.scrollPrecise, newValue) }
    }

    public var scrollMomentum: Int? {
        get { rhythm.read { $0.scrollMomentum }.flatMap(\.self) }
        set { setRhythm(\.scrollMomentum, newValue) }
    }

    public var clicksPosted: Int? {
        get { rhythm.read { $0.clicksPosted }.flatMap(\.self) }
        set { setRhythm(\.clicksPosted, newValue) }
    }

    public var pointers: [String]?
    public var lid: Bool?
    public var era: EraInfo? {
        get { eraBox.value }
        set { eraBox.value = newValue }
    }

    public var blind: BlindSpan? {
        get { blindBox.value }
        set { blindBox.value = newValue }
    }

    public init(t: Date, kind: Kind) {
        self.t = t
        self.kind = kind
    }

    private var pointerBox = Boxed<PointerMoments>()
    private var windowBox = Boxed<WindowStats>()
    private var voiceBox = Boxed<VoiceStats>()
    private var eraBox = Boxed<EraInfo>()
    private var blindBox = Boxed<BlindSpan>()
    private var rhythm = Boxed<Rhythm>()

    private struct Rhythm: Equatable, Sendable {
        var ikN: Int?
        var ikSum: Double?
        var ikSumSq: Double?
        var holdN: Int?
        var holdSum: Double?
        var holdSumSq: Double?
        var ikTailN: Int?
        var ikTailSum: Double?
        var boutIndex: Int?
        var boutSeconds: Double?
        var jitterN: Int?
        var jitterSum: Double?
        var jitterSumSq: Double?
        var tapResets: Int?
        var fixN: Int?
        var fixSum: Double?
        var fixSumSq: Double?
        var scrollPrecise: Int?
        var scrollMomentum: Int?
        var clicksPosted: Int?
    }

    private mutating func setRhythm<Value>(_ keyPath: WritableKeyPath<Rhythm, Value?>, _ newValue: Value?) {
        if case .none = newValue, rhythm.isEmpty {
            return
        }
        rhythm.update(creating: Rhythm()) { $0[keyPath: keyPath] = newValue }
        if case .none = newValue, rhythm.value == Rhythm() {
            rhythm = Boxed()
        }
    }

    private enum CodingKeys: String, CodingKey {
        case t, kind, chain, gaps, peeked, hover, pressed, app, category, declaredCategory, route, apps, typed, queryPrefix, rank, listLength, openToFirstKey, openToCommit, verb, host, profile, source, row, address, change, epoch, action, rec, lead, seconds, keys, backspaces, bsRuns, bsRunKeys, clicks, scrolls, activeMinutes, ikN, ikSum, ikSumSq, trips, roles, pointer, scrollSeconds, pages, ends, aims, aimsLanded, aimsAway, words, switches, pointerActs, firstWord, matches, visible, recents, depth, closed, after, pulled, pointerOn, warm, editing, peakDb, holdN, holdSum, holdSumSq, holdHist, ikHist, ikTailN, ikTailSum, boutIndex, boutSeconds, window, voice, keyboards, jitterN, jitterSum, jitterSumSq, tapResets, fixN, fixSum, fixSumSq, scrollPrecise, scrollMomentum, clicksPosted, pointers, lid, era, blind
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        t = try container.decode(Date.self, forKey: .t)
        kind = try container.decode(Kind.self, forKey: .kind)
        chain = try container.decodeIfPresent([String].self, forKey: .chain)
        gaps = try container.decodeIfPresent([Double].self, forKey: .gaps)
        peeked = try container.decodeIfPresent(Bool.self, forKey: .peeked)
        hover = try container.decodeIfPresent(Double.self, forKey: .hover)
        pressed = try container.decodeIfPresent(String.self, forKey: .pressed)
        app = try container.decodeIfPresent(String.self, forKey: .app)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        declaredCategory = try container.decodeIfPresent(String.self, forKey: .declaredCategory)
        route = try container.decodeIfPresent(String.self, forKey: .route)
        apps = try container.decodeIfPresent([String].self, forKey: .apps)
        typed = try container.decodeIfPresent(Int.self, forKey: .typed)
        queryPrefix = try container.decodeIfPresent(String.self, forKey: .queryPrefix)
        rank = try container.decodeIfPresent(Int.self, forKey: .rank)
        listLength = try container.decodeIfPresent(Int.self, forKey: .listLength)
        openToFirstKey = try container.decodeIfPresent(Double.self, forKey: .openToFirstKey)
        openToCommit = try container.decodeIfPresent(Double.self, forKey: .openToCommit)
        verb = try container.decodeIfPresent(String.self, forKey: .verb)
        host = try container.decodeIfPresent(String.self, forKey: .host)
        profile = try container.decodeIfPresent(String.self, forKey: .profile)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        row = try container.decodeIfPresent(String.self, forKey: .row)
        address = try container.decodeIfPresent(String.self, forKey: .address)
        change = try container.decodeIfPresent(String.self, forKey: .change)
        epoch = try container.decodeIfPresent(Int.self, forKey: .epoch)
        action = try container.decodeIfPresent(String.self, forKey: .action)
        rec = try container.decodeIfPresent(String.self, forKey: .rec)
        lead = try container.decodeIfPresent(Double.self, forKey: .lead)
        seconds = try container.decodeIfPresent(Double.self, forKey: .seconds)
        keys = try container.decodeIfPresent(Int.self, forKey: .keys)
        backspaces = try container.decodeIfPresent(Int.self, forKey: .backspaces)
        bsRuns = try container.decodeIfPresent([Int].self, forKey: .bsRuns)
        bsRunKeys = try container.decodeIfPresent([Int].self, forKey: .bsRunKeys)
        clicks = try container.decodeIfPresent(Int.self, forKey: .clicks)
        scrolls = try container.decodeIfPresent(Int.self, forKey: .scrolls)
        activeMinutes = try container.decodeIfPresent(Int.self, forKey: .activeMinutes)
        ikN = try container.decodeIfPresent(Int.self, forKey: .ikN)
        ikSum = try container.decodeIfPresent(Double.self, forKey: .ikSum)
        ikSumSq = try container.decodeIfPresent(Double.self, forKey: .ikSumSq)
        trips = try container.decodeIfPresent(Int.self, forKey: .trips)
        roles = try container.decodeIfPresent([String: Int].self, forKey: .roles)
        pointer = try container.decodeIfPresent(PointerMoments.self, forKey: .pointer)
        scrollSeconds = try container.decodeIfPresent(Double.self, forKey: .scrollSeconds)
        pages = try container.decodeIfPresent(Int.self, forKey: .pages)
        ends = try container.decodeIfPresent(Int.self, forKey: .ends)
        aims = try container.decodeIfPresent(Int.self, forKey: .aims)
        aimsLanded = try container.decodeIfPresent(Int.self, forKey: .aimsLanded)
        aimsAway = try container.decodeIfPresent(Int.self, forKey: .aimsAway)
        words = try container.decodeIfPresent(Int.self, forKey: .words)
        switches = try container.decodeIfPresent(Int.self, forKey: .switches)
        pointerActs = try container.decodeIfPresent(Int.self, forKey: .pointerActs)
        firstWord = try container.decodeIfPresent(Double.self, forKey: .firstWord)
        matches = try container.decodeIfPresent(Int.self, forKey: .matches)
        visible = try container.decodeIfPresent(Int.self, forKey: .visible)
        recents = try container.decodeIfPresent(Int.self, forKey: .recents)
        depth = try container.decodeIfPresent(Int.self, forKey: .depth)
        closed = try container.decodeIfPresent(String.self, forKey: .closed)
        after = try container.decodeIfPresent(String.self, forKey: .after)
        pulled = try container.decodeIfPresent(Bool.self, forKey: .pulled)
        pointerOn = try container.decodeIfPresent(Bool.self, forKey: .pointerOn)
        warm = try container.decodeIfPresent(Bool.self, forKey: .warm)
        editing = try container.decodeIfPresent(String.self, forKey: .editing)
        peakDb = try container.decodeIfPresent(Double.self, forKey: .peakDb)
        holdN = try container.decodeIfPresent(Int.self, forKey: .holdN)
        holdSum = try container.decodeIfPresent(Double.self, forKey: .holdSum)
        holdSumSq = try container.decodeIfPresent(Double.self, forKey: .holdSumSq)
        holdHist = try container.decodeIfPresent(Histogram.self, forKey: .holdHist)
        ikHist = try container.decodeIfPresent(Histogram.self, forKey: .ikHist)
        ikTailN = try container.decodeIfPresent(Int.self, forKey: .ikTailN)
        ikTailSum = try container.decodeIfPresent(Double.self, forKey: .ikTailSum)
        boutIndex = try container.decodeIfPresent(Int.self, forKey: .boutIndex)
        boutSeconds = try container.decodeIfPresent(Double.self, forKey: .boutSeconds)
        window = try container.decodeIfPresent(WindowStats.self, forKey: .window)
        voice = try container.decodeIfPresent(VoiceStats.self, forKey: .voice)
        keyboards = try container.decodeIfPresent([String].self, forKey: .keyboards)
        jitterN = try container.decodeIfPresent(Int.self, forKey: .jitterN)
        jitterSum = try container.decodeIfPresent(Double.self, forKey: .jitterSum)
        jitterSumSq = try container.decodeIfPresent(Double.self, forKey: .jitterSumSq)
        tapResets = try container.decodeIfPresent(Int.self, forKey: .tapResets)
        fixN = try container.decodeIfPresent(Int.self, forKey: .fixN)
        fixSum = try container.decodeIfPresent(Double.self, forKey: .fixSum)
        fixSumSq = try container.decodeIfPresent(Double.self, forKey: .fixSumSq)
        scrollPrecise = try container.decodeIfPresent(Int.self, forKey: .scrollPrecise)
        scrollMomentum = try container.decodeIfPresent(Int.self, forKey: .scrollMomentum)
        clicksPosted = try container.decodeIfPresent(Int.self, forKey: .clicksPosted)
        pointers = try container.decodeIfPresent([String].self, forKey: .pointers)
        lid = try container.decodeIfPresent(Bool.self, forKey: .lid)
        era = try container.decodeIfPresent(EraInfo.self, forKey: .era)
        blind = try container.decodeIfPresent(BlindSpan.self, forKey: .blind)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(t, forKey: .t)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(chain, forKey: .chain)
        try container.encodeIfPresent(gaps, forKey: .gaps)
        try container.encodeIfPresent(peeked, forKey: .peeked)
        try container.encodeIfPresent(hover, forKey: .hover)
        try container.encodeIfPresent(pressed, forKey: .pressed)
        try container.encodeIfPresent(app, forKey: .app)
        try container.encodeIfPresent(category, forKey: .category)
        try container.encodeIfPresent(declaredCategory, forKey: .declaredCategory)
        try container.encodeIfPresent(route, forKey: .route)
        try container.encodeIfPresent(apps, forKey: .apps)
        try container.encodeIfPresent(typed, forKey: .typed)
        try container.encodeIfPresent(queryPrefix, forKey: .queryPrefix)
        try container.encodeIfPresent(rank, forKey: .rank)
        try container.encodeIfPresent(listLength, forKey: .listLength)
        try container.encodeIfPresent(openToFirstKey, forKey: .openToFirstKey)
        try container.encodeIfPresent(openToCommit, forKey: .openToCommit)
        try container.encodeIfPresent(verb, forKey: .verb)
        try container.encodeIfPresent(host, forKey: .host)
        try container.encodeIfPresent(profile, forKey: .profile)
        try container.encodeIfPresent(source, forKey: .source)
        try container.encodeIfPresent(row, forKey: .row)
        try container.encodeIfPresent(address, forKey: .address)
        try container.encodeIfPresent(change, forKey: .change)
        try container.encodeIfPresent(epoch, forKey: .epoch)
        try container.encodeIfPresent(action, forKey: .action)
        try container.encodeIfPresent(rec, forKey: .rec)
        try container.encodeIfPresent(lead, forKey: .lead)
        try container.encodeIfPresent(seconds, forKey: .seconds)
        try container.encodeIfPresent(keys, forKey: .keys)
        try container.encodeIfPresent(backspaces, forKey: .backspaces)
        try container.encodeIfPresent(bsRuns, forKey: .bsRuns)
        try container.encodeIfPresent(bsRunKeys, forKey: .bsRunKeys)
        try container.encodeIfPresent(clicks, forKey: .clicks)
        try container.encodeIfPresent(scrolls, forKey: .scrolls)
        try container.encodeIfPresent(activeMinutes, forKey: .activeMinutes)
        try container.encodeIfPresent(ikN, forKey: .ikN)
        try container.encodeIfPresent(ikSum, forKey: .ikSum)
        try container.encodeIfPresent(ikSumSq, forKey: .ikSumSq)
        try container.encodeIfPresent(trips, forKey: .trips)
        try container.encodeIfPresent(roles, forKey: .roles)
        try container.encodeIfPresent(pointer, forKey: .pointer)
        try container.encodeIfPresent(scrollSeconds, forKey: .scrollSeconds)
        try container.encodeIfPresent(pages, forKey: .pages)
        try container.encodeIfPresent(ends, forKey: .ends)
        try container.encodeIfPresent(aims, forKey: .aims)
        try container.encodeIfPresent(aimsLanded, forKey: .aimsLanded)
        try container.encodeIfPresent(aimsAway, forKey: .aimsAway)
        try container.encodeIfPresent(words, forKey: .words)
        try container.encodeIfPresent(switches, forKey: .switches)
        try container.encodeIfPresent(pointerActs, forKey: .pointerActs)
        try container.encodeIfPresent(firstWord, forKey: .firstWord)
        try container.encodeIfPresent(matches, forKey: .matches)
        try container.encodeIfPresent(visible, forKey: .visible)
        try container.encodeIfPresent(recents, forKey: .recents)
        try container.encodeIfPresent(depth, forKey: .depth)
        try container.encodeIfPresent(closed, forKey: .closed)
        try container.encodeIfPresent(after, forKey: .after)
        try container.encodeIfPresent(pulled, forKey: .pulled)
        try container.encodeIfPresent(pointerOn, forKey: .pointerOn)
        try container.encodeIfPresent(warm, forKey: .warm)
        try container.encodeIfPresent(editing, forKey: .editing)
        try container.encodeIfPresent(peakDb, forKey: .peakDb)
        try container.encodeIfPresent(holdN, forKey: .holdN)
        try container.encodeIfPresent(holdSum, forKey: .holdSum)
        try container.encodeIfPresent(holdSumSq, forKey: .holdSumSq)
        try container.encodeIfPresent(holdHist, forKey: .holdHist)
        try container.encodeIfPresent(ikHist, forKey: .ikHist)
        try container.encodeIfPresent(ikTailN, forKey: .ikTailN)
        try container.encodeIfPresent(ikTailSum, forKey: .ikTailSum)
        try container.encodeIfPresent(boutIndex, forKey: .boutIndex)
        try container.encodeIfPresent(boutSeconds, forKey: .boutSeconds)
        try container.encodeIfPresent(window, forKey: .window)
        try container.encodeIfPresent(voice, forKey: .voice)
        try container.encodeIfPresent(keyboards, forKey: .keyboards)
        try container.encodeIfPresent(jitterN, forKey: .jitterN)
        try container.encodeIfPresent(jitterSum, forKey: .jitterSum)
        try container.encodeIfPresent(jitterSumSq, forKey: .jitterSumSq)
        try container.encodeIfPresent(tapResets, forKey: .tapResets)
        try container.encodeIfPresent(fixN, forKey: .fixN)
        try container.encodeIfPresent(fixSum, forKey: .fixSum)
        try container.encodeIfPresent(fixSumSq, forKey: .fixSumSq)
        try container.encodeIfPresent(scrollPrecise, forKey: .scrollPrecise)
        try container.encodeIfPresent(scrollMomentum, forKey: .scrollMomentum)
        try container.encodeIfPresent(clicksPosted, forKey: .clicksPosted)
        try container.encodeIfPresent(pointers, forKey: .pointers)
        try container.encodeIfPresent(lid, forKey: .lid)
        try container.encodeIfPresent(era, forKey: .era)
        try container.encodeIfPresent(blind, forKey: .blind)
    }
}

public struct FocusStamp: Equatable, Sendable {
    public var t: Date
    public var app: String?

    public init(t: Date, app: String?) {
        self.t = t
        self.app = app
    }
}

// stoic:allow(unchecked-sendable): `pending`, `droppedWhilePaused` and `live` are touched only inside `io`, a serial queue (every method reaches them through `io.sync` or `io.async`, and `init` sets `live` before the log is shared); `_behavioralBound`, `_excludedFromBackup` and `flushWork` only inside `state.withLock`; every other stored property is a `let`
public final class EventLog: @unchecked Sendable {
    public static let defaultFile = Paths.data.appendingPathComponent("events.jsonl")
    public static let advisorWindowDays = 90
    public static let heldWhilePaused = 20000

    public let file: URL
    public let ring: Vault.Ring
    public let archiveRing: Vault.Ring
    private let fileSystem: any FileSystem
    public var behavioralBound: Int64 {
        get { state.withLock { _behavioralBound } }
        set { state.withLock { _behavioralBound = newValue } }
    }

    public var excludedFromBackup: Bool {
        get { state.withLock { _excludedFromBackup } }
        set { state.withLock { _excludedFromBackup = newValue } }
    }

    private struct PendingEvent {
        let line: Data
        let t: Date
        let kind: ObservationEvent.Kind
    }

    private let io = DispatchQueue(label: "lodestar.events", qos: .utility)
    private let encoder = EventLog.makeEncoder()
    private var pending: [PendingEvent] = []
    private var droppedWhilePaused = 0

    private let state = NSLock()
    private var _behavioralBound = Retention.behavioralBytes
    private var _excludedFromBackup = true
    private var flushWork: Task<Void, Never>?

    private func cancelScheduledFlush() {
        state.withLock { () -> Task<Void, Never>? in
            defer { flushWork = nil }
            return flushWork
        }?.cancel()
    }

    private var live: LineJournal

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    public init(file: URL = EventLog.defaultFile, ring: Vault.Ring, archiveRing: Vault.Ring? = nil,
                fileSystem: any FileSystem = OwnerOnly.fileSystem)
    {
        self.file = file
        self.ring = ring
        self.archiveRing = archiveRing ?? ring
        self.fileSystem = fileSystem
        live = LineJournal(plaintext: file, ring: ring, fileSystem: fileSystem)
    }

    public func append(_ event: ObservationEvent) {
        io.async {
            guard let line = try? self.encoder.encode(event) else { return }
            self.pending.append(PendingEvent(line: line, t: event.t, kind: event.kind))
        }
        scheduleFlush()
    }

    public func flush() {
        cancelScheduledFlush()
        io.sync { self.flushLocked() }
    }

    public func flushSoon() {
        cancelScheduledFlush()
        io.async { self.flushLocked() }
    }

    private func flushLocked() {
        dispatchPrecondition(condition: .onQueue(io))
        guard !pending.isEmpty else { return }
        var lines = Data()
        lines.reserveCapacity(pending.reduce(0) { $0 + $1.line.count + 1 })
        for item in pending {
            lines.append(item.line)
            lines.append(0x0A)
        }
        let existed = (try? fileSystem.exists(live.path)) == true
        do {
            try live.append(lines: lines)
            pending = []
            if !existed {
                settleNew(live.path)
            }
        } catch LineJournal.Failure.paused {
            let over = pending.count - Self.heldWhilePaused
            if over > 0 {
                pending.removeFirst(over)
                droppedWhilePaused += over
                if droppedWhilePaused == over {
                    Log.warning("events: the key is unavailable — holding \(Self.heldWhilePaused) events, dropping the oldest",
                                ["file": file.lastPathComponent])
                }
            }
        } catch {
            Log.error("events: append to \(SealedPath.name(of: live.path)) failed (\(error)) — batch kept for the next flush")
        }
    }

    private func settleNew(_ path: String) {
        guard excludedFromBackup else { return }
        for suffix in ["", ".snapshot"] where (try? fileSystem.exists(path + suffix)) == true {
            Paths.excludeFromBackup(URL(fileURLWithPath: path + suffix))
        }
    }

    public func readAll() -> [ObservationEvent] {
        var events: [ObservationEvent] = []
        readAll(into: &events)
        return events
    }

    private func appendPending(since cutoff: Date? = nil, to events: inout [ObservationEvent]) {
        guard !pending.isEmpty else { return }
        let decoder = Self.makeDecoder()
        for item in pending {
            guard let event = try? decoder.decode(ObservationEvent.self, from: item.line) else { continue }
            if let cutoff, event.t < cutoff {
                continue
            }
            events.append(event)
        }
    }

    func readAll(into events: inout [ObservationEvent]) {
        io.sync {
            for month in shardMonthsLocked() {
                readEvents(of: shardFile(for: month), into: &events)
            }
            readEvents(of: file, into: &events)
            appendPending(to: &events)
        }
    }

    public func recent(days: Int, now: Date = Moment.now.date) -> [ObservationEvent] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        return io.sync {
            var events: [ObservationEvent] = []
            for month in shardMonthsLocked() where Self.monthEnd(of: month) >= cutoff {
                readEvents(of: shardFile(for: month), since: cutoff, into: &events)
            }
            readEvents(of: file, since: cutoff, into: &events)
            appendPending(since: cutoff, to: &events)
            return events
        }
    }

    public func snapshot(days: Int? = nil, now: Date = Moment.now.date) -> [ObservationEvent] {
        io.sync { flushLocked() }
        guard let days else { return readAll() }
        return recent(days: days, now: now)
    }

    private func readEvents(of url: URL, since cutoff: Date? = nil, into events: inout [ObservationEvent]) {
        Self.append(decoding: LineStore.read(plaintext: url, ring: ring, fileSystem: fileSystem).bytes,
                    since: cutoff, to: &events)
    }

    private static func events(in bytes: Data) -> [ObservationEvent] {
        var events: [ObservationEvent] = []
        append(decoding: bytes, to: &events)
        return events
    }

    private static func append(decoding bytes: Data, since cutoff: Date? = nil, to events: inout [ObservationEvent]) {
        let decoder = makeDecoder()
        LineStore.forEachLine(bytes) { range in
            guard let event = try? decoder.decode(ObservationEvent.self, from: bytes[range]) else { return }
            if let cutoff, event.t < cutoff {
                return
            }
            events.append(event)
        }
    }

    public static func read(file: URL, ring: Vault.Ring?, fileSystem: any FileSystem = PosixFileSystem()) -> [ObservationEvent] {
        events(in: LineStore.read(plaintext: file, ring: ring, fileSystem: fileSystem).bytes)
    }

    public static func contents(file: URL, ring: Vault.Ring?, fileSystem: any FileSystem = PosixFileSystem())
        -> (events: [ObservationEvent], whole: Bool, unavailable: Bool)
    {
        let contents = LineStore.read(plaintext: file, ring: ring, fileSystem: fileSystem)
        return (events(in: contents.bytes), contents.whole, contents.unavailable)
    }

    public func compact(now: Date = Moment.now.date) {
        io.sync { self.compactLocked(now: now) }
    }

    public func compactSoon(now: Date = Moment.now.date) {
        io.async { self.compactLocked(now: now) }
    }

    private func compactLocked(now: Date) {
        dispatchPrecondition(condition: .onQueue(io))
        guard ring.keyring() != nil else { return }
        _ = migrateLocked()
        let open = Self.monthKey(now)
        guard let current = replayLive() else { return }
        let decoder = Self.makeDecoder()
        var keep: [Data] = []
        var closing: [String: [Data]] = [:]
        for bytes in LineStore.lines(Data(current.lines)) {
            guard let stamp = try? decoder.decode(Stamp.self, from: bytes) else {
                keep.append(bytes)
                continue
            }
            let month = Self.monthKey(stamp.t)
            if month == open {
                keep.append(bytes)
            } else {
                closing[month, default: []].append(bytes)
            }
        }
        if !closing.isEmpty {
            for (month, moved) in closing.sorted(by: { $0.key < $1.key }) {
                let joined = Self.joinLines(moved)
                if LineStore.read(plaintext: shardFile(for: month), ring: ring, fileSystem: fileSystem).bytes.hasSuffix(of: joined) {
                    continue
                }
                let shard = LineJournal(plaintext: shardFile(for: month), ring: ring, fileSystem: fileSystem)
                let existed = (try? fileSystem.exists(shard.path)) == true
                do {
                    try shard.append(lines: joined)
                    shard.close()
                    if !existed {
                        settleNew(shard.path)
                    }
                } catch {
                    shard.close()
                    Log.error("events: could not move \(month) to its shard (\(error)) — the live file keeps it")
                    return
                }
            }
            do {
                try live.replace(with: Self.joinLines(keep), digests: current.digests)
                settleNew(live.path)
            } catch {
                Log.error("events: could not rewrite \(SealedPath.name(of: live.path)) after rotating (\(error)) — months now appear twice until the next pass")
                return
            }
        }
        retireLocked()
    }

    private func replayLive() -> LineCodec.Decoded? {
        guard ring.keyring() != nil else { return nil }
        guard (try? fileSystem.exists(live.path)) == true else { return LineCodec.Decoded() }
        do {
            let journal = try live.open()
            let replay = try journal.replay()
            SealedFailures.note(replay.failures, file: SealedPath.name(of: live.path))
            let decoded = LineCodec.decode(replay)
            guard replay.failures.isEmpty, decoded.malformed == 0 else { return nil }
            return decoded
        } catch {
            live.close()
            Log.error("events: could not read \(SealedPath.name(of: live.path)) to rotate it (\(error))")
            return nil
        }
    }

    private struct Stamp: Decodable { let t: Date }

    private static func joinLines(_ lines: [Data]) -> Data {
        var joined = Data()
        for line in lines {
            joined.append(line)
            joined.append(0x0A)
        }
        return joined
    }

    private func retireLocked() {
        let directory = file.deletingLastPathComponent()
        let base = file.deletingPathExtension().lastPathComponent
        guard !hasPlaintextRemnants() else { return }
        var months = shardMonthsLocked()
        while Retention.behavioralUsage(in: directory, base: base).bytes > behavioralBound, !months.isEmpty {
            let oldest = months.removeFirst()
            let shard = shardFile(for: oldest)
            let contents = LineStore.read(plaintext: shard, ring: ring, fileSystem: fileSystem)
            guard contents.whole else {
                Log.error("events: \(oldest) did not open whole — not retired", ["file": file.lastPathComponent])
                return
            }
            guard archiveHealth(lines: LineStore.lines(contents.bytes), month: oldest) else { return }
            RecordFiles.removeJournal(LineStore.journalPath(forPlaintext: shard), fileSystem: fileSystem)
        }
    }

    private func hasPlaintextRemnants() -> Bool {
        let directory = file.deletingLastPathComponent().path
        let base = file.deletingPathExtension().lastPathComponent
        return RecordFiles.names(in: directory, fileSystem: fileSystem).contains { name in
            name == "\(base).jsonl" || (name.hasPrefix("\(base)-") && name.hasSuffix(".jsonl")
                && Self.shardMonth(of: URL(fileURLWithPath: directory + "/" + name)) != nil)
        }
    }

    public func healthArchiveFile(for month: String) -> URL {
        Self.archiveFile(for: month, beside: file)
    }

    public func sealedHealthArchiveFile(for month: String) -> URL {
        healthArchiveFile(for: month).appendingPathExtension("sealed")
    }

    private static func archiveFile(for month: String, beside file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("health-\(month).jsonl.z")
    }

    private func archiveHealth(lines: [Data], month: String) -> Bool {
        let decoder = Self.makeDecoder()
        let health = lines.filter { line in
            (try? decoder.decode(ObservationEvent.self, from: line)).map { ObservationEvent.healthKinds.contains($0.kind) } ?? false
        }
        guard !health.isEmpty else { return true }
        let archive = SealedValueFile(url: sealedHealthArchiveFile(for: month), ring: archiveRing, fileSystem: fileSystem)
        var existing = Data()
        switch archive.read() {
        case .absent:
            break
        case let .value(packed, _):
            guard let inflated = try? (Data(packed) as NSData).decompressed(using: .zlib) as Data else { return false }
            existing = inflated
        case .unavailable, .unreadable:
            return false
        }
        let adding = Self.joinLines(health)
        guard !existing.hasSuffix(of: adding) else { return true }
        let joined = existing + adding
        guard let deflated = try? (joined as NSData).compressed(using: .zlib) as Data else { return false }
        return archive.write([UInt8](deflated)) == .written
    }

    public static func healthArchive(month: String, beside file: URL, ring: Vault.Ring?,
                                     fileSystem: any FileSystem = PosixFileSystem()) -> [ObservationEvent]
    {
        let plain = archiveFile(for: month, beside: file)
        var lines = Data()
        if let ring {
            let sealed = SealedValueFile(url: plain.appendingPathExtension("sealed"), ring: ring, fileSystem: fileSystem)
            if case let .value(packed, _) = sealed.read(),
               let inflated = try? (Data(packed) as NSData).decompressed(using: .zlib) as Data
            {
                lines.append(inflated)
            }
        }
        if let packed = try? fileSystem.readAll(plain.path),
           let inflated = try? (Data(packed) as NSData).decompressed(using: .zlib) as Data,
           !lines.hasSuffix(of: inflated)
        {
            lines.append(inflated)
        }
        return events(in: lines)
    }

    private static func encodeLines(_ events: [ObservationEvent]) -> Data {
        let encoder = makeEncoder()
        var lines = Data()
        for event in events {
            guard let data = try? encoder.encode(event) else { continue }
            lines.append(data)
            lines.append(0x0A)
        }
        return lines
    }

    public func extract(kinds: Set<ObservationEvent.Kind>) -> [ObservationEvent] {
        io.sync {
            flushLocked()
            guard ring.keyring() != nil else { return [] }
            _ = migrateLocked()
            var taken: [ObservationEvent] = []
            let decoder = Self.makeDecoder()
            let targets = shardMonthsLocked().map { shardFile(for: $0) } + [file]
            for url in targets {
                let journal = url == file ? live : LineJournal(plaintext: url, ring: ring, fileSystem: fileSystem)
                defer {
                    if url != file {
                        journal.close()
                    }
                }
                guard (try? fileSystem.exists(journal.path)) == true else { continue }
                do {
                    let replay = try journal.open().replay()
                    SealedFailures.note(replay.failures, file: SealedPath.name(of: journal.path))
                    let decoded = LineCodec.decode(replay)
                    guard replay.failures.isEmpty, decoded.malformed == 0 else { continue }
                    var moving: [ObservationEvent] = []
                    var staying: [Data] = []
                    for line in LineStore.lines(Data(decoded.lines)) {
                        if let event = try? decoder.decode(ObservationEvent.self, from: line), kinds.contains(event.kind) {
                            moving.append(event)
                        } else {
                            staying.append(line)
                        }
                    }
                    guard !moving.isEmpty else { continue }
                    try journal.replace(with: Self.joinLines(staying), digests: decoded.digests)
                    taken.append(contentsOf: moving)
                } catch {
                    Log.error("events: could not extract from \(SealedPath.name(of: journal.path)) (\(error))")
                }
            }
            return taken
        }
    }

    @discardableResult
    public func migrateArchives() -> RecordMigration {
        io.sync { migrateArchivesLocked() }
    }

    private func migrateArchivesLocked() -> RecordMigration {
        var outcome = RecordMigration()
        let directory = file.deletingLastPathComponent()
        let plain = RecordFiles.names(in: directory.path, fileSystem: fileSystem).sorted().filter { name in
            name.hasPrefix("health-") && name.hasSuffix(".jsonl.z") && name.count == "health-2026-08.jsonl.z".count
                && Self.shardMonth(of: directory.appendingPathComponent(String(name.dropLast(".jsonl.z".count)) + ".jsonl")) != nil
        }
        guard !plain.isEmpty else { return outcome }
        guard archiveRing.keyring() != nil else {
            outcome.paused = true
            outcome.remaining = plain.count
            return outcome
        }
        for name in plain {
            let path = directory.appendingPathComponent(name)
            func fail(_ why: String) {
                outcome.remaining += 1
                outcome.failed.append(name)
                Log.error("events: could not take \(name) into its sealed form (\(why)) — the plaintext was kept")
            }
            guard let stored = try? fileSystem.readAll(path.path),
                  let inflated = try? (Data(stored) as NSData).decompressed(using: .zlib) as Data
            else { fail("it did not inflate"); continue }
            let sealed = SealedValueFile(url: path.appendingPathExtension("sealed"), ring: archiveRing, fileSystem: fileSystem)
            var existing = Data()
            switch sealed.read() {
            case .absent: break
            case let .value(packed, _):
                guard let was = try? (Data(packed) as NSData).decompressed(using: .zlib) as Data else {
                    fail("the sealed month did not inflate")
                    continue
                }
                existing = was
            case .unavailable:
                outcome.paused = true
                outcome.remaining += 1
                continue
            case let .unreadable(why):
                fail("the sealed month did not open: \(why)")
                continue
            }
            let combined = existing.hasSuffix(of: inflated) ? existing : existing + inflated
            if combined != existing {
                guard let deflated = try? (combined as NSData).compressed(using: .zlib) as Data,
                      sealed.write([UInt8](deflated)) == .written else { fail("the sealed month was not written"); continue }
            }
            guard case let .value(back, _) = sealed.read(),
                  let readBack = try? (Data(back) as NSData).decompressed(using: .zlib) as Data,
                  readBack == combined, readBack.hasSuffix(of: inflated)
            else { fail("it did not read back as it was written"); continue }
            do {
                try fileSystem.remove(path.path)
                try fileSystem.syncDirectory(directory.path)
                outcome.files += 1
                outcome.bytes += Int64(stored.count)
            } catch {
                fail("\(error)")
            }
        }
        return outcome
    }

    @discardableResult
    public func migrateLegacy() -> RecordMigration {
        io.sync { migrateLocked() }
    }

    private func migrateLocked() -> RecordMigration {
        dispatchPrecondition(condition: .onQueue(io))
        var outcome = RecordMigration()
        let plain = plaintextFilesLocked()
        guard !plain.isEmpty else { return outcome }
        guard ring.keyring() != nil else {
            outcome.paused = true
            outcome.remaining = plain.count
            return outcome
        }
        let decoder = Self.makeDecoder()
        let count: (Data) -> Int = { bytes in
            LineStore.lines(bytes).filter { (try? decoder.decode(ObservationEvent.self, from: $0)) != nil }.count
        }
        for url in plain {
            let journal = url == file ? live : LineJournal(plaintext: url, ring: ring, fileSystem: fileSystem)
            let existed = (try? fileSystem.exists(journal.path)) == true
            do {
                if let bytes = try journal.migratePlaintext(decodedCount: count) {
                    outcome.files += 1
                    outcome.bytes += Int64(bytes)
                    if !existed {
                        settleNew(journal.path)
                    }
                }
            } catch LineJournal.Failure.paused {
                outcome.paused = true
                outcome.remaining += 1
            } catch {
                outcome.remaining += 1
                outcome.failed.append(url.lastPathComponent)
                Log.error("events: could not take \(url.lastPathComponent) into its journal (\(error)) — the plaintext was kept")
            }
            if url != file {
                journal.close()
            }
        }
        return outcome
    }

    private func plaintextFilesLocked() -> [URL] {
        let directory = file.deletingLastPathComponent()
        let base = file.deletingPathExtension().lastPathComponent
        var found: [URL] = []
        for name in RecordFiles.names(in: directory.path, fileSystem: fileSystem).sorted() {
            let url = directory.appendingPathComponent(name)
            if name == "\(base).jsonl" {
                found.append(url)
            } else if name.hasPrefix("\(base)-"), name.hasSuffix(".jsonl"), Self.shardMonth(of: url) != nil {
                found.append(url)
            }
        }
        return found.filter { $0 != file } + found.filter { $0 == file }
    }

    public func clear() {
        cancelScheduledFlush()
        io.sync {
            pending = []
            live.close()
            RecordFiles.removeJournal(live.path, fileSystem: fileSystem)
            Log.attemptUnlessAbsent("event log: could not remove the cleared log file") { try fileSystem.remove(file.path) }
            for month in shardMonthsLocked() {
                let shard = shardFile(for: month)
                RecordFiles.removeJournal(LineStore.journalPath(forPlaintext: shard), fileSystem: fileSystem)
                Log.attemptUnlessAbsent("event log: could not remove a cleared month") { try fileSystem.remove(shard.path) }
            }
        }
    }

    public func close() {
        io.sync { live.close() }
    }

    private static let shardCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    static func monthKey(_ date: Date) -> String {
        let parts = shardCalendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    static func monthStart(of key: String) -> Date {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return .distantPast }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        return shardCalendar.date(from: components) ?? .distantPast
    }

    static func monthEnd(of key: String) -> Date {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return .distantFuture }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1] + 1
        return shardCalendar.date(from: components) ?? .distantFuture
    }

    func shardFile(for month: String) -> URL {
        let base = file.deletingPathExtension().lastPathComponent
        return file.deletingLastPathComponent()
            .appendingPathComponent("\(base)-\(month).jsonl")
    }

    static func shardMonth(of url: URL) -> String? {
        let name = url.deletingPathExtension().lastPathComponent
        guard name.count >= 8 else { return nil }
        let tail = String(name.suffix(7))
        guard tail.count == 7, tail[tail.index(tail.startIndex, offsetBy: 4)] == "-",
              tail.dropFirst(5).allSatisfy(\.isNumber),
              tail.prefix(4).allSatisfy(\.isNumber) else { return nil }
        return tail
    }

    private func shardMonthsLocked() -> [String] {
        let directory = file.deletingLastPathComponent()
        let base = file.deletingPathExtension().lastPathComponent
        var months: Set<String> = []
        for name in RecordFiles.names(in: directory.path, fileSystem: fileSystem) where name.hasPrefix("\(base)-") {
            let stem: String
            if name.hasSuffix(".jsonl") {
                stem = String(name.dropLast(".jsonl".count))
            } else if name.hasSuffix(RecordFiles.journalSuffix) {
                stem = String(name.dropLast(RecordFiles.journalSuffix.count))
            } else {
                continue
            }
            if let month = Self.shardMonth(of: directory.appendingPathComponent(stem + ".jsonl")) {
                months.insert(month)
            }
        }
        return months.sorted()
    }

    private func scheduleFlush() {
        state.withLock {
            guard flushWork == nil else { return }
            flushWork = Task { [weak self] in
                do { try await Ambient.sleep(for: .seconds(5)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.flushSoon()
            }
        }
    }
}

extension EventLog {
    private struct FocusLine: Decodable {
        let t: Date
        let kind: ObservationEvent.Kind
        let app: String?
    }

    public func focusStream(days: Int, now: Date = Moment.now.date) -> [FocusStamp] {
        io.sync { flushLocked() }
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let found: [FocusStamp] = io.sync {
            var focuses: [FocusStamp] = []
            for month in shardMonthsLocked() where Self.monthEnd(of: month) >= cutoff {
                appendFocuses(of: shardFile(for: month), since: cutoff, to: &focuses)
            }
            appendFocuses(of: file, since: cutoff, to: &focuses)
            let decoder = Self.makeDecoder()
            for item in pending where item.kind == .focus {
                guard let line = try? decoder.decode(FocusLine.self, from: item.line),
                      line.t >= cutoff else { continue }
                focuses.append(FocusStamp(t: line.t, app: line.app))
            }
            return focuses
        }
        return NextApp.chronological(found)
    }

    private func appendFocuses(of url: URL, since cutoff: Date, to focuses: inout [FocusStamp]) {
        let bytes = LineStore.read(plaintext: url, ring: ring, fileSystem: fileSystem).bytes
        let decoder = Self.makeDecoder()
        LineStore.forEachLine(bytes) { range in
            guard let line = try? decoder.decode(FocusLine.self, from: bytes[range]),
                  line.kind == .focus, line.t >= cutoff else { return }
            focuses.append(FocusStamp(t: line.t, app: line.app))
        }
    }
}

extension EventLog {
    struct MonthLines {
        struct Entry {
            var t: Date
            var segment: UInt8
            var buffer: Int
            var lo: Int
            var hi: Int
        }

        var buffers: [Data] = []
        var entries: [Entry] = []
        var pending: [ObservationEvent] = []

        func event(_ entry: Entry, decoder: JSONDecoder) -> ObservationEvent? {
            if entry.buffer < 0 {
                return pending[entry.lo]
            }
            return try? decoder.decode(ObservationEvent.self, from: buffers[entry.buffer][entry.lo ..< entry.hi])
        }
    }

    struct MonthManifest {
        var months: [String] = []
        var live: Set<String> = []
    }

    struct MisplacedLine: Error {}
    struct LogUnavailable: Error {}

    private func readLocked(_ url: URL) throws -> Data {
        let contents = LineStore.read(plaintext: url, ring: ring, fileSystem: fileSystem)
        if contents.unavailable, ring.availability != .keyLost {
            throw LogUnavailable()
        }
        return contents.bytes
    }

    private struct Placement: Decodable {
        let t: Date
        let kind: ObservationEvent.Kind
    }

    func monthManifest() throws -> MonthManifest {
        try io.sync {
            var manifest = MonthManifest()
            var months = Set(shardMonthsLocked())
            let decoder = Self.makeDecoder()
            let bytes = try readLocked(file)
            var known: (month: String, from: Date, to: Date)?
            LineStore.forEachLine(bytes) { range in
                guard let stamp = try? decoder.decode(Placement.self, from: bytes[range]) else { return }
                if let known, stamp.t >= known.from, stamp.t < known.to {
                    return
                }
                let month = Self.monthKey(stamp.t)
                known = (month, Self.monthStart(of: month), Self.monthEnd(of: month))
                manifest.live.insert(month)
            }
            months.formUnion(manifest.live)
            for item in pending {
                let t = (try? decoder.decode(Placement.self, from: item.line))?.t ?? item.t
                months.insert(Self.monthKey(t))
            }
            manifest.months = months.sorted()
            return manifest
        }
    }

    func monthLines(_ month: String, manifest: MonthManifest,
                    kinds: Set<ObservationEvent.Kind>?) throws -> MonthLines
    {
        let from = Self.monthStart(of: month)
        let to = Self.monthEnd(of: month)
        return try io.sync {
            var lines = MonthLines()
            let decoder = Self.makeDecoder()
            func take(_ url: URL, segment: UInt8, strict: Bool) throws {
                let bytes = try readLocked(url)
                let buffer = lines.buffers.count
                var kept = false
                var misplaced = false
                LineStore.forEachLine(bytes) { range in
                    guard let stamp = try? decoder.decode(Placement.self, from: bytes[range]) else { return }
                    guard stamp.t >= from, stamp.t < to else { misplaced = true; return }
                    if let kinds, !kinds.contains(stamp.kind) {
                        return
                    }
                    lines.entries.append(MonthLines.Entry(t: stamp.t, segment: segment, buffer: buffer,
                                                          lo: range.lowerBound, hi: range.upperBound))
                    kept = true
                }
                if kept {
                    lines.buffers.append(bytes)
                }
                if strict, misplaced {
                    throw MisplacedLine()
                }
            }
            try take(shardFile(for: month), segment: 0, strict: true)
            if manifest.live.contains(month) {
                try take(file, segment: 1, strict: false)
            }
            for item in pending where kinds?.contains(item.kind) != false {
                guard let event = try? decoder.decode(ObservationEvent.self, from: item.line),
                      event.t >= from, event.t < to else { continue }
                lines.pending.append(event)
                lines.entries.append(MonthLines.Entry(t: event.t, segment: 2, buffer: -1,
                                                      lo: lines.pending.count - 1, hi: lines.pending.count))
            }
            return lines
        }
    }
}

private extension Data {
    func hasSuffix(of other: Data) -> Bool {
        guard !other.isEmpty, count >= other.count else { return other.isEmpty }
        return suffix(other.count) == other
    }
}
