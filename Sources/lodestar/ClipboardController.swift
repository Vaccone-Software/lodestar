import AppKit
import Carbon.HIToolbox
import LodestarCore
import Synchronization

/// Watching the pasteboard, and putting things back on it.
///
/// macOS has no pasteboard-change notification, so this polls `changeCount`
/// — an integer read, cheap enough to do several times a second. Everything
/// expensive (writing representations, building thumbnails) happens off the
/// main thread; everything sensitive is refused before it is ever read.
final class ClipboardController {
    /// Is a field blocking synthetic input (Secure Keyboard Entry)? The
    /// system's answer in the app; the stage's own in the tests, so a
    /// locked screen (loginwindow holds it) cannot fail a paste scenario.
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }

    private let store: ClipboardStore

    /// A clipboard index that had to be quarantined at boot. Surfaced
    /// beside the state store's warning — history vanishing without a
    /// word is exactly the kind of silence that makes a tool untrustworthy.
    var bootWarning: String? { store.bootWarning }
    private var poll: Timer?
    private var lastChangeCount = SystemEvents.pasteboard.changeCount
    private var clearPollTick = 0
    /// Our own writes must not read back as new copies, or pasting would
    /// silently reorder the list it is supposed to leave alone.
    private var selfWrittenChangeCount = -1

    var flash: (String) -> Void = { _ in }
    /// Fired after a clip is recorded, so an open strip can show it at once.
    var onCapture: (() -> Void)?
    /// A copy the hand made, recorded: the Keep walk's first step.
    var onCopied: (() -> Void)?
    /// The board a paste writes and the keystroke that lands it — the
    /// system's, except under a test run, where a paste goes onto the run's
    /// own board, the one the copies are read from, and never onto the
    /// general one.
    var pasteboard: NSPasteboard = SystemEvents.pasteboard
    lazy var postPaste: () -> Void = { [weak self] in self?.synthesizePaste() }
    lazy var postMove: () -> Void = { [weak self] in self?.synthesizePaste(flags: [.maskCommand, .maskAlternate]) }
    var excludedApps: Set<String> = []
    var excludedPatterns: [String] = []
    /// The app in front, which a copy is credited to and a paste is aimed
    /// at: the workspace's answer, and the tests' own, so what the person
    /// has open while the suite runs (a password manager, whose copies are
    /// never kept) does not decide what a test sees.
    var frontmost: () -> (bundleID: String?, name: String?) = {
        let app = NSWorkspace.shared.frontmostApplication
        return (app?.bundleIdentifier, app?.localizedName)
    }
    var maxBytes = 500_000_000
    /// Where a saved image lands unless the typed name says otherwise.
    var saveFolder = "~/Downloads"
    /// The home folder `~` stands for; the stage points it elsewhere.
    var home = Paths.userHome.path
    /// The last file a save wrote, for the tests.
    private(set) var lastSavedPath: String?
    /// A guard on the design, not on the user: the index lives in memory
    /// and a byte ceiling alone does not bound how many text clips fit.
    private let maxItems = 10_000
    private let maxItemBytes = 20_000_000
    /// Texts up to this many bytes are counted at capture, on the main
    /// thread, in a few milliseconds; longer ones after the card exists.
    static let countedInlineLimit = 256_000
    /// Where the PNGs written for terminal pastes live, and which of them
    /// this run wrote, oldest first.
    var handover = HandoverFolder()
    private var handedOverFiles: [URL] = []
    private static let handedOverLimit = 8

    init(store: ClipboardStore) {
        self.store = store
        store.onThumbnail = { [weak self] in self?.onCapture?() }
        // Said once, a few seconds after the launch's own flash: a history that
        // had to be moved aside is not a thing to learn from a log.
        store.onNotice = { [weak self] text in
            onMain(after: .seconds(3)) { [weak self] in self?.flash("⚠ \(text)") }
        }
    }

    var history: ClipboardStore { store }

    /// Follow the config. Turning the clipboard off has to stop the
    /// recording, not just take ⇧⌘V away — a user who disables a clipboard
    /// history and finds it still filing every copy has been told one thing
    /// and given another.
    /// Settings' Clear history: the same clear the CLI asks for, done here.
    func clearHistory() {
        guard store.clearAll() else {
            flash("✕ Nothing was cleared — the keychain didn't open\nit is not asked again until you unlock, or at the next launch")
            return
        }
        onCapture?()
        flash("⌂ Keep cleared")
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != (poll != nil) else { return }
        enabled ? start() : stop()
    }

    func start() {
        // What is already on the pasteboard stays off the record. The
        // app-exclusion promise is "never written", and it can only be
        // kept by asking who is frontmost — an answer that means nothing
        // for a clip copied before this process existed. The clip is
        // still on the pasteboard and pastes as ever; only the history
        // declines it. The price is one absent card after a restart; the
        // alternative recorded from excluded apps whenever a restart
        // followed the copy.
        lastChangeCount = SystemEvents.pasteboard.changeCount
        poll = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            self?.capture()
        }
        // A tenth of a second of slack lets the system fold these three
        // wakeups a second into timers it was firing anyway; a copy is
        // still on a card within half a second.
        poll?.tolerance = 0.1
        // The screenshots already in the history learn their captions
        // once, well after boot has settled and off the main thread.
        onMain(after: .seconds(30)) { [weak self] in
            self?.store.captionImagesLackingText()
            self?.store.backfillCounts()
        }
    }

    /// Quit: the last copy's index entry is on disk before the process
    /// ends. The index was written half a second after a copy, on a
    /// background queue, and quit never waited for either.
    func flushForQuit() {
        reader.stop()
        store.finishForQuit()
        handover.sweep()
        handedOverFiles.removeAll()
    }

    /// At launch: whatever a run that did not quit cleanly left in the
    /// handover folder, and the files earlier builds left loose in the
    /// temporary directory, are gone before anything is pasted.
    func sweepHandover() {
        handover.sweep()
    }

    /// The screen unlocked: a history paused for a locked keychain asks again.
    func keychainMayHaveUnlocked() {
        store.retryAfterUnlock()
    }

    func stop() {
        poll?.invalidate()
        poll = nil
        reader.stop()
    }

    /// A poller with a weak self outlives its owner on the run loop,
    /// firing into nothing three times a second forever; the harness
    /// builds hundreds of these.
    deinit { stop() }

    // MARK: - Capture

    /// The poll's body, internal so a test or the benchmark can take a
    /// copy without waiting for the timer.
    func capture() {
        // The clear-request flag is a file stat; at the poll's 0.35s
        // cadence that was three stats a second forever. Every eighth
        // tick keeps a CLI clear landing within ~3 seconds.
        clearPollTick += 1
        if clearPollTick >= 8 {
            clearPollTick = 0
            if store.consumeClearRequest() {
                clearHistory()
            }
        }
        let board = SystemEvents.pasteboard
        let count = board.changeCount
        // A change already read is read again only while it read as
        // nothing yet (see `unfilled`), and only so many times.
        let rereading = unfilled.map { $0.count == count && $0.rereads < Self.unfilledRereads } ?? false
        guard count != lastChangeCount || rereading else { return }
        if rereading { unfilled?.rereads += 1 }
        // One read at a time. The count is left unseen, so the next tick
        // asks again once the read under way has answered.
        guard !reader.busy else { return }
        // The history is paused (its key cannot be asked for): nothing is
        // read from the board, let alone kept, and the change is left
        // unspent, so a copy made while it was paused (one from the phone
        // while the screen was locked) is kept by the first tick after the
        // history opens again, not lost to the tick that saw it first.
        guard !store.isPaused else { return }
        lastChangeCount = count
        guard count != selfWrittenChangeCount else { return }
        // The read is the reader's, not this thread's (PasteboardReader):
        // a type an app provides lazily — a promise, a Finder file, a copy
        // from another device — makes it wait on that app or the network,
        // and on main that wait held the key tap. A slow one says so, by
        // its shape, wherever it happened.
        let captureStarted = ContinuousClock.now
        let source = frontmost()
        reader.read(sourceBundleID: source.bundleID, excludedApps: excludedApps) { [weak self] snapshot in
            guard let self, let snapshot else { return }
            let ms = Int(captureStarted.secondsElapsed * 1000)
            if ms >= 250 {
                Log.info("clipboard", ["slow-capture-ms": ms, "items": snapshot.items.count,
                                       "types": snapshot.items.reduce(0) { $0 + $1.types.count }])
            }
            self.file(snapshot, source: source)
        }
    }

    /// A change that read as nothing yet: the board cleared and not yet
    /// written, or items whose data their app had not provided. Writing
    /// after a clear does not move the change count (measured), so a read
    /// that spent the change there never saw the copy that followed. Such a
    /// change is read again on the next ticks, `unfilledRereads` times at
    /// most (about seven seconds at the poll's pace), and then let be.
    private var unfilled: (count: Int, rereads: Int)?
    static let unfilledRereads = 20

    /// A copy's types for the log, each named once, at most a dozen.
    static func typeList(_ items: [PasteboardSnapshot.Item]) -> String {
        var seen: [String] = []
        for type in items.flatMap(\.types) where !seen.contains(type) { seen.append(type) }
        let shown = seen.prefix(12).joined(separator: ",")
        return seen.count > 12 ? shown + ",+\(seen.count - 12)" : shown
    }

    /// Where the reads happen: in the reader service in the app, here on
    /// main under the tests, whose copies are read the moment they are made.
    lazy var reader: PasteboardReading = InProcessPasteboardReader()

    /// A copy, read: judged, and kept or refused, on main.
    private func file(_ snapshot: PasteboardSnapshot, source: (bundleID: String?, name: String?)) {
        // The board moved on while the reader read it: what it read is the
        // newer copy, and its count is the one now seen. A paste of our own
        // is never a copy, however late the reader says so.
        if snapshot.changeCount != lastChangeCount { lastChangeCount = max(lastChangeCount, snapshot.changeCount) }
        guard snapshot.changeCount != selfWrittenChangeCount else { return }
        guard !store.isPaused else { return }
        // A copy is not always one thing. Three files selected in Finder
        // arrive as three items, and reading only the first filed a third
        // of what was copied — a card that pasted one file where three
        // were meant, which is worse than the copy having missed.
        let boardItems = snapshot.items
        // Nothing readable yet: the change is read again rather than spent.
        let hasData = boardItems.contains { $0.plain != nil || $0.fileURL != nil || !$0.natives.isEmpty }
        guard snapshot.refusal != nil || hasData else {
            if unfilled?.count != snapshot.changeCount { unfilled = (snapshot.changeCount, 0) }
            if unfilled!.rereads >= Self.unfilledRereads {
                Log.info("clipboard", ["unread": boardItems.isEmpty ? "empty board" : "no data",
                                       "types": Self.typeList(boardItems), "source": source.bundleID ?? "none"])
            }
            return
        }
        unfilled = nil

        // Before a single byte: a concealed clip, or one from an app the
        // user excluded, is none of our business and was never read at
        // all — not merely left unwritten. The reader decides that from
        // the types, with every item's types in hand before any content,
        // so one concealed item conceals the whole copy.
        if let refusal = snapshot.refusal {
            Log.info("clipboard", ["refused": refusal, "types": Self.typeList(boardItems),
                                   "source": source.bundleID ?? "none",
                                   "declared": snapshot.declaredSource ?? "none"])
            return
        }
        let types = boardItems.flatMap(\.types)

        // What each item pastes as text, and — separately — what it can be
        // read and searched by. They part company for a file: its URL is
        // text on the board, so the card can show a path and the search
        // can find it by name, while what gets stored and pasted stays the
        // file itself. Deriving one from the other would turn a copied
        // file into a copied string.
        let plainTexts = boardItems.map(\.plain)
        let readableTexts = boardItems.enumerated().map { offset, item in
            plainTexts[offset] ?? item.fileURL.flatMap { URL(string: $0)?.path }
        }

        // Our own handover file, coming back around after a terminal paste.
        if boardItems.count == 1, Clipboard.isOwnHandoverPath(
            plainTexts[0], temporaryDirectory: FileManager.default.temporaryDirectory.path
        ) { return }

        // Everything the copy weighs, judged before anything is written.
        var bytes = 0
        var items: [ClipboardStore.Item] = []
        for (offset, boardItem) in boardItems.enumerated() {
            let plain = plainTexts[offset].map { Data($0.utf8) }
            let natives = boardItem.natives.map { (type: $0.type, data: $0.data) }
            bytes += natives.reduce(0) { $0 + $1.data.count }
            bytes += plain?.count ?? 0
            items.append(.init(plain: plain, natives: natives))
        }

        let readable = readableTexts.compactMap { $0 }.joined(separator: "\n")
        if let refusal = Clipboard.refusal(
            types: types, sourceBundleID: source.bundleID,
            text: readableTexts.contains(where: { $0 != nil }) ? readable : nil, bytes: bytes,
            excludedApps: excludedApps, excludedPatterns: excludedPatterns,
            maxItemBytes: maxItemBytes
        ) {
            // Never log the content — only why it was refused.
            Log.info("clipboard", ["refused": "\(refusal)", "types": Self.typeList(boardItems),
                                   "source": source.bundleID ?? "none"])
            return
        }

        // The image's own bytes, never a decoded NSImage: the size for the
        // preview comes out of the file header and the thumbnail is
        // downsampled from the same source, so a 40MB screenshot is never
        // fully decoded just to be filed.
        let imageData = Clipboard.picture(among: items[0].natives)?.data

        let identity = Clipboard.identityData(items: items.map { item in
            item.plain ?? item.natives.first?.data ?? Data()
        })
        guard !identity.isEmpty else { return }
        let id = ClipboardStore.identity(for: identity)

        // A restore is not a copy. A clipboard manager putting the
        // previous contents back after a paste of its own marks them, and
        // the card is already in the history: promoting it would reorder
        // the list for something the hand never copied.
        if Clipboard.isRestore(types: types), store.contains(id) {
            Log.info("clipboard", ["restore": "kept in place"])
            return
        }

        let preview = readable.isEmpty
            ? (imageData.flatMap { ClipboardStore.pixelSize(of: $0) }
                .map { Clipboard.imagePreview(width: Int($0.width), height: Int($0.height)) }
                ?? "clip")
            : Clipboard.preview(of: readable)
        // The page a browser copy came from, host only — read from the
        // type Chromium leaves beside the copy, and nothing for anything
        // that did not come from a page.
        let sourceHost = Clipboard.sourceHost(fromURL: snapshot.sourceURL)
        // What the copy is. A picture is read first, as it always was; a
        // copy is files only when every item on the board is a file's
        // address, and anything else is text.
        let kind: Clipboard.Kind = imageData != nil ? .image
            : Clipboard.kind(ofCopy: boardItems.map(\.types)) == .file ? .file : .text
        // How long the text is, said once at capture so the card can say
        // when it holds more than it shows. Counting characters is a pass
        // over every one of them — 12 ms a megabyte, 240 for the 19 the
        // ceiling allows — so a long text is counted a moment after its
        // card exists, off the main thread, and meanwhile the card says
        // what its preview says. A card of files holds paths, which are
        // not text to measure.
        let long = kind == .text && readable.utf8.count > Self.countedInlineLimit
        let counted = kind == .text && !long ? Clipboard.counts(of: readable) : nil
        store.record(id: id, kind: kind,
                     items: items, imageData: imageData,
                     preview: preview,
                     sourceBundleID: source.bundleID,
                     sourceAppName: source.name,
                     sourceHost: sourceHost,
                     lines: counted?.lines, characters: counted?.characters)
        // Every copy leaves one line, kept or refused or unread, so a copy
        // that never reached Keep says why. What the copy was, never what
        // it said: the kind, its types and the app it came from.
        Log.info("clipboard", ["kept": "\(kind)", "items": boardItems.count, "types": Self.typeList(boardItems),
                               "source": source.bundleID ?? "none"])
        if long { store.count(id: id, text: readable) }
        store.trim(maxBytes: maxBytes, maxItems: maxItems)
        // A copy is a moment the files of older cards may have been deleted.
        store.pruneGoneFilesSoon()
        onCapture?()
        onCopied?()
    }

    // MARK: - Pasting

    /// Put the clip on the pasteboard and paste it.
    ///
    /// The pasteboard genuinely changes: ⌘V has to keep working afterwards,
    /// which is the deepest expectation there is. Only the *list* stays put
    /// — copies reorder it, pastes never do.
    static let concealed = "org.nspasteboard.ConcealedType"

    /// What a pasted file's item says about where and what the file was at
    /// the copy, written fresh instead: its address and its name as text.
    static let addressTypes: Set<String> = [Clipboard.fileURLType, "public.utf8-plain-text",
                                            "public.utf16-external-plain-text"]

    /// How long a paste waits to learn whether a copy's files are still
    /// there. A seam for the tests.
    static var presenceDeadline: TimeInterval {
        get { presenceDeadlineSeconds.withLock { $0 } }
        set { presenceDeadlineSeconds.withLock { $0 = newValue } }
    }
    private static let presenceDeadlineSeconds = Mutex<TimeInterval>(0.3)

    /// `moving`: the card's files go on the board as for a paste, and the
    /// keystroke is the Finder's Move Item Here (⌥⌘V) instead of ⌘V, so the
    /// Finder moves them, asks about any name already there, and undoes it
    /// with ⌘Z. Offered only with the Finder in front.
    func paste(_ clip: Clipboard.Clip, action: PasteAction, moving: Bool = false) {
        // One disk read for every representation this method wants: the
        // native loop, the image fallback, and the file handover all drew
        // from `nativeData`, each paying the read again — for an image
        // near the size ceiling, tens of megabytes re-read inside the tap.
        let stored = store.itemData(clip)
        let board = pasteboard
        // Where each file is now, asked at the paste: a card can stand for
        // weeks, and its file be moved, renamed or deleted since. The strip's
        // own answer is filled in the background, and a quick hand can beat
        // it. A disk that does not answer in time leaves the paste as copied.
        let files = clip.pastesAsFiles
        var places: [Clipboard.FilePlace]?
        if files {
            places = self.places(of: clip, items: stored)
            func count(_ kind: (Clipboard.FilePlace) -> Bool) -> Int { places.map { $0.filter(kind).count } ?? -1 }
            // Counts only: what a file is called is nobody's business here.
            Log.info("clipboard", ["paste": moving ? "move" : "files", "files": stored.count,
                                   "bookmarked": (clip.fileBookmarks ?? []).compactMap { $0 }.count,
                                   "here": count { if case .here = $0 { return true }; return false },
                                   "trashed": count { if case .trashed = $0 { return true }; return false },
                                   "gone": count { $0 == .gone }, "away": count { $0 == .away }])
            if let places, !places.isEmpty, places.allSatisfy({ $0.url == nil }) {
                flash(Self.unreachable(places, count: clip.itemCount))
                return
            }
        }
        // A secret goes back the way a password manager puts it out: kept
        // to this Mac, never carried to another device by Universal
        // Clipboard, and marked concealed so every other clipboard tool
        // looks away. Keep itself already holds it; nothing else should.
        let secret = clip.kind == .text && clip.masked != nil

        // One board item per item copied, so three copied files arrive as
        // three files rather than as the first one three times.
        var items: [NSPasteboardItem] = []
        for (position, content) in stored.enumerated() {
            let item = NSPasteboardItem()
            var wrote = false
            if files, let places, places.indices.contains(position) {
                // A file pastes from where it is now, under the name it has
                // now, or not at all: never by the address it had at the
                // copy, which may lead somewhere else or nowhere.
                guard let url = places[position].url else { continue }
                for native in content.natives where !Self.addressTypes.contains(native.type) {
                    item.setData(native.data, forType: NSPasteboard.PasteboardType(native.type))
                }
                item.setString(url.absoluteString, forType: .fileURL)
                item.setString(url.lastPathComponent, forType: .string)
                wrote = true
            } else {
                // Files go back whole under every label: their plain form is
                // a name, and a name alone is not the file.
                if action == .native || files {
                    for native in content.natives {
                        item.setData(native.data, forType: NSPasteboard.PasteboardType(native.type))
                        wrote = true
                    }
                }
                if let plain = content.plain, let text = String(data: plain, encoding: .utf8) {
                    item.setString(text, forType: .string)
                    wrote = true
                } else if action != .native,
                          let native = Clipboard.picture(among: content.natives) ?? content.natives.first {
                    // An image has no plain form; both labels paste the image,
                    // and the image itself: a browser's copy leads with HTML.
                    item.setData(native.data, forType: NSPasteboard.PasteboardType(native.type))
                    wrote = true
                }
            }
            if wrote {
                if secret {
                    item.setData(Data(), forType: NSPasteboard.PasteboardType(Self.concealed))
                }
                items.append(item)
            }
        }

        // An image bound for a terminal rides as a file as well. The path is
        // what ⌘V lands there, and the tool on the far side reads the
        // picture back off it. Written after the image data so that stays
        // the richer offer for anything able to take it.
        //
        // One item only: the handover is a single path in a single string,
        // and there is no honest way to say "these three pictures" in one.
        var handedOverAsFile = false
        if items.count == 1, let content = stored.first, Clipboard.pastesAsFilePath(
            kind: clip.kind,
            frontmostBundleID: frontmost().bundleID
        ), let file = imageFileForPasting(clip, natives: content.natives) {
            items[0].setString(file.path, forType: .string)
            items[0].setString(file.absoluteString, forType: .fileURL)
            handedOverAsFile = true
        }

        // The board is cleared only once there is something to put on it:
        // a clip that would not open must leave what the hand copied last
        // exactly where it was, not wipe it and then say it failed.
        guard !items.isEmpty else {
            flash("✕ That clip could not be read")
            return
        }
        if secret {
            board.prepareForNewContents(with: .currentHostOnly)
        } else {
            board.clearContents()
        }
        guard board.writeObjects(items) else {
            flash("✕ That clip could not be read")
            return
        }
        selfWrittenChangeCount = board.changeCount
        lastChangeCount = board.changeCount

        // Secure input blocks synthetic keystrokes entirely, so a password
        // field would swallow the paste in silence. The clip is on the
        // pasteboard either way — hand off rather than fail.
        if secureInput() {
            flash(moving ? "⌂ This window only takes a move you press\n[⌥][⌘][V] moves it"
                         : "⌂ This field only takes a paste you press\n[⌘][V] pastes it")
            return
        }
        // Only when the file could not be written does the last keystroke go
        // back to the user: ⌃V still works, because the reader takes the
        // image off the pasteboard itself.
        if Clipboard.pastesAsFilePath(
            kind: clip.kind,
            frontmostBundleID: frontmost().bundleID
        ), !handedOverAsFile {
            flash("⌂ That image could not be saved as a file\n[⌃][V] pastes it as an image")
            return
        }
        if moving { postMove() } else { postPaste() }
    }

    // MARK: - Where a card's files are

    /// Where each file of a card is now, asked of the disk with the paste's
    /// deadline. Nil when the disk did not answer in time.
    func places(of clip: Clipboard.Clip, items stored: [ClipboardContent.Item]? = nil) -> [Clipboard.FilePlace]? {
        let items = stored ?? store.itemData(clip)
        let bookmarks = clip.fileBookmarks ?? []
        return FileSense.withDeadline(Self.presenceDeadline, label: FileSense.Read.place) {
            items.enumerated().map { item, content in
                Clipboard.place(bookmark: bookmarks.indices.contains(item) ? bookmarks[item] : nil,
                                address: Clipboard.fileAddress(in: content)).place
            }
        }
    }

    /// What the pill says when none of a card's files can be had, by where
    /// they went.
    static func unreachable(_ places: [Clipboard.FilePlace], count: Int) -> String {
        let one = count == 1
        if places.allSatisfy({ $0 == .away }) {
            return one ? "✕ That file is on a disk that is not connected"
                       : "✕ Those files are on a disk that is not connected"
        }
        if places.allSatisfy({ if case .trashed = $0 { return true }; return false }) {
            return one ? "✕ That file is in the Trash" : "✕ Those files are in the Trash"
        }
        return one ? "✕ That file is no longer there" : "✕ Those files are no longer there"
    }

    /// The Finder, the files selected in it, wherever they are now. A file
    /// in the Trash is shown there, which is where it went.
    var revealFiles: ([URL]) -> Void = { SystemEvents.reveal($0) }

    func reveal(_ clip: Clipboard.Clip) {
        guard let places = places(of: clip) else { return flash("✕ That disk did not answer in time") }
        let shown = places.compactMap { place -> URL? in
            switch place {
            case .here(let url), .trashed(let url): return url
            case .gone, .away: return nil
            }
        }
        guard !shown.isEmpty else { return flash(Self.unreachable(places, count: clip.itemCount)) }
        revealFiles(shown)
    }

    /// `⌃` on a card of files: their paths as text, each in single quotes,
    /// found where the files are now. What cannot be pasted is left out,
    /// and a card none of whose files can be says why.
    func pastePaths(of clip: Clipboard.Clip) {
        guard let places = places(of: clip) else { return flash("✕ That disk did not answer in time") }
        let urls = places.compactMap(\.url)
        guard !urls.isEmpty else { return flash(Self.unreachable(places, count: clip.itemCount)) }
        pasteText(Clipboard.quotedPaths(urls))
    }

    /// The one file of a card, opened in the app the system opens it in. A
    /// group does not open: a dozen windows at once is never what was meant.
    var openFile: (URL) -> Void = { SystemEvents.open($0) }

    func open(_ clip: Clipboard.Clip) {
        guard clip.itemCount == 1 else { return }
        guard let places = places(of: clip) else { return flash("✕ That disk did not answer in time") }
        guard let url = places.first?.url else { return flash(Self.unreachable(places, count: 1)) }
        openFile(url)
    }

    /// A reading pasted: plain text Lodestar wrote, not a clip, so it goes
    /// on the board as a string and is never recorded back as a copy.
    func pasteText(_ text: String) {
        let board = pasteboard
        board.clearContents()
        guard board.setString(text, forType: .string) else {
            flash("✕ That reading could not be pasted")
            return
        }
        selfWrittenChangeCount = board.changeCount
        lastChangeCount = board.changeCount
        if secureInput() {
            flash("⌂ This field only takes a paste you press\n[⌘][V] pastes it")
            return
        }
        postPaste()
    }

    /// The clip as a real PNG on disk — what a terminal can paste and what
    /// the tool on the far side reads back. Named by content id, so pasting
    /// the same clip twice writes the file once, and living in a private
    /// folder of the temporary directory (0700, files 0600), so nothing
    /// accumulates in the user's data and nobody else can read it.
    func imageFileForPasting(_ clip: Clipboard.Clip,
                             natives: [(type: String, data: Data)]) -> URL? {
        // The same pick capture makes for the thumbnail: natives arrive in
        // pasteboard type order, and a browser copy can lead with HTML.
        guard let first = Clipboard.picture(among: natives) ?? natives.first, let folder = handover.prepared() else { return nil }
        let url = folder.appendingPathComponent(
            "\(Clipboard.handoverPrefix)\(clip.id).\(Clipboard.pasteableImageExtension)")
        if FileManager.default.fileExists(atPath: url.path) {
            handedOverFiles.removeAll { $0 == url }
            handedOverFiles.append(url)
            return url
        }

        // The extension has to be honest: the reader checks it, then checks
        // the bytes behind it. A TIFF renamed .png fails both halves.
        let png: Data?
        if first.type == NSPasteboard.PasteboardType.png.rawValue {
            png = first.data
        } else {
            png = NSImage(data: first.data)?.pngData()
        }
        guard let png else { return nil }
        do {
            try PrivateFile.write(png, to: url, atomically: true)
        } catch {
            Log.error("clipboard: could not write \(url.lastPathComponent) (\(error))")
            return nil
        }
        // Full-size copies of images, so they are bounded rather than left
        // to accumulate until the next launch or quit sweeps them.
        handedOverFiles.append(url)
        while handedOverFiles.count > Self.handedOverLimit {
            let oldest = handedOverFiles.removeFirst()
            Log.attemptUnlessAbsent("clipboard: could not remove an old handed over file") {
                try FileManager.default.removeItem(at: oldest)
            }
        }
        return url
    }

    /// ⌘V, built clean. The user very likely still has shift down from
    /// pressing ⇧label; inheriting it would post ⇧⌘V and re-open the strip
    /// we just closed.
    private func synthesizePaste(flags: CGEventFlags = .maskCommand) {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let vCode = Keys.codes["v"] else { return }
        let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(vCode), keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(vCode), keyDown: false)
        down?.flags = flags
        up?.flags = flags
        // A beat for the pasteboard to settle: some apps read it lazily, and
        // a paste that lands first inserts the previous clip.
        onMain(after: .milliseconds(20)) {
            SystemEvents.post(down, tap: .cgSessionEventTap)
            SystemEvents.post(up, tap: .cgSessionEventTap)
        }
    }

    // MARK: - Card actions

    /// The name offered in the save band: source and time, like a
    /// screenshot's.
    func offeredImageName(for clip: Clipboard.Clip) -> String {
        Clipboard.imageFileName(for: clip)
    }

    /// The image itself, for the door and for a save: the stored PNG or
    /// TIFF, and its pixel size read from the header without a decode.
    func imageBytes(of clip: Clipboard.Clip) -> (data: Data, pixels: CGSize)? {
        guard clip.kind == .image else { return nil }
        let natives = store.nativeData(clip)
        // The same pick capture makes for the thumbnail — the first native
        // can be HTML — and the bytes have to be honest: undecodable
        // bytes never go to disk wearing an image's extension.
        let native = Clipboard.picture(among: natives) ?? natives.first
        guard let native, let pixels = ClipboardStore.pixelSize(of: native.data) else { return nil }
        return (native.data, pixels)
    }

    /// `⏎` in the save band: the image written where the name says, in
    /// the format its extension says. Reads the stored clip back off
    /// disk and re-encodes when the format asks — for an image near the
    /// 20MB ceiling that is hundreds of milliseconds, so this runs off
    /// the tap.
    func saveImage(_ clip: Clipboard.Clip, as typed: String) {
        guard let (data, _) = imageBytes(of: clip) else {
            flash("✕ Nothing to save")
            return
        }
        let path = Clipboard.saveDestination(typed: typed,
                                             offered: offeredImageName(for: clip),
                                             folder: saveFolder, home: home)
        let format = Clipboard.saveFormat(of: path)
        // Stored PNG bytes go to disk as they are; anything else is decoded
        // and re-encoded in the format the name asks for.
        let bytes: Data?
        if format == .png, Self.looksLikePNG(data) {
            bytes = data
        } else if let image = NSImage(data: data), let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff) {
            switch format {
            case .png: bytes = rep.representation(using: .png, properties: [:])
            case .jpeg: bytes = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
            case .tiff: bytes = rep.representation(using: .tiff, properties: [:])
            }
        } else {
            bytes = nil
        }
        guard let bytes else {
            flash("✕ The image could not be saved")
            return
        }
        let url = URL(fileURLWithPath: path)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            // Atomic: the name is the person's, and may be a file that is
            // there. A write that fails leaves it as it was, never cut short.
            try DurableFile.write(bytes, to: url)
            lastSavedPath = path
            flash("⌂ Saved \(url.lastPathComponent) to \(Clipboard.folderName(of: path, home: home))")
            Log.info("strip", ["saved": format.rawValue, "bytes": bytes.count,
                               "folder": Clipboard.folderName(of: path, home: home)])
        } catch {
            flash("✕ Could not save to \(Clipboard.folderName(of: path, home: home))")
        }
    }

    private static func looksLikePNG(_ data: Data) -> Bool {
        data.count > 8 && data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    /// The card's whole text, for the clip door.
    func plainText(of clip: Clipboard.Clip) -> String? {
        store.plainText(clip.id)
    }

    /// `⏎` in the clip door with changed text: the card replaced in place.
    func replaceText(of clip: Clipboard.Clip, with text: String) {
        if store.replace(clip, withText: text) != nil {
            flash("⌂ Saved to the card")
        } else {
            flash("✕ The card could not be saved")
        }
    }

    /// `esc` in the clip door with changed text: kept as a new card, the
    /// original left alone.
    func fileEdit(of clip: Clipboard.Clip, text: String) {
        if store.fileEdit(from: clip, text: text) != nil {
            flash("⌂ Kept as a new card")
        } else {
            flash("✕ The edit could not be kept")
        }
    }

    /// A draft a run that did not end cleanly left behind, kept as a card
    /// at the top. The pasteboard is not touched: it holds whatever the
    /// hand copied last, and that is not this launch's to take. False when
    /// the history is not ready to take it.
    func keepRecovered(_ text: String) -> Bool {
        store.file(text: text) != nil
    }

    /// `K` on a keepsake lets it go; keeping goes through naming instead.
    func togglePin(_ clip: Clipboard.Clip) {
        if clip.isPinned {
            store.unpin(clip.id)
            flash("⌂ Let go")
        } else if store.pin(clip.id) {
            flash("⌂ Kept")
        } else {
            flash("✕ All \(Clipboard.pinSlots) keepsake places are full\n[⌘][1] to [⌘][\(Clipboard.pinSlots)] replaces one")
        }
    }

    func excludeApp(of clip: Clipboard.Clip) -> String? {
        guard let bundleID = clip.sourceBundleID else {
            flash("✕ That clip has no app to exclude")
            return nil
        }
        store.delete(clip.id)
        flash("⌂ Nothing from \(clip.sourceAppName ?? bundleID) will be kept")
        return bundleID
    }
}
