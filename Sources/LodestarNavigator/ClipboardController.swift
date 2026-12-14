import AppKit
import Carbon.HIToolbox
import LodestarClipboard
import LodestarCore
import LodestarEngine
import LodestarShell
import Synchronization

/// macOS has no pasteboard-change notification, so changeCount is polled.
package final class ClipboardController {
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }

    private let store: ClipboardStore

    package var bootWarning: String? {
        store.bootWarning
    }

    private var poll: Timer?
    private var lastChangeCount = SystemEvents.pasteboard.changeCount
    private var clearPollTick = 0
    private var selfWrittenChangeCount = -1

    package var flash: (String) -> Void = { _ in }
    var onCapture: (() -> Void)?
    package var onCopied: (() -> Void)?
    var pasteboard: NSPasteboard = SystemEvents.pasteboard
    lazy var postPaste: () -> Void = { [weak self] in self?.synthesizePaste() }
    lazy var postMove: () -> Void = { [weak self] in self?.synthesizePaste(flags: [.maskCommand, .maskAlternate]) }
    package var excludedApps: Set<String> = []
    package var excludedPatterns: [String] = []
    var frontmost: () -> (bundleID: String?, name: String?) = {
        let app = FrontmostApp.shared.current
        return (app?.bundleID, app?.name)
    }

    package var maxBytes = 500_000_000
    package var saveFolder = "~/Downloads"
    var home = Paths.userHome.path
    private(set) var lastSavedPath: String?
    private let maxItems = 10000
    private let maxItemBytes = 20_000_000
    static let countedInlineLimit = 256_000
    var handover = HandoverFolder()
    private var handedOverFiles: [URL] = []
    private static let handedOverLimit = 8

    package init(store: ClipboardStore) {
        self.store = store
        store.onThumbnail = { [weak self] in self?.onCapture?() }
        store.onNotice = { [weak self] text in
            onMain(after: .seconds(3)) { [weak self] in self?.flash("⚠ \(text)") }
        }
    }

    package var history: ClipboardStore {
        store
    }

    package func clearHistory() {
        guard store.clearAll() else {
            flash("✕ Nothing was cleared — the keychain didn't open\nit is not asked again until you unlock, or at the next launch")
            return
        }
        onCapture?()
        flash("⌂ Keep cleared")
    }

    private var running = false
    private var activityToken: UUID?

    package func setEnabled(_ enabled: Bool) {
        guard enabled != running else { return }
        enabled ? start() : stop()
    }

    func start() {
        running = true
        // Skip what is on the board at launch: its source app is unknown, so app exclusions cannot be honoured.
        lastChangeCount = SystemEvents.pasteboard.changeCount
        checkClearRequest()
        if !SessionActivity.shared.isQuiet {
            startPoll()
        }
        if activityToken == nil {
            activityToken = SessionActivity.shared.observe { [weak self] quiet in
                DispatchQueue.main.async {
                    guard let self, self.running else { return }
                    if quiet {
                        self.poll?.invalidate()
                        self.poll = nil
                    } else {
                        self.checkClearRequest()
                        self.startPoll()
                    }
                }
            }
        }
        onMain(after: .seconds(30)) { [weak self] in
            self?.store.captionImagesLackingText()
            self?.store.backfillCounts()
        }
    }

    private func startPoll() {
        guard poll == nil else { return }
        poll = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            self?.capture()
        }
        poll?.tolerance = 0.1
    }

    package func checkClearRequest() {
        if store.consumeClearRequest() {
            clearHistory()
        }
    }

    package func flushForQuit() {
        reader.stop()
        store.finishForQuit()
        handover.sweep()
        handedOverFiles.removeAll()
    }

    package func sweepHandover(on queue: DispatchQueue = .global(qos: .utility)) {
        handover.sweepAtLaunch(on: queue)
    }

    package func keychainMayHaveUnlocked() {
        store.retryAfterUnlock()
    }

    func stop() {
        running = false
        if let token = activityToken {
            SessionActivity.shared.remove(token)
            activityToken = nil
        }
        poll?.invalidate()
        poll = nil
        reader.stop()
    }

    deinit { stop() }

    func capture() {
        let board = SystemEvents.pasteboard
        let count = board.changeCount
        let rereading = unfilled.map { $0.count == count && $0.rereads < Self.unfilledRereads } ?? false
        guard count != lastChangeCount || rereading else { return }
        if rereading {
            unfilled?.rereads += 1
        }
        guard !reader.busy, !store.isPaused else { return }
        let spent = lastChangeCount
        lastChangeCount = count
        guard count != selfWrittenChangeCount else { return }
        let captureStarted = ContinuousClock.now
        let source = frontmost()
        reader.read(sourceBundleID: source.bundleID, excludedApps: excludedApps) { [weak self] snapshot in
            guard let self else { return }
            guard let snapshot else {
                if lastChangeCount == count {
                    lastChangeCount = spent
                }
                return
            }
            let ms = Int(captureStarted.secondsElapsed * 1000)
            if ms >= 250 {
                Log.info("clipboard", ["slow-capture-ms": ms, "items": snapshot.items.count,
                                       "types": snapshot.items.reduce(0) { $0 + $1.types.count }])
            }
            file(snapshot, source: source)
        }
    }

    private var unfilled: (count: Int, rereads: Int)?
    static let unfilledRereads = 20

    static func typeList(_ items: [PasteboardSnapshot.Item]) -> String {
        var seen: [String] = []
        for type in items.flatMap(\.types) where !seen.contains(type) {
            seen.append(type)
        }
        let shown = seen.prefix(12).joined(separator: ",")
        return seen.count > 12 ? shown + ",+\(seen.count - 12)" : shown
    }

    package lazy var reader: PasteboardReading = InProcessPasteboardReader()

    private func file(_ snapshot: PasteboardSnapshot, source: (bundleID: String?, name: String?)) {
        if snapshot.changeCount != lastChangeCount {
            lastChangeCount = max(lastChangeCount, snapshot.changeCount)
        }
        guard snapshot.changeCount != selfWrittenChangeCount, !store.isPaused else { return }
        let boardItems = snapshot.items
        let hasData = boardItems.contains { $0.plain != nil || $0.fileURL != nil || !$0.natives.isEmpty }
        guard snapshot.refusal != nil || hasData else {
            if unfilled?.count != snapshot.changeCount {
                unfilled = (snapshot.changeCount, 0)
            }
            if unfilled!.rereads >= Self.unfilledRereads {
                Log.info("clipboard", ["unread": boardItems.isEmpty ? "empty board" : "no data",
                                       "types": Self.typeList(boardItems), "source": source.bundleID ?? "none"])
            }
            return
        }
        unfilled = nil

        if let refusal = snapshot.refusal {
            Log.info("clipboard", ["refused": refusal, "types": Self.typeList(boardItems),
                                   "source": source.bundleID ?? "none",
                                   "declared": snapshot.declaredSource ?? "none"])
            return
        }
        let types = boardItems.flatMap(\.types)

        let plainTexts = boardItems.map(\.plain)
        let readableTexts = boardItems.enumerated().map { offset, item in
            plainTexts[offset] ?? item.fileURL.flatMap { URL(string: $0)?.path }
        }

        if boardItems.count == 1, Clipboard.isOwnHandoverPath(
            plainTexts[0], temporaryDirectory: FileManager.default.temporaryDirectory.path,
        ) {
            return
        }

        var bytes = 0
        var items: [ClipboardStore.Item] = []
        for (offset, boardItem) in boardItems.enumerated() {
            let plain = plainTexts[offset].map { Data($0.utf8) }
            let natives = boardItem.natives.map { (type: $0.type, data: $0.data) }
            bytes += natives.reduce(0) { $0 + $1.data.count }
            bytes += plain?.count ?? 0
            items.append(.init(plain: plain, natives: natives))
        }

        let readable = readableTexts.compactMap(\.self).joined(separator: "\n")
        if let refusal = Clipboard.refusal(
            types: types, sourceBundleID: source.bundleID,
            text: readableTexts.contains(where: { $0 != nil }) ? readable : nil, bytes: bytes,
            excludedApps: excludedApps, excludedPatterns: excludedPatterns,
            maxItemBytes: maxItemBytes,
        ) {
            Log.info("clipboard", ["refused": "\(refusal)", "types": Self.typeList(boardItems),
                                   "source": source.bundleID ?? "none"])
            return
        }

        let imageData = Clipboard.picture(among: items[0].natives)?.data

        let identity = Clipboard.identityData(items: items.map { item in
            item.plain ?? item.natives.first?.data ?? Data()
        })
        guard !identity.isEmpty else { return }
        let id = ClipboardStore.identity(for: identity)

        if Clipboard.isRestore(types: types), store.contains(id) {
            Log.info("clipboard", ["restore": "kept in place"])
            return
        }

        let preview = readable.isEmpty
            ? (imageData.flatMap { ClipboardStore.pixelSize(of: $0) }
                .map { Clipboard.imagePreview(width: Int($0.width), height: Int($0.height)) }
                ?? "clip")
            : Clipboard.preview(of: readable)
        let sourceHost = Clipboard.sourceHost(fromURL: snapshot.sourceURL)
        let kind: Clipboard.Kind = imageData != nil ? .image
            : Clipboard.kind(ofCopy: boardItems.map(\.types)) == .file ? .file : .text
        let long = kind == .text && readable.utf8.count > Self.countedInlineLimit
        let counted = kind == .text && !long ? Clipboard.counts(of: readable) : nil
        store.record(id: id, kind: kind,
                     items: items, imageData: imageData,
                     preview: preview,
                     sourceBundleID: source.bundleID,
                     sourceAppName: source.name,
                     sourceHost: sourceHost,
                     lines: counted?.lines, characters: counted?.characters)
        Log.info("clipboard", ["kept": "\(kind)", "items": boardItems.count, "types": Self.typeList(boardItems),
                               "source": source.bundleID ?? "none"])
        if long {
            store.count(id: id, text: readable)
        }
        store.trim(maxBytes: maxBytes, maxItems: maxItems)
        store.pruneGoneFilesSoon()
        onCapture?()
        onCopied?()
    }

    static let concealed = "org.nspasteboard.ConcealedType"

    static let addressTypes: Set<String> = [Clipboard.fileURLType, "public.utf8-plain-text",
                                            "public.utf16-external-plain-text"]

    static var presenceDeadline: TimeInterval {
        get { presenceDeadlineSeconds.withLock { $0 } }
        set { presenceDeadlineSeconds.withLock { $0 = newValue } }
    }

    private static let presenceDeadlineSeconds = Mutex<TimeInterval>(0.3)

    func paste(_ clip: Clipboard.Clip, action: PasteAction, moving: Bool = false) {
        let stored = store.itemData(clip)
        let board = pasteboard
        let files = clip.pastesAsFiles
        var places: [Clipboard.FilePlace]?
        if files {
            places = self.places(of: clip, items: stored)
            func count(_ kind: (Clipboard.FilePlace) -> Bool) -> Int {
                places.map { $0.filter(kind).count } ?? -1
            }
            Log.info("clipboard", ["paste": moving ? "move" : "files", "files": stored.count,
                                   "bookmarked": (clip.fileBookmarks ?? []).compactMap(\.self).count,
                                   "here": count {
                                       if case .here = $0 {
                                           return true
                                       }; return false
                                   },
                                   "trashed": count {
                                       if case .trashed = $0 {
                                           return true
                                       }; return false
                                   },
                                   "gone": count { $0 == .gone }, "away": count { $0 == .away }])
            if let places, !places.isEmpty, places.allSatisfy({ $0.url == nil }) {
                flash(Self.unreachable(places, count: clip.itemCount))
                return
            }
        }
        let secret = clip.kind == .text && clip.masked != nil

        var items: [NSPasteboardItem] = []
        for (position, content) in stored.enumerated() {
            let item = NSPasteboardItem()
            var wrote = false
            if files, let places, places.indices.contains(position) {
                guard let url = places[position].url else { continue }
                for native in content.natives where !Self.addressTypes.contains(native.type) {
                    item.setData(native.data, forType: NSPasteboard.PasteboardType(native.type))
                }
                item.setString(url.absoluteString, forType: .fileURL)
                item.setString(url.lastPathComponent, forType: .string)
                wrote = true
            } else {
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
                          let native = Clipboard.picture(among: content.natives) ?? content.natives.first
                {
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

        // Image data goes on the pasteboard before the file path, so apps that take images still get the image.
        var handedOverAsFile = false
        if items.count == 1, let content = stored.first, Clipboard.pastesAsFilePath(
            kind: clip.kind,
            frontmostBundleID: frontmost().bundleID,
        ), let file = imageFileForPasting(clip, natives: content.natives) {
            items[0].setString(file.path, forType: .string)
            items[0].setString(file.absoluteString, forType: .fileURL)
            handedOverAsFile = true
        }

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

        if secureInput() {
            flash(moving ? "⌂ This window only takes a move you press\n[⌥][⌘][V] moves it"
                : "⌂ This field only takes a paste you press\n[⌘][V] pastes it")
            return
        }
        if Clipboard.pastesAsFilePath(
            kind: clip.kind,
            frontmostBundleID: frontmost().bundleID,
        ), !handedOverAsFile {
            flash("⌂ That image could not be saved as a file\n[⌃][V] pastes it as an image")
            return
        }
        if moving {
            postMove()
        } else {
            postPaste()
        }
    }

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

    static func unreachable(_ places: [Clipboard.FilePlace], count: Int) -> String {
        let one = count == 1
        if places.allSatisfy({ $0 == .away }) {
            return one ? "✕ That file is on a disk that is not connected"
                : "✕ Those files are on a disk that is not connected"
        }
        if places.allSatisfy({
            if case .trashed = $0 {
                return true
            }; return false })
        {
            return one ? "✕ That file is in the Trash" : "✕ Those files are in the Trash"
        }
        return one ? "✕ That file is no longer there" : "✕ Those files are no longer there"
    }

    var revealFiles: ([URL]) -> Void = { SystemEvents.reveal($0) }

    func reveal(_ clip: Clipboard.Clip) {
        guard let places = places(of: clip) else { return flash("✕ That disk did not answer in time") }
        let shown = places.compactMap { place -> URL? in
            switch place {
            case let .here(url), let .trashed(url): url
            case .gone, .away: nil
            }
        }
        guard !shown.isEmpty else { return flash(Self.unreachable(places, count: clip.itemCount)) }
        revealFiles(shown)
    }

    func pastePaths(of clip: Clipboard.Clip) {
        guard let places = places(of: clip) else { return flash("✕ That disk did not answer in time") }
        let urls = places.compactMap(\.url)
        guard !urls.isEmpty else { return flash(Self.unreachable(places, count: clip.itemCount)) }
        pasteText(Clipboard.quotedPaths(urls))
    }

    var openFile: (URL) -> Void = { SystemEvents.open($0) }

    func open(_ clip: Clipboard.Clip) {
        guard clip.itemCount == 1 else { return }
        guard let places = places(of: clip) else { return flash("✕ That disk did not answer in time") }
        guard let url = places.first?.url else { return flash(Self.unreachable(places, count: 1)) }
        openFile(url)
    }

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

    func imageFileForPasting(_ clip: Clipboard.Clip,
                             natives: [(type: String, data: Data)]) -> URL?
    {
        guard let first = Clipboard.picture(among: natives) ?? natives.first, let folder = handover.prepared() else { return nil }
        let url = folder.appendingPathComponent(
            "\(Clipboard.handoverPrefix)\(clip.id).\(Clipboard.pasteableImageExtension)",
        )
        if FileManager.default.fileExists(atPath: url.path) {
            handedOverFiles.removeAll { $0 == url }
            handedOverFiles.append(url)
            return url
        }

        // Write a real PNG: the reading tool checks both the extension and the bytes.
        let png: Data? = if first.type == NSPasteboard.PasteboardType.png.rawValue {
            first.data
        } else {
            NSImage(data: first.data)?.pngData()
        }
        guard let png else { return nil }
        do {
            try PrivateFile.write(png, to: url, atomically: true)
        } catch {
            Log.error("clipboard: could not write \(url.lastPathComponent) (\(error))")
            return nil
        }
        handedOverFiles.append(url)
        while handedOverFiles.count > Self.handedOverLimit {
            let oldest = handedOverFiles.removeFirst()
            Log.attemptUnlessAbsent("clipboard: could not remove an old handed over file") {
                try FileManager.default.removeItem(at: oldest)
            }
        }
        return url
    }

    /// Set flags explicitly: a still-held Shift would post Shift-Cmd-V and reopen the strip.
    private func synthesizePaste(flags: CGEventFlags = .maskCommand) {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let vCode = Keys.codes["v"] else { return }
        let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(vCode), keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(vCode), keyDown: false)
        down?.flags = flags
        up?.flags = flags
        // Some apps read the pasteboard lazily; a Cmd-V posted at once pastes the previous clip.
        onMain(after: .milliseconds(20)) {
            SystemEvents.post(down, tap: .cgSessionEventTap)
            SystemEvents.post(up, tap: .cgSessionEventTap)
        }
    }

    func offeredImageName(for clip: Clipboard.Clip) -> String {
        Clipboard.imageFileName(for: clip)
    }

    func imageBytes(of clip: Clipboard.Clip) -> (data: Data, pixels: CGSize)? {
        guard clip.kind == .image else { return nil }
        let natives = store.nativeData(clip)
        let native = Clipboard.picture(among: natives) ?? natives.first
        guard let native, let pixels = ClipboardStore.pixelSize(of: native.data) else { return nil }
        return (native.data, pixels)
    }

    func saveImage(_ clip: Clipboard.Clip, as typed: String) {
        guard let (data, _) = imageBytes(of: clip) else {
            flash("✕ Nothing to save")
            return
        }
        let path = Clipboard.saveDestination(typed: typed,
                                             offered: offeredImageName(for: clip),
                                             folder: saveFolder, home: home)
        let format = Clipboard.saveFormat(of: path)
        let bytes: Data? = if format == .png, Self.looksLikePNG(data) {
            data
        } else if let image = NSImage(data: data), let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff)
        {
            switch format {
            case .png: rep.representation(using: .png, properties: [:])
            case .jpeg: rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
            case .tiff: rep.representation(using: .tiff, properties: [:])
            }
        } else {
            nil
        }
        guard let bytes else {
            flash("✕ The image could not be saved")
            return
        }
        let url = URL(fileURLWithPath: path)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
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

    func plainText(of clip: Clipboard.Clip) -> String? {
        store.plainText(clip.id)
    }

    func replaceText(of clip: Clipboard.Clip, with text: String) {
        if store.replace(clip, withText: text) != nil {
            flash("⌂ Saved to the card")
        } else {
            flash("✕ The card could not be saved")
        }
    }

    func fileEdit(of clip: Clipboard.Clip, text: String) {
        if store.fileEdit(from: clip, text: text) != nil {
            flash("⌂ Kept as a new card")
        } else {
            flash("✕ The edit could not be kept")
        }
    }

    package func keepRecovered(_ text: String) -> Bool {
        store.file(text: text) != nil
    }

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
