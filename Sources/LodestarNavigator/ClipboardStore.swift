import AppKit
import CryptoKit
import ImageIO
import LodestarClipboard
import LodestarCore
import LodestarRecords
import LodestarWindows
import Stoic
import StoicSealed
import StoicStore
import StoicTime
import Synchronization
import UniformTypeIdentifiers

package final class ClipboardStore {
    enum Phase: Equatable {
        case opening
        case ready
        case closed
        case unavailable(SealedClipboard.Unavailable)
    }

    static var deletionDelay: TimeInterval {
        get { delays.withLock { $0.deletion } }
        set { delays.withLock { $0.deletion = newValue } }
    }

    static var foldDelay: TimeInterval {
        get { delays.withLock { $0.fold } }
        set { delays.withLock { $0.fold = newValue } }
    }

    private struct Delays {
        var deletion: TimeInterval = 2
        var fold: TimeInterval = 5
        var prune: TimeInterval = 300
    }

    private static let delays = Mutex(Delays())
    static let queuedByteLimit = 512_000_000

    private let root: URL
    private let ring: Vault.Ring
    private let disk: SealedClipboard
    private(set) var generation = 0
    private var index = [Clipboard.Clip]() {
        didSet { generation &+= 1 }
    }

    private(set) var phase = Phase.opening
    private struct Ref {
        var storage: String
        var blobKey: Data
        var key: SealingKey? {
            SealingKey(importing: [UInt8](blobKey))
        }
    }

    private var refs: [String: Ref] = [:]
    private var pendingOps: [ClipboardOp] = []
    private var pendingSave: Task<Void, Never>?
    private let compactionWork = TaskSlot<Void, any Error>(label: "clipboard.fold")
    private var deletionOwed = false
    private(set) var compactions = 0
    private var epoch = 0
    private(set) var bootWarning: String?
    var onNotice: ((String) -> Void)?
    package var onCompacted: (() -> Void)?
    package var onSealing: (() -> Void)?
    package let sealing = Mutex(false)

    private struct Queued {
        var id: String
        var kind: Clipboard.Kind
        var items: [Item]
        var imageData: Data?
        var preview: String
        var sourceBundleID: String?
        var sourceAppName: String?
        var sourceHost: String?
        var lines: Int?
        var characters: Int?
        var created: Date
        var bytes: Int
    }

    private var queued: [Queued] = []
    private var queuedBytes = 0
    private var inFlight: [String: Int] = [:]
    private let unwritten = Mutex<Set<String>>([])
    private let fileReads = Mutex<[String: Int]>([:])

    private let io = DispatchQueue(label: "lodestar.clipboard.io", qos: .utility)
    private let ocr = DispatchQueue(label: "lodestar.clipboard.ocr", qos: .utility)
    private let counting = DispatchQueue(label: "lodestar.clipboard.counts", qos: .utility)
    private let filing = DispatchQueue(label: "lodestar.clipboard.files", qos: .utility, attributes: .concurrent)
    private let checking = DispatchQueue(label: "lodestar.clipboard.presence", qos: .utility, attributes: .concurrent)
    private var presence: [String: [Bool]] = [:]
    private var presenceAsked: Set<String> = []
    private var presenceEpoch = 0
    var readText: (Data) -> String? = { OCRSense.readText(imageData: $0) }
    private var thumbnails: [String: NSImage] = [:]
    private var thumbnailOrder: [String] = []
    static let thumbnailLimit = 48
    private let decoder = DispatchQueue(label: "lodestar.clipboard.thumbnails", qos: .userInitiated)
    private var decoding: Set<String> = []
    private var thumbnailless: Set<String> = []
    private var refreshPending = false
    private(set) var decodes = 0
    var cachedThumbnails: Int {
        thumbnails.count
    }

    var onThumbnail: (() -> Void)?

    var clips: [Clipboard.Clip] {
        index
    }

    private struct Derived {
        let generation: Int
        let recents: [Clipboard.Clip]
        let pins: [Clipboard.Clip]
        let sources: [String: Int]
    }

    private var derived: Derived?
    private(set) var derivations = 0

    private func settled() -> Derived {
        if let derived, derived.generation == generation {
            return derived
        }
        derivations += 1
        let now = Derived(generation: generation, recents: Clipboard.recents(index),
                          pins: Clipboard.pins(index), sources: Clipboard.sourceCounts(index))
        derived = now
        return now
    }

    var recents: [Clipboard.Clip] {
        settled().recents
    }

    var pins: [Clipboard.Clip] {
        settled().pins
    }

    var sourceCounts: [String: Int] {
        settled().sources
    }

    func contains(_ id: String) -> Bool {
        index.contains { $0.id == id }
    }

    func blobURL(for id: String) -> URL? {
        refs[id].map { disk.files.itemURL($0.storage) }
    }

    func thumbURL(for id: String) -> URL? {
        refs[id].map { disk.files.thumbURL($0.storage) }
    }

    func sealedKey(for id: String) -> SealingKey? {
        refs[id]?.key
    }

    func storageName(of id: String) -> String? {
        refs[id]?.storage
    }

    var files: ClipboardFiles {
        disk.files
    }

    package init(root: URL = Paths.clipboard, vault: Vault, fileSystem: any FileSystem = OwnerOnly.fileSystem) {
        self.root = root
        ring = vault.ring(.clipboard)
        disk = SealedClipboard(root: root, ring: ring, fileSystem: fileSystem)
        beginOpening()
    }

    deinit {
        let disk = disk
        io.async { disk.close() }
    }

    var clearRequestFile: URL {
        root.appendingPathComponent("clear-requested")
    }

    private func beginOpening() {
        phase = .opening
        let opening = epoch
        io.async { [weak self] in
            guard let self else { return }
            let result = disk.open()
            let owed = Owed(removals: disk.removalsOwed, fold: disk.needsCompaction)
            DispatchQueue.main.async { self.finishOpening(result, owed: owed, epoch: opening) }
        }
    }

    private struct Owed {
        var removals: Bool
        var fold: Bool
    }

    private func finishOpening(_ result: SealedClipboard.OpenResult, owed: Owed, epoch opening: Int) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard opening == epoch, phase == .opening else { return }
        switch result {
        case let .unavailable(why):
            phase = .unavailable(why)
            sealing.withLock { $0 = false }
            if !queued.isEmpty {
                Log.error("clipboard: \(queued.count) copies made while the history was opening are not kept — it is unavailable",
                          ["why": why.words])
            }
            queued.removeAll()
            queuedBytes = 0
            Log.error("clipboard: the history is unavailable for this launch — \(why.words)")
            onThumbnail?()
        case let .ready(opened):
            index = opened.entries.map(\.clip)
            refs = Dictionary(opened.entries.map { ($0.clip.id, Ref(storage: $0.storage, blobKey: $0.blobKey)) },
                              uniquingKeysWith: { first, _ in first })
            phase = .ready
            sealing.withLock { $0 = true }
            onSealing?()
            if let quarantine = opened.quarantined {
                bootWarning = "clipboard history could not be read, the old index is kept beside it"
                Log.error("clipboard: the older index was set aside as \(quarantine)")
            }
            if let folder = opened.movedAside {
                let notice = "The clipboard history could not be opened: its key is gone. It is kept, unreadable, in \(folder), and a new history starts now"
                bootWarning = notice
                onNotice?(notice)
            }
            let settledSlots = Clipboard.settlingSlots(index)
            if settledSlots != index {
                for (position, clip) in settledSlots.enumerated() where clip != index[position] {
                    index[position] = clip
                    commitChange(at: position)
                }
                Log.info("clipboard", ["keepsakes": "settled into four places"])
            }
            Log.info("clipboard: loaded \(index.count) clips", ["seconds": String(format: "%.2f", opened.seconds),
                                                                "unreadable": opened.unreadable])
            pruneGoneFilesSoon(after: Self.prunePeriod)
            let waiting = queued
            queued.removeAll()
            queuedBytes = 0
            for pending in waiting {
                apply(pending)
            }
            if !waiting.isEmpty {
                Log.info("clipboard: applied \(waiting.count) copies made while it opened")
            }
            if owed.removals {
                deletionOwed = true
                scheduleCompaction(after: Self.deletionDelay)
            } else if owed.fold {
                scheduleCompaction(after: Self.foldDelay)
            }
            onThumbnail?()
        }
    }

    @discardableResult
    func waitUntilOpen(timeout: TimeInterval = 30) -> Phase {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while phase == .opening, ContinuousClock.now < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))
        }
        return phase
    }

    var statusLine: String? {
        switch phase {
        case .opening:
            return "⌂ clipboard history is opening — a moment"
        case let .unavailable(why):
            if why.keychain {
                return "⌂ clipboard history is unavailable — the keychain didn't open\n"
                    + (why.retryable ? "try again after unlocking, or at the next launch" : "it is tried again at the next launch")
            }
            return "⌂ clipboard history is unavailable — \(why.words)\nit is tried again at the next launch"
        case .ready, .closed:
            return nil
        }
    }

    var isPaused: Bool {
        if case .unavailable = phase {
            return true
        }
        return false
    }

    func retryAfterUnlock() {
        guard case let .unavailable(why) = phase, why.retryable, ring.retry() else { return }
        Log.info("clipboard: the keychain may have unlocked — opening the history again")
        beginOpening()
    }

    private func saveSoon() {
        guard pendingSave == nil else { return }
        pendingSave = onMain(after: .milliseconds(500)) { [weak self] in
            guard let self else { return }
            pendingSave = nil
            saveNow()
        }
    }

    private func commit(_ op: ClipboardOp) {
        pendingOps.append(op)
        saveSoon()
    }

    private func entry(for clip: Clipboard.Clip) -> ClipEntry? {
        refs[clip.id].map { ClipEntry(clip: clip, storage: $0.storage, blobKey: $0.blobKey) }
    }

    private func commitChange(at position: Int) {
        guard let entry = entry(for: index[position]) else { return }
        commit(.set(entry))
    }

    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard !pendingOps.isEmpty else { return }
        let ops = pendingOps
        pendingOps = []
        let writing = epoch
        io.async { [weak self] in
            guard let self else { return }
            let failed = unwritten.withLock { $0 }
            let todo = failed.isEmpty ? ops : ops.filter { $0.storages.allSatisfy { !failed.contains($0) } }
            switch disk.append(todo) {
            case .appended:
                if disk.needsCompaction {
                    DispatchQueue.main.async { self.scheduleCompaction(after: Self.foldDelay) }
                }
            case .closed:
                Log.error("clipboard: \(todo.count) changes were not written — the history is not open")
            case let .failed(why):
                Log.error("clipboard: \(todo.count) changes could not be written (\(why)) — tried again shortly")
                DispatchQueue.main.async { [weak self] in
                    guard let store = self, store.epoch == writing else { return }
                    store.pendingOps.insert(contentsOf: todo, at: 0)
                    store.pendingSave?.cancel()
                    store.pendingSave = onMain(after: .seconds(5)) { [weak store] in store?.saveNow() }
                }
            }
        }
    }

    private func scheduleCompaction(after delay: TimeInterval) {
        compactionWork.settle(for: self, after: .seconds(delay)) { $0.compactNow() }
    }

    private func compactNow() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard phase == .ready else { return }
        saveNow()
        io.async { [weak self] in
            guard let self else { return }
            let started = ContinuousClock.now
            switch disk.compact(rotatingKey: true) {
            case let .compacted(records, bytes):
                Log.info("clipboard: folded \(records) records into a snapshot of \(bytes / 1024) KB",
                         ["ms": Int(started.secondsElapsed * 1000)])
                DispatchQueue.main.async {
                    self.deletionOwed = false
                    self.compactions += 1
                    self.onCompacted?()
                }
            case let .notShredded(why):
                Log.error("clipboard: folded, but the old keys could not be retired (\(why)) — tried again in a minute")
                DispatchQueue.main.async { self.scheduleCompaction(after: 60); self.onCompacted?() }
            case let .refused(unreadable):
                Log.error("clipboard: not folded — \(unreadable) sealed values do not open and would be lost")
            case let .failed(why):
                Log.error("clipboard: could not fold the log (\(why)) — tried again in a minute")
                DispatchQueue.main.async { self.scheduleCompaction(after: 60) }
            case .closed:
                break
            }
        }
    }

    func finishForQuit() {
        if phase == .opening {
            waitUntilOpen(timeout: 5)
        }
        saveNow()
        flushIO()
        if deletionOwed || compactionWork.isRunning, phase == .ready {
            compactionWork.cancel()
            let done = io.sync { () -> Bool in
                if case .compacted = self.disk.compact(rotatingKey: true) {
                    return true
                }
                return false
            }
            if done {
                deletionOwed = false
            }
        }
    }

    func compactAndWait() -> Bool {
        saveNow()
        return io.sync {
            if case .compacted = self.disk.compact(rotatingKey: true) {
                return true
            }
            return false
        }
    }

    func close() {
        saveNow()
        io.sync { self.disk.close() }
    }

    static func identity(for data: Data) -> String {
        SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    typealias Item = ClipboardContent.Item

    func record(id: String, kind: Clipboard.Kind, items: [Item],
                imageData: Data?, preview: String,
                sourceBundleID: String?, sourceAppName: String?,
                sourceHost: String? = nil, lines: Int? = nil, characters: Int? = nil)
    {
        guard !items.isEmpty else { return }
        var bytes = 0
        for item in items {
            bytes += item.plain?.count ?? 0
            for native in item.natives {
                bytes += native.data.count
            }
        }
        let arrival = Queued(id: id, kind: kind, items: items, imageData: imageData, preview: preview,
                             sourceBundleID: sourceBundleID, sourceAppName: sourceAppName, sourceHost: sourceHost,
                             lines: lines, characters: characters, created: Moment.now.date, bytes: bytes)
        switch phase {
        case .ready:
            apply(arrival)
        case .opening, .closed:
            guard queuedBytes + bytes <= Self.queuedByteLimit else {
                Log.error("clipboard: a copy was not kept — too much is waiting for the history to open")
                return
            }
            queued.append(arrival)
            queuedBytes += bytes
            if phase == .closed {
                beginOpening()
            }
        case .unavailable:
            return
        }
    }

    private func apply(_ arrival: Queued) {
        let id = arrival.id
        let known = contains(id) && refs[id] != nil
        let ref = refs[id] ?? Ref(storage: ClipboardSealed.newStorage(),
                                  blobKey: Data(SealingKey.generate().exportedForWrapping()))
        refs[id] = ref
        let items = arrival.items
        let imageData = arrival.imageData
        let imageTypes = items.first?.natives.map(\.type) ?? []
        let files = disk.files
        let fileRead = arrival.kind == .file ? beginFileRead(ref.storage) : 0
        inFlight[ref.storage, default: 0] += 1
        io.async { [weak self] in
            guard let self else { return }
            defer { DispatchQueue.main.async { self.finishedWriting(ref.storage) } }
            guard let key = ref.key else { return }
            var needsWrite = true
            if known, case let .items(stored) = files.readBlob(storage: ref.storage, key: key),
               ClipboardContent.sameBytes(stored, items)
            {
                needsWrite = false
            }
            if needsWrite {
                do {
                    try files.writeBlob(storage: ref.storage, key: key, items: items)
                } catch {
                    Log.error("clipboard: could not write a clip (\(error))")
                    if !known {
                        unwritten.withLock { _ = $0.insert(ref.storage) }
                        DispatchQueue.main.async { self.dropUnwritten(id) }
                    }
                    return
                }
            }
            if arrival.kind == .file {
                let urls = Clipboard.fileURLs(in: items)
                if !urls.isEmpty {
                    filing.async { self.readFiles(id, urls: urls, items: items, ref: ref, read: fileRead) }
                }
            }
            if imageData != nil, !known {
                ocr.async { self.caption(id, types: imageTypes, ref: ref) }
            }
            guard let imageData else { return }
            if known, files.hasThumb(storage: ref.storage) {
                return
            }
            guard let thumbnail = Self.thumbnail(from: imageData) else { return }
            Log.attempt("clipboard: could not write a thumbnail") {
                try files.writeThumb(storage: ref.storage, key: key, png: thumbnail)
            }
            let image = Self.decodedImage(from: thumbnail)
            DispatchQueue.main.async {
                if let image {
                    self.cache(image, for: id)
                }
                self.onThumbnail?()
            }
        }

        let clip = Clipboard.Clip(
            id: id, kind: arrival.kind, created: arrival.created,
            sourceBundleID: arrival.sourceBundleID, sourceAppName: arrival.sourceAppName,
            preview: arrival.preview, bytes: arrival.bytes,
            nativeTypes: imageTypes,
            otherItemTypes: items.dropFirst().map { $0.natives.map(\.type) },
            sourceHost: arrival.sourceHost, lines: arrival.lines, characters: arrival.characters,
        )
        index = Clipboard.merging(index, with: clip)
        if let merged = entry(for: index[0]) {
            commit(.front(merged))
        }
    }

    private func finishedWriting(_ storage: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        let left = (inFlight[storage] ?? 1) - 1
        inFlight[storage] = left > 0 ? left : nil
    }

    private func dropUnwritten(_ id: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let ref = refs[id], unwritten.withLock({ $0.contains(ref.storage) }) else { return }
        index.removeAll { $0.id == id }
        refs[id] = nil
        pendingOps.removeAll { $0.storages.contains(ref.storage) }
        onThumbnail?()
    }

    private func beginFileRead(_ storage: String) -> Int {
        fileReads.withLock { reads in
            reads[storage, default: 0] += 1
            return reads[storage] ?? 0
        }
    }

    private func isLatestRead(_ read: Int, of storage: String) -> Bool {
        fileReads.withLock { $0[storage] == read }
    }

    private func readFiles(_ id: String, urls: [URL], items: [ClipboardContent.Item], ref: Ref, read: Int) {
        guard let key = ref.key else { return }
        let files = disk.files
        let bookmarks: [Data?] = items.prefix(Clipboard.fileBookmarksKept).map { item in
            guard let url = Clipboard.fileAddress(in: item).flatMap(Clipboard.fileURL(from:)) else { return nil }
            return FileSense.withDeadline(FileSense.deadline, label: FileSense.Read.place) { Clipboard.bookmark(for: url) }
        }
        DispatchQueue.main.async { self.bookmarksMade(id, bookmarks, storage: ref.storage, read: read) }
        var facts = urls.prefix(Clipboard.fileFactsKept).map { FileSense.fact(for: $0) }
        let early = facts
        DispatchQueue.main.async { self.filesRead(id, facts: early, storage: ref.storage, read: read) }
        var pictures = 0
        for (position, url) in urls.prefix(Clipboard.thumbnailedFiles).enumerated() {
            guard let picture = FileSense.picture(of: url) else { continue }
            guard isLatestRead(read, of: ref.storage) else { return }
            do {
                try files.writeThumb(storage: ref.storage, key: key, png: picture.png, index: position)
            } catch {
                Log.error("clipboard: could not write a file's picture (\(error))")
                continue
            }
            facts[position].pictured = picture.pictured
            pictures += 1
            let image = Self.decodedImage(from: picture.png)
            DispatchQueue.main.async {
                if let image, self.refs[id]?.storage == ref.storage, self.isLatestRead(read, of: ref.storage) {
                    self.cache(image, for: Self.thumbKey(id, position))
                }
                self.refreshSoon()
            }
        }
        let done = facts
        DispatchQueue.main.async { self.filesRead(id, facts: done, storage: ref.storage, read: read) }
        Log.info("clipboard", ["files read": urls.count, "pictures": pictures])
    }

    private func filesRead(_ id: String, facts: [Clipboard.FileFact], storage: String, read: Int) {
        dispatchPrecondition(condition: .onQueue(.main))
        if refs[id]?.storage == storage, !isLatestRead(read, of: storage) {
            return
        }
        guard refs[id]?.storage == storage, let position = index.firstIndex(where: { $0.id == id }),
              index[position].kind == .file
        else {
            if refs.values.allSatisfy({ $0.storage != storage }) {
                let files = disk.files
                io.async { files.remove(storages: [storage]) }
            }
            return
        }
        var facts = facts
        let known = index[position].fileFacts ?? []
        for at in facts.indices where facts[at].pictured == nil && known.indices.contains(at) && known[at].name == facts[at].name {
            facts[at].pictured = known[at].pictured
        }
        guard facts != known else { return }
        index[position].fileFacts = facts
        commitChange(at: position)
        refreshSoon()
    }

    func filesPresent(_ id: String) -> [Bool]? {
        dispatchPrecondition(condition: .onQueue(.main))
        if let known = presence[id] {
            return known
        }
        guard !presenceAsked.contains(id), phase == .ready, let ref = refs[id] else { return nil }
        presenceAsked.insert(id)
        let files = disk.files
        let epoch = presenceEpoch
        let bookmarks = index.first { $0.id == id }?.fileBookmarks ?? []
        checking.async { [weak self] in
            var answer: [URL?]?
            var refreshed: [Int: Data] = [:]
            if let key = ref.key, case let .items(items) = files.readBlob(storage: ref.storage, key: key) {
                answer = items.enumerated().map { item, content in
                    let found = Clipboard.place(bookmark: bookmarks.indices.contains(item) ? bookmarks[item] : nil,
                                                address: Clipboard.fileAddress(in: content))
                    if let fresh = found.bookmark, item < Clipboard.fileBookmarksKept {
                        refreshed[item] = fresh
                    }
                    return found.place.url
                }
            }
            DispatchQueue.main.async { self?.presenceKnown(id, answer, refreshed: refreshed, epoch: epoch) }
        }
        return nil
    }

    func filePaths(_ id: String) -> [URL]? {
        guard filesPresent(id) != nil else { return nil }
        return paths[id]
    }

    private var paths: [String: [URL]] = [:]

    private func presenceKnown(_ id: String, _ answer: [URL?]?, refreshed: [Int: Data], epoch: Int) {
        dispatchPrecondition(condition: .onQueue(.main))
        if !refreshed.isEmpty, let ref = refs[id] {
            keepBookmarks(id, refreshed, storage: ref.storage)
        }
        guard epoch == presenceEpoch else { return }
        guard let answer else { presenceAsked.remove(id); return }
        presence[id] = answer.map { $0 != nil }
        paths[id] = answer.compactMap(\.self)
        refreshSoon()
    }

    private func bookmarksMade(_ id: String, _ bookmarks: [Data?], storage: String, read: Int) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard refs[id]?.storage == storage, isLatestRead(read, of: storage), let position = index.firstIndex(where: { $0.id == id }),
              index[position].kind == .file, bookmarks.contains(where: { $0 != nil }) else { return }
        index[position].fileBookmarks = bookmarks
        commitChange(at: position)
    }

    private func keepBookmarks(_ id: String, _ fresh: [Int: Data], storage: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard refs[id]?.storage == storage, let position = index.firstIndex(where: { $0.id == id }),
              index[position].pastesAsFiles else { return }
        var bookmarks = index[position].fileBookmarks ?? []
        let count = min(index[position].itemCount, Clipboard.fileBookmarksKept)
        if bookmarks.count < count {
            bookmarks += Array(repeating: nil, count: count - bookmarks.count)
        }
        for (item, data) in fresh where bookmarks.indices.contains(item) {
            bookmarks[item] = data
        }
        guard bookmarks != index[position].fileBookmarks else { return }
        index[position].fileBookmarks = bookmarks
        commitChange(at: position)
    }

    var removalsHeld: () -> Bool = { false }
    var prunesGoneFiles = true
    static var prunePeriod: TimeInterval {
        get { delays.withLock { $0.prune } }
        set { delays.withLock { $0.prune = newValue } }
    }

    private var pruneScheduled = false
    private var pruning = false
    private var lookAgain: [() -> Void]?
    private var pruneDue: AnyClock.Instant?

    func pruneGoneFilesSoon(after delay: TimeInterval = 1) {
        let due = Ambient.current.clock.now.advanced(by: .seconds(delay))
        guard prunesGoneFiles, !pruneScheduled || pruneDue.map({ due < $0 }) ?? true else { return }
        pruneScheduled = true
        pruneDue = due
        onMain(after: .seconds(delay)) { [weak self] in
            guard let self, let planned = pruneDue, planned <= Ambient.current.clock.now.advanced(by: .seconds(0.05)) else { return }
            pruneScheduled = false
            pruneDue = nil
            pruneGoneFiles()
        }
    }

    func pruneGoneFiles(completion: (() -> Void)? = nil) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard prunesGoneFiles, phase == .ready else { completion?(); return }
        if pruning {
            lookAgain = (lookAgain ?? []) + [completion ?? {}]
            return
        }
        defer { pruneGoneFilesSoon(after: Self.prunePeriod) }
        guard !removalsHeld() else { completion?(); return }
        let candidates: [(id: String, ref: Ref, bookmarks: [Data?])] = index
            .filter { $0.pastesAsFiles && !$0.isPinned }
            .compactMap { clip in refs[clip.id].map { (clip.id, $0, clip.fileBookmarks ?? []) } }
        guard !candidates.isEmpty else { completion?(); return }
        pruning = true
        let files = disk.files
        checking.async { [weak self] in
            var dead: [(id: String, storage: String)] = []
            var shrunk: [Shrinking] = []
            var refreshed: [String: [Int: Data]] = [:]
            for candidate in candidates {
                guard let key = candidate.ref.key,
                      case let .items(items) = files.readBlob(storage: candidate.ref.storage, key: key),
                      !items.isEmpty else { continue }
                let found = FileSense.withDeadline(FileSense.deadline, label: FileSense.Read.place) {
                    items.enumerated().map { item, content in
                        Clipboard.place(bookmark: candidate.bookmarks.indices.contains(item) ? candidate.bookmarks[item] : nil,
                                        address: Clipboard.fileAddress(in: content))
                    }
                }
                guard let found else { continue }
                for (item, answer) in found.enumerated() {
                    if let fresh = answer.bookmark, item < Clipboard.fileBookmarksKept {
                        refreshed[candidate.id, default: [:]][item] = fresh
                    }
                }
                let kept = found.indices.filter { item in
                    switch found[item].place {
                    case .trashed, .gone: false
                    case .here, .away: true
                    }
                }
                if kept.isEmpty {
                    dead.append((candidate.id, candidate.ref.storage))
                } else if kept.count < found.count {
                    shrunk.append(Shrinking(id: candidate.id, storage: candidate.ref.storage, kept: kept, items: items))
                }
            }
            DispatchQueue.main.async {
                self?.pruned(dead, shrunk: shrunk, refreshed: refreshed, completion: completion)
            }
        }
    }

    private struct Shrinking {
        let id: String
        let storage: String
        let kept: [Int]
        let items: [ClipboardContent.Item]
    }

    private func pruned(_ dead: [(id: String, storage: String)], shrunk: [Shrinking],
                        refreshed: [String: [Int: Data]], completion: (() -> Void)?)
    {
        dispatchPrecondition(condition: .onQueue(.main))
        pruning = false
        for (id, fresh) in refreshed {
            if let ref = refs[id] {
                keepBookmarks(id, fresh, storage: ref.storage)
            }
        }
        let asked = lookAgain
        lookAgain = nil
        defer {
            completion?()
            if let asked {
                pruneGoneFiles { asked.forEach { $0() } }
            }
        }
        guard !removalsHeld() else { return }
        func unchanged(_ id: String, _ storage: String) -> Bool {
            refs[id]?.storage == storage && index.first(where: { $0.id == id })?.isPinned == false
        }
        var made = 0
        for group in shrunk where unchanged(group.id, group.storage) {
            if shrink(group.id, keeping: group.kept, of: group.items) != nil {
                made += 1
            }
        }
        let ids = dead.filter { unchanged($0.id, $0.storage) }.map(\.id)
        if !ids.isEmpty {
            delete(ids)
        }
        if made > 0 || !ids.isEmpty {
            Log.info("clipboard", ["removed cards of gone files": ids.count, "groups made smaller": made])
        }
    }

    func forgetFilePresence() {
        dispatchPrecondition(condition: .onQueue(.main))
        presence.removeAll()
        paths.removeAll()
        presenceAsked.removeAll()
        presenceEpoch &+= 1
    }

    func plainText(_ id: String) -> String? {
        plainData(id).flatMap { String(data: $0, encoding: .utf8) }
    }

    @discardableResult
    func replace(_ clip: Clipboard.Clip, withText text: String) -> Clipboard.Clip? {
        guard phase == .ready, let position = index.firstIndex(where: { $0.id == clip.id }) else { return nil }
        let live = index[position]
        let data = Data(text.utf8)
        let newID = Self.identity(for: data)
        guard newID != live.id else { return live }
        if let twin = keepsake(newID) {
            return yield(live, to: twin)
        }
        let key = SealingKey.generate()
        let fresh = Ref(storage: ClipboardSealed.newStorage(), blobKey: Data(key.exportedForWrapping()))
        do {
            try disk.files.writeBlob(storage: fresh.storage, key: key, items: [.init(plain: data, natives: [])])
        } catch {
            Log.error("clipboard: could not write the edited card (\(error))")
            return nil
        }
        let counted = Clipboard.counts(of: text)
        let replacement = Clipboard.Clip(
            id: newID, kind: .text, created: live.created,
            sourceBundleID: live.sourceBundleID, sourceAppName: live.sourceAppName,
            preview: Clipboard.preview(of: text), bytes: data.count,
            pinnedSlot: live.pinnedSlot, sourceHost: live.sourceHost,
            lines: counted.lines, characters: counted.characters, keptName: live.keptName,
        )
        let storages = [live.id, newID].compactMap { refs[$0]?.storage }
        index = Clipboard.replacing(index, id: live.id, with: replacement)
        if let other = index.indices.first(where: { $0 != position && index[$0].id == newID }) {
            index.remove(at: other)
        }
        refs[live.id] = nil
        refs[newID] = fresh
        let now = index.first { $0.id == newID }
        if let now, let entry = entry(for: now) {
            commit(.replace(old: live.id, entry))
        }
        removeFiles(of: [live.id], storages: storages)
        deletionOwed = true
        scheduleCompaction(after: Self.deletionDelay)
        return now
    }

    private func keepsake(_ id: String) -> Clipboard.Clip? {
        index.first { $0.id == id && $0.isPinned }
    }

    private func yield(_ live: Clipboard.Clip, to twin: Clipboard.Clip) -> Clipboard.Clip? {
        guard !live.isPinned else { return nil }
        delete(live.id)
        return twin
    }

    func isAnotherKeepsake(_ text: String, than clip: Clipboard.Clip) -> Bool {
        keepsake(Self.identity(for: Data(text.utf8))).map { $0.id != clip.id } ?? false
    }

    @discardableResult
    func shrink(_ id: String, keeping kept: [Int], of items: [ClipboardContent.Item]) -> Clipboard.Clip? {
        guard phase == .ready, let position = index.firstIndex(where: { $0.id == id }) else { return nil }
        let live = index[position]
        let kept = kept.filter { items.indices.contains($0) }
        let remaining = kept.map { items[$0] }
        guard !remaining.isEmpty, remaining.count < items.count else { return nil }
        let newID = Self.identity(for: Clipboard.identityData(of: remaining, kind: .file))
        guard newID != live.id else { return live }
        if let twin = keepsake(newID) {
            return yield(live, to: twin)
        }
        let key = SealingKey.generate()
        let fresh = Ref(storage: ClipboardSealed.newStorage(), blobKey: Data(key.exportedForWrapping()))
        do {
            try disk.files.writeBlob(storage: fresh.storage, key: key, items: remaining)
        } catch {
            Log.error("clipboard: could not write the card of the files that remain (\(error))")
            return nil
        }
        let readable = remaining.compactMap { item in
            item.plain.flatMap { String(data: $0, encoding: .utf8) }
                ?? Clipboard.fileAddress(in: item).flatMap(Clipboard.fileURL(from:))?.path
        }.joined(separator: "\n")
        let facts = live.fileFacts.map { all in
            kept.filter { all.indices.contains($0) }.map { position -> Clipboard.FileFact in
                var fact = all[position]
                fact.pictured = nil
                return fact
            }
        }
        let bookmarks = live.fileBookmarks.map { all in kept.map { all.indices.contains($0) ? all[$0] : nil } }
        let bytes = remaining.reduce(0) { sum, item in
            sum + (item.plain?.count ?? 0) + item.natives.reduce(0) { $0 + $1.data.count }
        }
        let replacement = Clipboard.Clip(
            id: newID, kind: .file, created: live.created,
            sourceBundleID: live.sourceBundleID, sourceAppName: live.sourceAppName,
            preview: Clipboard.preview(of: readable), bytes: bytes,
            nativeTypes: remaining[0].natives.map(\.type),
            otherItemTypes: remaining.dropFirst().map { $0.natives.map(\.type) },
            pinnedSlot: live.pinnedSlot, sourceHost: live.sourceHost, keptName: live.keptName,
            fileFacts: facts, fileBookmarks: bookmarks,
        )
        let storages = [live.id, newID].compactMap { refs[$0]?.storage }
        index = Clipboard.replacing(index, id: live.id, with: replacement)
        if let other = index.indices.first(where: { $0 != position && index[$0].id == newID }) {
            index.remove(at: other)
        }
        refs[live.id] = nil
        refs[newID] = fresh
        let now = index.first { $0.id == newID }
        if let now, let entry = entry(for: now) {
            commit(.replace(old: live.id, entry))
        }
        removeFiles(of: [live.id], storages: storages)
        deletionOwed = true
        scheduleCompaction(after: Self.deletionDelay)
        let urls = Clipboard.fileURLs(in: remaining)
        if !urls.isEmpty {
            let read = beginFileRead(fresh.storage)
            filing.async { self.readFiles(newID, urls: urls, items: remaining, ref: fresh, read: read) }
        }
        return now
    }

    @discardableResult
    func fileEdit(from clip: Clipboard.Clip, text: String) -> Clipboard.Clip? {
        file(text: text, source: clip)
    }

    @discardableResult
    func file(text: String, source: Clipboard.Clip? = nil) -> Clipboard.Clip? {
        guard phase == .ready else { return nil }
        let data = Data(text.utf8)
        guard !data.isEmpty else { return nil }
        let newID = Self.identity(for: data)
        if let kept = keepsake(newID) {
            return kept
        }
        let known = refs[newID]
        let key = known?.key ?? SealingKey.generate()
        let ref = known ?? Ref(storage: ClipboardSealed.newStorage(), blobKey: Data(key.exportedForWrapping()))
        do {
            try disk.files.writeBlob(storage: ref.storage, key: key, items: [.init(plain: data, natives: [])])
        } catch {
            Log.error("clipboard: could not write the kept edit (\(error))")
            return nil
        }
        refs[newID] = ref
        let counted = Clipboard.counts(of: text)
        let kept = Clipboard.Clip(
            id: newID, kind: .text, created: Moment.now.date,
            sourceBundleID: source?.sourceBundleID, sourceAppName: source?.sourceAppName,
            preview: Clipboard.preview(of: text), bytes: data.count,
            sourceHost: source?.sourceHost,
            lines: counted.lines, characters: counted.characters,
        )
        index = Clipboard.merging(index, with: kept)
        if let merged = entry(for: index[0]) {
            commit(.front(merged))
        }
        return kept
    }

    func backfillCounts(limit: Int = 2000, completion: (() -> Void)? = nil) {
        guard phase == .ready else { completion?(); return }
        let wanted = index.filter { $0.kind == .text && $0.lines == nil }.prefix(limit)
            .compactMap { clip in refs[clip.id].map { (id: clip.id, ref: $0) } }
        guard !wanted.isEmpty else { completion?(); return }
        let files = disk.files
        counting.async { [weak self] in
            guard let self else { return }
            var counted: [String: (lines: Int, characters: Int)] = [:]
            for (id, ref) in wanted {
                guard let text = Self.readPlain(ref, files).flatMap({ String(data: $0, encoding: .utf8) }) else { continue }
                counted[id] = Clipboard.counts(of: text)
            }
            DispatchQueue.main.async {
                for (position, clip) in self.index.enumerated() {
                    guard let counts = counted[clip.id] else { continue }
                    self.index[position].lines = counts.lines
                    self.index[position].characters = counts.characters
                    self.commitChange(at: position)
                }
                if !counted.isEmpty {
                    Log.info("clipboard: counted \(counted.count) cards")
                }
                completion?()
            }
        }
    }

    func count(id: String, text: String) {
        counting.async { [weak self] in
            let counted = Clipboard.counts(of: text)
            DispatchQueue.main.async { self?.counted(id, counted) }
        }
    }

    private func counted(_ id: String, _ counts: (lines: Int, characters: Int)) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let position = index.firstIndex(where: { $0.id == id }) else { return }
        index[position].lines = counts.lines
        index[position].characters = counts.characters
        commitChange(at: position)
        onThumbnail?()
    }

    func captionImagesLackingText(limit: Int = 500) {
        guard phase == .ready else { return }
        let pending = index.filter {
            $0.kind == .image && !$0.preview.contains("\n")
        }.prefix(limit)
        let jobs = pending.compactMap { clip in
            refs[clip.id].map { (id: clip.id, types: clip.itemTypes.first ?? [], ref: $0) }
        }
        guard !jobs.isEmpty else { return }
        captionBacklog(jobs[...], captioned: 0, of: jobs.count)
    }

    private func captionBacklog(_ jobs: ArraySlice<(id: String, types: [String], ref: Ref)>,
                                captioned: Int, of total: Int)
    {
        ocr.async { [weak self] in
            guard let self else { return }
            guard let job = jobs.first else {
                Log.info("clipboard: captioned \(captioned) of \(total) images already in the history")
                return
            }
            let read = caption(job.id, types: job.types, ref: job.ref)
            captionBacklog(jobs.dropFirst(), captioned: captioned + (read ? 1 : 0), of: total)
        }
    }

    @discardableResult
    private func caption(_ id: String, types: [String], ref: Ref) -> Bool {
        let offset = types.firstIndex {
            $0 == NSPasteboard.PasteboardType.png.rawValue
                || $0 == NSPasteboard.PasteboardType.tiff.rawValue
        } ?? 0
        guard let key = ref.key, case let .items(items) = disk.files.readBlob(storage: ref.storage, key: key),
              let natives = items.first?.natives, natives.indices.contains(offset),
              let text = readText(natives[offset].data) else { return false }
        DispatchQueue.main.async { [weak self] in self?.caption(id, with: text) }
        return true
    }

    private func caption(_ id: String, with text: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let position = index.firstIndex(where: { $0.id == id }) else { return }
        index[position].preview = Clipboard.captioned(index[position].preview, with: text)
        commitChange(at: position)
        onThumbnail?()
    }

    static func pixelSize(of data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
              as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat
        else { return nil }
        return CGSize(width: width, height: height)
    }

    static func thumbnail(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let out = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(
                  out, "public.png" as CFString, 1, nil,
              )
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    static func decodedImage(from data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(
                  source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary,
              )
        else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    static func thumbKey(_ id: String, _ index: Int) -> String {
        index == 0 ? id : "\(id)#\(index)"
    }

    func thumbnail(for id: String, index picture: Int = 0) -> NSImage? {
        let key = Self.thumbKey(id, picture)
        if let cached = thumbnails[key] {
            cache(cached, for: key)
            return cached
        }
        guard !decoding.contains(key), !thumbnailless.contains(key), let ref = refs[id] else { return nil }
        decoding.insert(key)
        decodes += 1
        let files = disk.files
        decoder.async { [weak self] in
            let image = ref.key.flatMap { files.readThumb(storage: ref.storage, key: $0, index: picture) }
                .flatMap(Self.decodedImage(from:))
            DispatchQueue.main.async { self?.decoded(image, for: id, key: key) }
        }
        return nil
    }

    private func decoded(_ image: NSImage?, for id: String, key: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        decoding.remove(key)
        guard contains(id) else { return }
        guard let image else {
            if thumbnails[key] == nil {
                thumbnailless.insert(key)
            }
            return
        }
        cache(image, for: key)
        refreshSoon()
    }

    private func refreshSoon() {
        guard !refreshPending else { return }
        refreshPending = true
        onMain(after: .milliseconds(30)) { [weak self] in
            self?.refreshPending = false
            self?.onThumbnail?()
        }
    }

    private func cache(_ image: NSImage, for key: String) {
        thumbnailless.remove(key)
        thumbnails[key] = image
        thumbnailOrder.removeAll { $0 == key }
        thumbnailOrder.append(key)
        while thumbnailOrder.count > Self.thumbnailLimit {
            thumbnails.removeValue(forKey: thumbnailOrder.removeFirst())
        }
    }

    private func openBlob(_ id: String) -> [Item]? {
        guard phase == .ready, let ref = refs[id], let key = ref.key else { return nil }
        if inFlight[ref.storage] != nil {
            io.sync {}
        }
        switch disk.files.readBlob(storage: ref.storage, key: key) {
        case let .items(items):
            return items
        case .missing:
            return nil
        case let .unreadable(why):
            Log.error("clipboard: a clip would not open (\(why))")
            return nil
        }
    }

    private static func readPlain(_ ref: Ref, _ files: ClipboardFiles) -> Data? {
        guard let key = ref.key, case let .items(items) = files.readBlob(storage: ref.storage, key: key) else { return nil }
        return items.first?.plain
    }

    func plainData(_ id: String, item: Int = 0) -> Data? {
        guard let items = openBlob(id), items.indices.contains(item) else { return nil }
        return items[item].plain
    }

    func nativeData(_ clip: Clipboard.Clip, item: Int = 0) -> [(type: String, data: Data)] {
        guard clip.itemTypes.indices.contains(item), let items = openBlob(clip.id), items.indices.contains(item)
        else { return [] }
        return items[item].natives
    }

    func itemData(_ clip: Clipboard.Clip) -> [Item] {
        openBlob(clip.id) ?? []
    }

    func pin(_ id: String) -> Bool {
        guard let position = index.firstIndex(where: { $0.id == id }) else { return false }
        guard index[position].pinnedSlot == nil else { return true }
        let taken = Set(index.compactMap(\.pinnedSlot))
        guard let slot = Clipboard.nextFreeSlot(taken: taken) else { return false }
        index[position].pinnedSlot = slot
        commitChange(at: position)
        return true
    }

    func unpin(_ id: String) {
        guard let position = index.firstIndex(where: { $0.id == id }) else { return }
        index[position].pinnedSlot = nil
        index[position].keptName = nil
        commitChange(at: position)
    }

    func name(_ id: String, _ name: String?) {
        guard let position = index.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        index[position].keptName = (trimmed?.isEmpty ?? true) ? nil : trimmed
        commitChange(at: position)
    }

    @discardableResult
    func place(_ id: String, at slot: Int) -> (id: String, name: String?)? {
        guard (1 ... Clipboard.pinSlots).contains(slot),
              let position = index.firstIndex(where: { $0.id == id }) else { return nil }
        var displaced: (id: String, name: String?)?
        if let other = index.firstIndex(where: { $0.pinnedSlot == slot }), other != position {
            displaced = (index[other].id, index[other].keptName)
            index[other].pinnedSlot = nil
            index[other].keptName = nil
            commitChange(at: other)
        }
        index[position].pinnedSlot = slot
        commitChange(at: position)
        return displaced
    }

    func keepsakes() -> [String: (slot: Int, name: String?)] {
        var out: [String: (slot: Int, name: String?)] = [:]
        for clip in index {
            if let slot = clip.pinnedSlot {
                out[clip.id] = (slot, clip.keptName)
            }
        }
        return out
    }

    func restoreKeepsakes(_ snapshot: [String: (slot: Int, name: String?)]) {
        for position in index.indices {
            if let was = snapshot[index[position].id] {
                guard index[position].pinnedSlot != was.slot || index[position].keptName != was.name else { continue }
                index[position].pinnedSlot = was.slot
                index[position].keptName = was.name
                commitChange(at: position)
            } else if index[position].pinnedSlot != nil {
                index[position].pinnedSlot = nil
                index[position].keptName = nil
                commitChange(at: position)
            }
        }
    }

    func move(_ id: String, to slot: Int) {
        guard (1 ... Clipboard.pinSlots).contains(slot),
              let position = index.firstIndex(where: { $0.id == id }),
              let from = index[position].pinnedSlot, from != slot else { return }
        if let other = index.firstIndex(where: { $0.pinnedSlot == slot }) {
            index[other].pinnedSlot = from
            commitChange(at: other)
        }
        index[position].pinnedSlot = slot
        commitChange(at: position)
    }

    func delete(_ id: String) {
        delete([id])
    }

    private func delete(_ ids: [String]) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard phase == .ready else { return }
        let gone = Set(ids)
        var storages = ids.compactMap { refs[$0]?.storage }
        index.removeAll { gone.contains($0.id) }
        for id in ids {
            refs[id] = nil
        }
        var recorded = ids
        for op in pendingOps.reversed() {
            guard case let .replace(old, entry) = op, storages.contains(entry.storage), refs[old] == nil else { continue }
            recorded.append(old)
            storages += pendingOps.flatMap { $0.storages(of: old) }
        }
        pendingOps.removeAll { $0.storages.contains { storages.contains($0) } }
        commit(.delete(recorded))
        removeFiles(of: ids, storages: storages)
        deletionOwed = true
        scheduleCompaction(after: Self.deletionDelay)
    }

    func flushIO() {
        io.sync {}
    }

    func flushBackground() {
        filing.sync(flags: .barrier) {}
        checking.sync(flags: .barrier) {}
        decoder.sync {}
        counting.sync {}
        ocr.sync {}
        io.sync {}
    }

    private func removeFiles(of ids: [String], storages: [String]) {
        dispatchPrecondition(condition: .onQueue(.main))
        let keys = Set(ids.flatMap { id in (0 ..< Clipboard.thumbnailedFiles).map { Self.thumbKey(id, $0) } })
        for key in keys {
            thumbnails[key] = nil
            thumbnailless.remove(key)
        }
        for id in ids {
            presence[id] = nil
            paths[id] = nil
            presenceAsked.remove(id)
        }
        thumbnailOrder.removeAll { keys.contains($0) }
        fileReads.withLock { reads in
            for storage in storages {
                reads[storage] = nil
            }
        }
        let files = disk.files
        io.async { files.remove(storages: storages) }
    }

    func consumeClearRequest() -> Bool {
        guard FileManager.default.fileExists(atPath: clearRequestFile.path) else { return false }
        Log.attemptUnlessAbsent("clipboard: could not remove the clear request") {
            try FileManager.default.removeItem(at: clearRequestFile)
        }
        return true
    }

    func requestClear() {
        Self.requestClearOnDisk(root: root)
    }

    package static func requestClearOnDisk(root: URL = Paths.clipboard) {
        Log.attempt("clipboard: could not make the folder for the clear request") {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        Log.attempt("clipboard: could not write the clear request") {
            try Data().write(to: root.appendingPathComponent("clear-requested"))
        }
    }

    @discardableResult
    func clearAll() -> Bool {
        if isPaused {
            return false
        }
        epoch += 1
        index = []
        refs = [:]
        derived = nil
        queued.removeAll()
        queuedBytes = 0
        pendingOps.removeAll()
        pendingSave?.cancel()
        pendingSave = nil
        compactionWork.cancel()
        deletionOwed = false
        thumbnails.removeAll()
        thumbnailOrder.removeAll()
        thumbnailless.removeAll()
        decoding.removeAll()
        forgetFilePresence()
        unwritten.withLock { $0.removeAll() }
        phase = .closed
        sealing.withLock { $0 = false }
        io.async { [disk] in
            disk.clear()
        }
        return true
    }

    @discardableResult
    func clearAllAndWait() -> Bool {
        let cleared = clearAll()
        flushIO()
        return cleared
    }

    package enum ClearedOnDisk: Equatable {
        case cleared
        case clearedKeyKept
        case refused(String)
    }

    package static func clearOnDisk(root: URL = Paths.clipboard, vault: Vault) -> ClearedOnDisk {
        let ring = vault.ring(.clipboard)
        if ring.existing() == nil, case let .paused(why) = ring.availability {
            return .refused(why.words)
        }
        return SealedClipboard(root: root, ring: ring).clear() ? .cleared : .clearedKeyKept
    }

    func trim(maxBytes: Int, maxItems: Int) {
        let doomed = Clipboard.trim(index, maxBytes: maxBytes, maxItems: maxItems)
        guard !doomed.isEmpty else { return }
        delete(doomed)
        Log.info("clipboard: trimmed \(doomed.count) clips")
    }
}

extension NSImage {
    func pngData() -> Data? {
        guard let tiff = tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
