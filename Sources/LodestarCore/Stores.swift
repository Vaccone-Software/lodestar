import CoreGraphics
import Foundation
import Stoic
import StoicStore
import StoicTime
import Synchronization

public struct BreathMember: Codable, Sendable {
    public var windowID: UInt32
    public var bundleID: String?
    public var appName: String
    public var title: String
    public var frame: CGRect
    public var display: String?

    public init(windowID: UInt32, bundleID: String?, appName: String,
                title: String, frame: CGRect, display: String? = nil)
    {
        self.windowID = windowID
        self.bundleID = bundleID
        self.appName = appName
        self.title = title
        self.frame = frame
        self.display = display
    }
}

public struct BreathRecord: Codable, Sendable {
    public var path: String
    public var orientation: String
    public var members: [BreathMember]
    public var orientations: [String: String]?

    public init(path: String, orientation: String, members: [BreathMember],
                orientations: [String: String]? = nil)
    {
        self.path = path
        self.orientation = orientation
        self.members = members
        self.orientations = orientations
    }

    public func orientation(on display: String?) -> Orientation {
        let raw = display.flatMap { orientations?[$0] } ?? orientation
        return Orientation(rawValue: raw) ?? .horizontal
    }
}

public struct UsageRecord: Codable, Sendable {
    public var count: Int
    public var last: Date
}

public struct PersistedState: Codable, Sendable {
    public var version: Int?
    public var breaths: [BreathRecord] = []
    public var latestBreath: String?
    public var parked: [UInt32: CGRect] = [:]
    public var parkedSession: String?
    public var usage: [String: UsageRecord]?
    public var walkStep: Int?
    public var walkCompletedVersion: String?
    public var walkDoor: String?
    public var editorConsentAt: Date?
    public var draftModelsConsentAt: Date?
    public var meetingSpent: [String]?
    public var coachStandingSince: [String: Date]?
    public var curriculum: [String: Curriculum.Record]?
    public var editingStyleSettled: Bool?
    public var dailyCount: DailyCount.Record?
}

public enum Quarantine {
    @discardableResult
    public static func setAside(_ file: URL, keepOriginal: Bool = false) -> URL {
        let stamp = ISO8601DateFormatter().string(from: Moment.now.date)
            .replacingOccurrences(of: ":", with: "-")
        let quarantine = file.appendingPathExtension("corrupt-\(stamp)")
        if keepOriginal {
            Log.attempt("stores: could not copy an unreadable file aside", ["file": file.lastPathComponent]) {
                try FileManager.default.copyItem(at: file, to: quarantine)
            }
        } else {
            Log.attempt("stores: could not move an unreadable file aside", ["file": file.lastPathComponent]) {
                try FileManager.default.moveItem(at: file, to: quarantine)
            }
        }
        return quarantine
    }
}

public final class StateStore {
    public static let defaultFile = Paths.data.appendingPathComponent("state.json")

    public let file: URL
    private let files: StateFiles
    public var sealedFile: URL {
        files.sealedURL
    }

    public var existsOnDisk: Bool {
        [file, sealedFile].contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    public private(set) var state = PersistedState()
    private var pendingSave: Task<Void, Never>?
    private var reportedSaveFailure = false
    static let writes = DispatchQueue(label: "lodestar.state.writes", qos: .userInitiated)
    private let newestWrite = WriteTicket()
    private var writesAsked = 0
    private var writesSettled = 0

    private final class WriteTicket: Sendable {
        let value = Mutex(0)
    }

    public enum Condition: Equatable {
        case loading
        case ready
        case paused(String)
    }

    public private(set) var condition = Condition.loading

    public var isKnown: Bool {
        condition == .ready
    }

    private var unsaved = false
    private var deletedWhileUnknown: Set<String> = []

    public private(set) var bootWarning: String?

    public var onSettled: (() -> Void)?

    public init(file: URL = StateStore.defaultFile, vault: Vault, fileSystem: any FileSystem = OwnerOnly.fileSystem) {
        self.file = file
        files = StateFiles(plain: file, ring: vault.ring(.state), fileSystem: fileSystem)
    }

    public func load() {
        let files = files
        adopt(Self.writes.sync { files.open() })
    }

    private final class OpenedSlot: Sendable {
        let answer = Mutex<StateFiles.Opened?>(nil)
    }

    private let opened = OpenedSlot()
    private let openingGroup = DispatchGroup()
    private var opening = false

    public func openInBackground() {
        guard !opening else { return }
        opening = true
        openingGroup.enter()
        let files = files
        let slot = opened
        let group = openingGroup
        let store = MainQueueOnly(value: WeakRef(self))
        Self.writes.async {
            let result = files.open()
            slot.answer.withLock { $0 = result }
            group.leave()
            DispatchQueue.main.async { store.value.object?.adoptOpened() }
        }
    }

    @discardableResult
    public func waitForOpen(upTo seconds: TimeInterval) -> Bool {
        if opening, openingGroup.wait(timeout: .now() + seconds) == .success {
            adoptOpened()
        }
        return condition != .loading
    }

    private func adoptOpened() {
        guard let result = opened.answer.withLock({ taken -> StateFiles.Opened? in defer { taken = nil }; return taken }) else { return }
        opening = false
        adopt(result)
    }

    public func retryIfPaused() {
        guard case .paused = condition, !opening, files.ring.retry() else { return }
        openInBackground()
    }

    private func adopt(_ result: StateFiles.Opened) {
        switch result.outcome {
        case let .paused(why):
            condition = .paused(why)
            bootWarning = "your saved breaths and settings are unavailable this launch: \(why). Lodestar loads them when the keychain allows it, or at the next launch"
            Log.error("state: paused — \(why); nothing is read or written", [:])
        case let .ready(loaded):
            var merged = loaded
            if unsaved {
                merged = loaded.merging(newer: state)
                merged.breaths.removeAll { deletedWhileUnknown.contains($0.path) }
                if let latest = merged.latestBreath, !merged.breaths.contains(where: { $0.path == latest }) {
                    merged.latestBreath = nil
                }
                Log.info("state: merged what changed while it was unavailable")
            }
            deletedWhileUnknown = []
            state = merged
            if case .paused = condition {
                bootWarning = nil
            }
            condition = .ready
            bootWarning = result.warning ?? bootWarning
            Log.info("state: loaded \(state.breaths.count) breaths, \(state.parked.count) parked")
            if unsaved {
                unsaved = false
                save()
            }
        }
        onSettled?()
    }

    public func save() {
        write(waiting: true)
    }

    private func saveAside() {
        write(waiting: false)
    }

    private func write(waiting: Bool) {
        pendingSave?.cancel()
        pendingSave = nil
        state.version = Lodestar.stateVersion
        guard condition == .ready else {
            unsaved = true
            return
        }
        writesAsked += 1
        let (ticket, files, snapshot, newest) = (writesAsked, files, state, newestWrite)
        newest.value.withLock { $0 = ticket }
        let job: @Sendable () -> SealedValueFile.Written? = {
            guard let data = StateFiles.encode(snapshot) else { return nil }
            let written = files.write(data)
            if written == .written {
                Paths.excludeFromBackup(files.sealedURL)
            }
            return written
        }
        if waiting {
            settle(Self.writes.sync(execute: job), ticket: ticket)
            return
        }
        let store = MainQueueOnly(value: WeakRef(self))
        Self.writes.async {
            guard newest.value.withLock({ $0 }) == ticket else { return }
            let written = job()
            DispatchQueue.main.async { store.value.object?.settle(written, ticket: ticket) }
        }
    }

    public func waitForWrites() {
        Self.writes.sync {}
    }

    private func settle(_ written: SealedValueFile.Written?, ticket: Int) {
        guard ticket > writesSettled else { return }
        writesSettled = ticket
        guard let written else {
            Log.error("state: SAVE FAILING — the state could not be encoded")
            return
        }
        switch written {
        case .written:
            reportedSaveFailure = false
        case .paused:
            unsaved = true
            condition = .paused(files.pauseReason())
            if !reportedSaveFailure {
                reportedSaveFailure = true
                Log.error("state: the key cannot be asked for — breaths are held in memory until it can")
            }
        case let .failed(why):
            unsaved = true
            if !reportedSaveFailure {
                reportedSaveFailure = true
                Log.error("state: SAVE FAILING — breaths are not persisting", ["error": why])
            }
        }
    }

    private func saveSoon() {
        guard pendingSave == nil else { return }
        let store = MainQueueOnly(value: WeakRef(self))
        pendingSave = onMain(after: .milliseconds(500)) {
            guard let self = store.value.object else { return }
            self.pendingSave = nil
            self.saveAside()
        }
    }

    public func breath(at path: String) -> BreathRecord? {
        state.breaths.first { $0.path == path }
    }

    public func isBreathPrefix(_ prefix: String) -> Bool {
        state.breaths.contains { $0.path.hasPrefix(prefix) && $0.path != prefix }
    }

    public func breathWouldShadow(_ path: String) -> String? {
        state.breaths.first { $0.path.hasPrefix(path) && $0.path != path }?.path
    }

    public func setBreath(_ record: BreathRecord) {
        deletedWhileUnknown.remove(record.path)
        state.breaths.removeAll { $0.path == record.path }
        state.breaths.append(record)
        state.latestBreath = record.path
        save()
    }

    public func deleteBreath(at path: String) -> Bool {
        let before = state.breaths.count
        state.breaths.removeAll { $0.path == path }
        if condition != .ready {
            deletedWhileUnknown.insert(path)
        }
        if state.latestBreath == path {
            state.latestBreath = nil
        }
        save()
        return state.breaths.count != before
    }

    public func touchLatestBreath(_ path: String) {
        guard state.latestBreath != path else { return }
        state.latestBreath = path
        saveAside()
    }

    public func rebindBreathMember(path: String, oldID: UInt32, newID: UInt32, title: String) {
        guard let index = state.breaths.firstIndex(where: { $0.path == path }), let memberIndex = state.breaths[index].members.firstIndex(where: { $0.windowID == oldID }) else { return }
        state.breaths[index].members[memberIndex].windowID = newID
        state.breaths[index].members[memberIndex].title = title
        saveAside()
    }

    public var walkStep: Int? {
        state.walkStep
    }

    public var walkCompletedVersion: String? {
        state.walkCompletedVersion
    }

    public var walkDoor: Walk.Door? {
        state.walkDoor.flatMap(Walk.Door.init(rawValue:))
    }

    public func setWalkStep(_ step: Int) {
        state.walkStep = step
        saveSoon()
    }

    public func setWalkDoor(_ door: Walk.Door) {
        state.walkDoor = door.rawValue
        saveSoon()
    }

    public func markWalkCompleted(version: String) {
        state.walkCompletedVersion = version
        save()
    }

    public var editingStyleSettled: Bool {
        state.editingStyleSettled == true
    }

    public func settleEditingStyle() {
        state.editingStyleSettled = true
        save()
    }

    public var editorConsented: Bool {
        state.editorConsentAt != nil
    }

    public func setEditorConsent(_ at: Date?) {
        state.editorConsentAt = at
        save()
    }

    public var draftModelsConsented: Bool {
        state.draftModelsConsentAt != nil
    }

    public func setDraftModelsConsent(_ at: Date?) {
        state.draftModelsConsentAt = at
        save()
    }

    public var dailyCount: DailyCount.Record {
        state.dailyCount ?? DailyCount.Record()
    }

    public func setDailyCount(_ record: DailyCount.Record) {
        guard record != state.dailyCount else { return }
        state.dailyCount = record
        save()
    }

    public var curriculumRecords: [Curriculum.Lesson: Curriculum.Record] {
        var out: [Curriculum.Lesson: Curriculum.Record] = [:]
        for (key, record) in state.curriculum ?? [:] {
            if let lesson = Curriculum.Lesson(rawValue: key) {
                out[lesson] = record
            }
        }
        return out
    }

    public func setCurriculumRecord(_ record: Curriculum.Record, for lesson: Curriculum.Lesson) {
        var map = state.curriculum ?? [:]
        map[lesson.rawValue] = record
        state.curriculum = map
        saveSoon()
    }

    public var meetingSpent: Set<String> {
        Set(state.meetingSpent ?? [])
    }

    public func setMeetingSpent(_ spent: Set<String>) {
        let sorted = spent.sorted()
        guard sorted != (state.meetingSpent ?? []) else { return }
        state.meetingSpent = sorted
        saveSoon()
    }

    public func coachStandingSince(_ id: String, now: Date = Moment.now.date) -> Date {
        var map = state.coachStandingSince ?? [:]
        if let stamped = map[id] {
            return stamped
        }
        map[id] = now
        if map.count > Self.coachStandingCap {
            for key in map.sorted(by: { $0.value < $1.value })
                .prefix(map.count - Self.coachStandingCap).map(\.key)
            {
                map.removeValue(forKey: key)
            }
        }
        state.coachStandingSince = map
        saveSoon()
        return now
    }

    static let coachStandingCap = 64

    public func touchUsage(_ bundleID: String?) {
        guard let bundleID else { return }
        var usage = state.usage ?? [:]
        var record = usage[bundleID] ?? UsageRecord(count: 0, last: .distantPast)
        record.count += 1
        record.last = Moment.now.date
        usage[bundleID] = record
        state.usage = usage
        saveSoon()
    }

    public func usageBoost(_ bundleID: String?) -> Double {
        guard let bundleID, let record = (state.usage ?? [:])[bundleID] else { return 0 }
        let age = Moment.now.date.timeIntervalSince(record.last)
        let recency: Double = age < 3600 ? 4 : age < 86400 ? 2.5 : age < 604_800 ? 1.5 : 0.8
        return min(min(Double(record.count), 12) * recency * 0.25, 6)
    }

    public func setParked(_ spots: [CGWindowID: CGRect]) {
        state.parked = Dictionary(uniqueKeysWithValues: spots.map { (UInt32($0.key), $0.value) })
        state.parkedSession = Lodestar.bootSession
        saveAside()
    }

    public var parkedSpots: [CGWindowID: CGRect] {
        Self.parkedSpots(in: state)
    }

    public func parkedSpotsOnDisk() -> [CGWindowID: CGRect]? {
        let files = files
        guard isKnown, let saved = Self.writes.sync(execute: { files.readSaved() }) else { return nil }
        return Self.parkedSpots(in: saved)
    }

    private static func parkedSpots(in state: PersistedState) -> [CGWindowID: CGRect] {
        guard Lodestar.isCurrentBootSession(state.parkedSession) else {
            if !state.parked.isEmpty {
                Log.info("state: dropping \(state.parked.count) parked spots from an earlier session")
            }
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: state.parked.map { (CGWindowID($0.key), $0.value) })
    }
}
