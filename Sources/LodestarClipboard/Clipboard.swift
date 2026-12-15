import Foundation
import LodestarCore
import Stoic
import StoicTime

public enum Clipboard {
    public enum Kind: String, Codable, Equatable, Sendable {
        case text
        case image
        case file

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: raw) ?? .text
        }
    }

    public struct Clip: Codable, Equatable, Sendable {
        public let id: String
        public let kind: Kind
        public let created: Date
        public let sourceBundleID: String?
        public let sourceAppName: String?
        public var preview: String
        public let bytes: Int
        public let nativeTypes: [String]
        public let otherItemTypes: [[String]]?
        public var pinnedSlot: Int?
        public var keptName: String?
        public var sourceHost: String?
        public var lines: Int?
        public var characters: Int?
        public var fileFacts: [FileFact]?
        public var fileBookmarks: [Data?]?

        public init(id: String, kind: Kind, created: Date,
                    sourceBundleID: String?, sourceAppName: String?,
                    preview: String, bytes: Int,
                    nativeTypes: [String] = [], otherItemTypes: [[String]] = [],
                    pinnedSlot: Int? = nil, sourceHost: String? = nil,
                    lines: Int? = nil, characters: Int? = nil, keptName: String? = nil,
                    fileFacts: [FileFact]? = nil, fileBookmarks: [Data?]? = nil)
        {
            self.id = id
            self.kind = kind
            self.created = created
            self.sourceBundleID = sourceBundleID
            self.sourceAppName = sourceAppName
            self.preview = preview
            self.bytes = bytes
            self.sourceHost = sourceHost
            self.lines = lines
            self.characters = characters
            self.nativeTypes = nativeTypes
            self.otherItemTypes = otherItemTypes.isEmpty ? nil : otherItemTypes
            self.pinnedSlot = pinnedSlot
            self.keptName = keptName
            self.fileFacts = fileFacts
            self.fileBookmarks = fileBookmarks
        }

        public var isPinned: Bool {
            pinnedSlot != nil
        }

        public var itemTypes: [[String]] {
            [nativeTypes] + (otherItemTypes ?? [])
        }

        public var itemCount: Int {
            1 + (otherItemTypes?.count ?? 0)
        }

        public var pastesAsFiles: Bool {
            kind == .file || (kind == .text && itemTypes.allSatisfy { $0.contains(Clipboard.fileURLType) })
        }

        public var hasNativeForm: Bool {
            itemTypes.contains { !$0.isEmpty }
        }

        public var itemsLabel: String? {
            Clipboard.itemsLabel(itemTypes: itemTypes)
        }

        public var isEditable: Bool {
            kind == .text && itemCount == 1 && !nativeTypes.contains(Clipboard.fileURLType)
        }
    }

    public static func counts(of text: String) -> (lines: Int, characters: Int) {
        var lines = 1
        for character in text where character == "\n" {
            lines += 1
        }
        return (lines, text.count)
    }

    public static let cardCharacters = 220
    public static let cardLines = 5

    public static func lengthBadge(lines: Int?, characters: Int?) -> String? {
        guard let lines, let characters, lines > cardLines || characters > cardCharacters else { return nil }
        if lines > 1 {
            return "\(lines) lines"
        }
        return "\(compact(characters)) chars"
    }

    public static func lengthBadge(for clip: Clip) -> String? {
        guard clip.kind != .file else { return nil }
        if let lines = clip.lines, let characters = clip.characters {
            return lengthBadge(lines: lines, characters: characters)
        }
        guard clip.kind == .text else { return nil }
        let counted = counts(of: clip.preview)
        return lengthBadge(lines: counted.lines, characters: counted.characters)
    }

    static func compact(_ n: Int) -> String {
        if n < 1000 {
            return "\(n)"
        }
        if n < 100_000 {
            let tenths = (Double(n) / 100).rounded() / 10
            return tenths == tenths.rounded() ? "\(Int(tenths))k" : String(format: "%.1fk", tenths)
        }
        return "\(n / 1000)k"
    }

    public static func replacing(_ clips: [Clip], id: String, with replacement: Clip) -> [Clip] {
        guard let position = clips.firstIndex(where: { $0.id == id }) else { return clips }
        var out = clips
        var kept = replacement
        kept.pinnedSlot = clips[position].pinnedSlot
        kept.keptName = clips[position].keptName
        out[position] = kept
        return out
    }

    /// The nspasteboard.org markers and the older ones that page lists; a copy carrying any is refused before reading.
    public static let refusedTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "de.petermaurer.TransientPasteboardType",
        "com.typeit4me.clipping",
        "Pasteboard generator type",
        "com.agilebits.onepassword",
        "net.antelle.keeweb",
    ]

    /// Older and store bundle ids are listed on purpose: an id that is wrong or retired only fails to match.
    public static let passwordApps: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.agilebits.onepassword-osx",
        "com.1password.safari",
        "com.apple.passwords", "com.apple.passwords.menubarextra", "com.apple.keychainaccess",
        "com.bitwarden.desktop",
        "com.dashlane.dashlanephonefinal",
        "in.sinew.enpass-desktop",
        "org.keepassxc.keepassxc", "com.hicknhacksoftware.macpass", "net.antelle.keeweb",
        "com.markmcguill.strongbox", "com.markmcguill.strongbox.pro", "com.markmcguill.strongbox.mac",
        "com.markmcguill.strongbox.mac.pro", "com.markmcguill.strongbox.graphene",
        "com.callpod.keepermac.lite", "com.keepersecurity.passwordmanager",
        "com.lastpass.lastpass", "com.lastpass.lastpassmacdesktop", "com.lastpass.lastpassforsafari",
        "com.mseven.msecuremac",
        "com.nordsec.nordpass", "com.nordpass.safari.app.password.manager",
        "com.outercorner.secrets",
        "me.proton.pass.electron", "me.proton.pass.catalyst",
        "com.sibersystems.roboformmac",
        "com.safeincloud.safe-in-cloud.osx",
    ]

    public static let maxItemsPerClip = 32

    public enum Refusal: Equatable {
        case concealed(String)
        case excludedApp(String)
        case excludedPattern(String)
        case tooLarge(Int)
        case tooManyItems(Int)
        case empty
    }

    public static func refusalBeforeReading(types: [String],
                                            sourceBundleID: String?,
                                            declaredSource: String? = nil,
                                            excludedApps: Set<String>,
                                            itemCount: Int = 1) -> Refusal?
    {
        if let concealed = types.first(where: { refusedTypes.contains($0) }) {
            return .concealed(concealed)
        }
        for source in [sourceBundleID, declaredSource] {
            if let bundleID = source?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               excludedApps.contains(bundleID) || passwordApps.contains(bundleID)
            {
                return .excludedApp(bundleID)
            }
        }
        if itemCount > maxItemsPerClip {
            return .tooManyItems(itemCount)
        }
        return nil
    }

    public static func refusal(types: [String],
                               sourceBundleID: String?,
                               declaredSource: String? = nil,
                               text: String?,
                               bytes: Int,
                               excludedApps: Set<String>,
                               excludedPatterns: [String],
                               maxItemBytes: Int) -> Refusal?
    {
        if let early = refusalBeforeReading(types: types, sourceBundleID: sourceBundleID,
                                            declaredSource: declaredSource, excludedApps: excludedApps)
        {
            return early
        }
        if let text, !excludedPatterns.isEmpty,
           let pattern = firstExcludedPattern(in: text, of: excludedPatterns)
        {
            return .excludedPattern(pattern)
        }
        if bytes > maxItemBytes {
            return .tooLarge(bytes)
        }
        if let text, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, bytes == 0 {
            return .empty
        }
        return nil
    }

    static func firstExcludedPattern(in text: String, of patterns: [String]) -> String? {
        if text.utf8.count >= fastSearchFloor, let bytes = foldedASCII(text) {
            let needles = patterns.map { Array($0.lowercased().utf8) }
            if needles.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0 < 0x80 && $0 != 0x0A && $0 != 0x0D } }) {
                let hit = bytes.withUnsafeBytes { hay in
                    needles.firstIndex { needle in
                        needle.withUnsafeBytes { memmem(hay.baseAddress, hay.count, $0.baseAddress, $0.count) != nil }
                    }
                }
                return hit.map { patterns[$0] }
            }
        }
        let haystack = text.lowercased()
        return patterns.first { haystack.contains($0.lowercased()) }
    }

    static let fastSearchFloor = 65536

    private static func foldedASCII(_ text: String) -> [UInt8]? {
        var bytes = Array(text.utf8)
        var ascii = true
        bytes.withUnsafeMutableBufferPointer { buffer in
            for i in buffer.indices {
                let byte = buffer[i]
                if byte &- 0x41 < 26 {
                    buffer[i] = byte | 0x20
                } else if byte >= 0x80 {
                    ascii = false; return
                }
            }
        }
        return ascii ? bytes : nil
    }

    public static let restoreTypes: Set<String> = ["com.raycast.RestoredType"]

    public static func isRestore(types: [String]) -> Bool {
        types.contains { restoreTypes.contains($0) }
    }

    public static let sourceURLType = "org.chromium.source-url"

    public static func sourceHost(fromURL string: String?) -> String? {
        guard let string,
              let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") {
            host.removeFirst(4)
        }
        return host.isEmpty ? nil : host
    }

    public static func imagePreview(width: Int, height: Int, text: String? = nil) -> String {
        let head = "image \(width)×\(height)"
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return head }
        return head + "\n" + preview(of: text, limit: 1500)
    }

    public static func captioned(_ preview: String, with text: String) -> String {
        let head = preview.split(separator: "\n", maxSplits: 1,
                                 omittingEmptySubsequences: false).first.map(String.init) ?? preview
        let body = self.preview(of: text, limit: 1500)
        return body.isEmpty ? head : head + "\n" + body
    }

    public static func pastedQuery(_ text: String, limit: Int = 200) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(collapsed.prefix(limit))
    }

    public static let fileURLType = "public.file-url"

    public static func itemsLabel(itemTypes: [[String]]) -> String? {
        guard itemTypes.count > 1 else { return nil }
        let files = itemTypes.allSatisfy { $0.contains(fileURLType) }
        return "\(itemTypes.count) \(files ? "files" : "items")"
    }

    public static func identityData(items: [Data]) -> Data {
        guard items.count > 1 else { return items.first ?? Data() }
        var joined = Data()
        for item in items {
            var length = UInt64(item.count).littleEndian
            withUnsafeBytes(of: &length) { joined.append(contentsOf: $0) }
            joined.append(item)
        }
        return joined
    }

    public static let terminalBundleIDs: Set<String> = [
        "com.mitchellh.ghostty",
        "com.googlecode.iterm2",
        "com.apple.terminal",
        "org.alacritty",
        "io.alacritty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "dev.warp.warp-stable",
        "co.zeit.hyper",
        "com.raphaelamorim.rio",
    ]

    public static func pastesAsFilePath(kind: Kind, frontmostBundleID: String?) -> Bool {
        guard kind == .image, let id = frontmostBundleID?.lowercased() else { return false }
        return terminalBundleIDs.contains(id)
    }

    public static let pasteableImageExtension = "png"

    public static let handoverPrefix = "lodestar-"

    public static func isOwnHandoverPath(_ text: String?, temporaryDirectory: String) -> Bool {
        guard let text else { return false }
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix(temporaryDirectory) else { return false }
        return (path as NSString).lastPathComponent.hasPrefix(handoverPrefix)
    }

    public static func preview(of text: String, limit: Int = 2000) -> String {
        let scalars = text.unicodeScalars
        let edge = CharacterSet.whitespacesAndNewlines
        guard let start = scalars.firstIndex(where: { !edge.contains($0) }) else { return "" }
        var end = scalars.endIndex
        while end > start {
            let before = scalars.index(before: end)
            guard edge.contains(scalars[before]) else { break }
            end = before
        }
        let kept = scalars[start ..< end]
        var count = limit * 4 + 8
        while true {
            let cut = kept.index(kept.startIndex, offsetBy: count, limitedBy: kept.endIndex) ?? kept.endIndex
            let folded = String(kept[kept.startIndex ..< cut]).replacingOccurrences(of: "\r\n", with: "\n")
            if cut == kept.endIndex || folded.count >= limit + 2 {
                return String(folded.prefix(limit))
            }
            count *= 2
        }
    }

    public static func droppingLastWord(_ query: String) -> String {
        var remaining = Substring(query)
        while let last = remaining.last, last.isWhitespace {
            remaining = remaining.dropLast()
        }
        while let last = remaining.last, !last.isWhitespace {
            remaining = remaining.dropLast()
        }
        return String(remaining)
    }

    public static func age(of clip: Clip, now: Date = Moment.now.date) -> String {
        let seconds = max(0, now.timeIntervalSince(clip.created))
        if seconds < 45 {
            return "just now"
        }
        if seconds < 3600 {
            return "\(Int(seconds / 60))m ago"
        }
        if seconds < 86400 {
            return "\(Int(seconds / 3600))h ago"
        }
        return "\(Int(seconds / 86400))d ago"
    }

    public static let recentLabels = Array("jkl;fdsa").map(String.init)

    public static let pinSlots = 4

    public static func nextFreeSlot(taken: Set<Int>, slots: Int = pinSlots) -> Int? {
        (1 ... slots).reversed().first { !taken.contains($0) }
    }

    public static func settlingSlots(_ clips: [Clip], slots: Int = pinSlots) -> [Clip] {
        var out = clips
        var taken = Set<Int>()
        var homeless: [Int] = []
        for index in out.indices {
            guard let slot = out[index].pinnedSlot else { continue }
            if (1 ... slots).contains(slot), taken.insert(slot).inserted {
                continue
            }
            homeless.append(index)
        }
        for index in homeless {
            let slot = nextFreeSlot(taken: taken, slots: slots)
            out[index].pinnedSlot = slot
            if let slot {
                taken.insert(slot)
            } else {
                out[index].keptName = nil
            }
        }
        return out
    }

    public static func offeredName(for clip: Clip, limit: Int = 24) -> String {
        if clip.kind == .file {
            let first = clip.fileFacts?.first?.name
                ?? clip.preview.split(separator: "\n").first.map { ($0 as NSString).lastPathComponent }
            return first.map { offeredName(fromText: $0, limit: limit) } ?? "Files"
        }
        if clip.kind == .image {
            let lines = clip.preview.split(separator: "\n", maxSplits: 1)
            let caption = lines.count > 1 ? String(lines[1]) : ""
            return caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Image" : offeredName(fromText: caption, limit: limit)
        }
        return offeredName(fromText: clip.preview, limit: limit)
    }

    static func offeredName(fromText raw: String, limit: Int) -> String {
        var text = raw
        if let first = ClipSecret.spans(in: raw).first {
            text = (raw as NSString).substring(to: first.range.location)
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Secret"
            }
        }
        let words = text.split(whereSeparator: { $0.isWhitespace })
        var name = ""
        for word in words {
            let next = name.isEmpty ? String(word) : name + " " + word
            if next.count > limit {
                break
            }
            name = next
        }
        if name.isEmpty, let first = words.first {
            name = String(first.prefix(limit))
        }
        return name.isEmpty ? "Keepsake" : name
    }

    public static func name(of clip: Clip) -> String {
        clip.keptName ?? offeredName(for: clip)
    }

    public static func trim(_ clips: [Clip],
                            maxBytes: Int,
                            maxItems: Int) -> [String]
    {
        var looseCount = 0
        var total = 0
        for clip in clips {
            total += clip.bytes
            if !clip.isPinned {
                looseCount += 1
            }
        }
        guard looseCount > maxItems || total > maxBytes else { return [] }

        var loose = clips.filter { !$0.isPinned }.sorted { $0.created > $1.created }
        var doomed: [String] = []
        if loose.count > maxItems {
            for clip in loose[maxItems...] {
                doomed.append(clip.id)
                total -= clip.bytes
            }
            loose.removeSubrange(maxItems...)
        }
        while total > maxBytes, let oldest = loose.popLast() {
            doomed.append(oldest.id)
            total -= oldest.bytes
        }
        return doomed
    }

    public static func merging(_ existing: [Clip], with arrival: Clip) -> [Clip] {
        var out = existing
        if let index = out.firstIndex(where: { $0.id == arrival.id }) {
            let known = out[index]
            out.remove(at: index)
            var promoted = arrival
            promoted.pinnedSlot = known.pinnedSlot
            promoted.keptName = known.keptName
            if known.kind == arrival.kind {
                promoted.preview = known.preview
                promoted.lines = known.lines ?? arrival.lines
                promoted.characters = known.characters ?? arrival.characters
                promoted.fileFacts = arrival.fileFacts ?? known.fileFacts
                promoted.fileBookmarks = arrival.fileBookmarks ?? known.fileBookmarks
            }
            out.insert(promoted, at: 0)
            return out
        }
        out.insert(arrival, at: 0)
        return out
    }

    public static func recents(_ clips: [Clip]) -> [Clip] {
        clips.filter { !$0.isPinned }
    }

    public static func pins(_ clips: [Clip]) -> [Clip] {
        clips.filter(\.isPinned).sorted { ($0.pinnedSlot ?? 0) < ($1.pinnedSlot ?? 0) }
    }

    public static func sourceCounts(_ clips: [Clip]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for clip in clips where !clip.isPinned {
            if let name = clip.sourceAppName {
                counts[name, default: 0] += 1
            }
        }
        return counts
    }

    public static func relevance(of preview: String, to needle: String) -> Double? {
        guard !needle.isEmpty else { return 0 }
        let ascii = isASCII(needle)
        if ascii, !containsInOrder(needle, in: preview) {
            return nil
        }
        if let position = literalPosition(of: needle, in: preview) {
            return 1000 - Double(min(position, 800)) * 0.5
        }
        guard needle.count >= 2 else { return nil }
        return lettersInOrder(needle, in: preview)
    }

    private static func lettersInOrder(_ needle: String, in candidate: String) -> Double? {
        let q = Array(needle.lowercased())
        let lower = Array(candidate.lowercased())
        var qi = 0
        var score = 0.0
        var lastMatch = -10
        var i = 0
        var previousOriginal: Character?
        for original in candidate {
            defer { previousOriginal = original; i += 1 }
            guard qi < q.count, i < lower.count, lower[i] == q[qi] else { continue }
            var gain = 1.0
            if i == 0 {
                gain += 3
            } else {
                let previous = lower[i - 1]
                if previous == " " || previous == "-" || previous == "." || previous == "_" {
                    gain += 2.5
                } else if original.isUppercase, previousOriginal?.isLowercase == true {
                    gain += 2
                }
            }
            if i == lastMatch + 1 {
                gain += 1.5
            }
            score += gain
            lastMatch = i
            qi += 1
        }
        guard qi == q.count else { return nil }
        if lower.starts(with: q) {
            score += 2
        }
        return score
    }

    private static func literalPosition(of needle: String, in hay: String) -> Int? {
        guard let hit = hay.range(of: needle, options: [.caseInsensitive]) else { return nil }
        return hay.distance(from: hay.startIndex, to: hit.lowerBound)
    }

    private static func isASCII(_ text: String) -> Bool {
        text.utf8.allSatisfy { $0 < 128 }
    }

    private static func containsInOrder(_ needle: String, in hay: String) -> Bool {
        let n = Array(needle.utf8)
        var matched = 0
        for byte in hay.utf8 {
            let folded = (byte >= 65 && byte <= 90) ? byte + 32 : byte
            if folded == n[matched] {
                matched += 1
                if matched == n.count {
                    return true
                }
            }
        }
        return false
    }

    static let hostRelevance = 550.0
    static let nameRelevance = hostRelevance

    public static func relevance(of clip: Clip, to needle: String) -> Double? {
        let text = relevance(of: clip.preview, to: needle)
        var score = text
        if let host = clip.sourceHost, !needle.isEmpty, host.contains(needle) {
            score = max(score ?? 0, hostRelevance)
        }
        if !needle.isEmpty, let name = clip.color?.name.lowercased(), name.contains(needle) {
            score = max(score ?? 0, nameRelevance)
        }
        if !needle.isEmpty, let terms = searchTerms(of: clip), terms.contains(needle) {
            score = max(score ?? 0, fileRelevance)
        }
        return score
    }

    static let fileRelevance = hostRelevance

    public static func search(_ clips: [Clip], query: String,
                              index: ClipboardSearchIndex = ClipboardSearchIndex()) -> [Clip]
    {
        index.search(clips, query: query)
    }
}

public extension Clipboard {
    enum ImageFormat: String, Equatable {
        case png, jpeg, tiff

        public static func forExtension(_ ext: String) -> ImageFormat? {
            switch ext.lowercased() {
            case "png": .png
            case "jpg", "jpeg": .jpeg
            case "tif", "tiff": .tiff
            default: nil
            }
        }
    }

    static func imageFileName(for clip: Clip, timeZone: TimeZone = .current) -> String {
        let source = (clip.sourceHost ?? clip.sourceAppName ?? "Image")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stamp = formatter.string(from: clip.created)
        return "\(source.isEmpty ? "Image" : source) \(stamp).png"
    }

    static func saveDestination(typed: String, offered: String, folder: String,
                                home: String) -> String
    {
        var name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            name = offered
        }
        if name.hasSuffix("/") {
            name += offered
        }
        let expanded = expandingHome(name, home: home)
        let path: String = if expanded.hasPrefix("/") {
            expanded
        } else {
            expandingHome(folder, home: home) + "/" + expanded
        }
        var parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if let last = parts.last {
            let ext = (last as NSString).pathExtension
            if ImageFormat.forExtension(ext) == nil {
                parts[parts.count - 1] = last + ".png"
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    static func expandingHome(_ path: String, home: String) -> String {
        if path == "~" {
            return home
        }
        if path.hasPrefix("~/") {
            return home + path.dropFirst()
        }
        return path
    }

    static func saveFormat(of path: String) -> ImageFormat {
        ImageFormat.forExtension((path as NSString).pathExtension) ?? .png
    }

    static func folderName(of path: String, home: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        if folder == home {
            return "home"
        }
        return (folder as NSString).lastPathComponent
    }
}

public extension Clipboard {
    static func reading(of clip: Clip, units: ClipQuantity.System,
                        now: Date = Moment.now.date, paths: [URL]? = nil) -> String?
    {
        if clip.pastesAsFiles {
            return paths.flatMap { $0.isEmpty ? nil : quotedPaths($0) }
        }
        return readingOfText(clip, units: units, now: now)
    }

    static func pathsOnCard(_ urls: [URL], home: String = NSHomeDirectory()) -> String {
        urls.map { url -> String in
            let path = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
            let parts = path.split(separator: "/", omittingEmptySubsequences: true)
            let depth = parts.first == "~" ? parts.count - 1 : parts.count
            return depth > 3 ? "…/" + parts.suffix(2).joined(separator: "/") : path
        }.joined(separator: "\n")
    }

    private static func readingOfText(_ clip: Clip, units: ClipQuantity.System, now: Date) -> String? {
        if let color = clip.color {
            return color.name
        }
        if let time = clip.time {
            return time.note(now: now).local
        }
        if let read = clip.quantity?.note(into: units) {
            return read.exact ?? read.voice
        }
        if let sum = clip.sum {
            return sum.voice()
        }
        return nil
    }

    static func quotedPaths(_ urls: [URL]) -> String {
        urls.map { "'" + $0.path.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }.joined(separator: " ")
    }
}
