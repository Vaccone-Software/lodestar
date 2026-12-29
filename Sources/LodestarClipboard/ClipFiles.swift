import Foundation
import UniformTypeIdentifiers

public extension Clipboard {
    static let fileFactsKept = 12

    static let thumbnailedFiles = 4

    static let fileCardNames = 3

    struct FileFact: Codable, Equatable, Sendable {
        public var name: String
        public var folder: String
        public var kind: String
        public var type: String?
        public var bytes: Int?
        public var items: Int?
        public var detail: String?
        public var pictured: Bool?
        public var site: String?
        public var title: String?

        public init(name: String, folder: String, kind: String, type: String? = nil,
                    bytes: Int? = nil, items: Int? = nil, detail: String? = nil, pictured: Bool? = nil,
                    site: String? = nil, title: String? = nil)
        {
            self.name = name
            self.folder = folder
            self.kind = kind
            self.type = type
            self.bytes = bytes
            self.items = items
            self.detail = detail
            self.pictured = pictured
            self.site = site
            self.title = title
        }
    }

    internal static func searchTerms(of clip: Clip) -> String? {
        guard clip.pastesAsFiles, let facts = clip.fileFacts, !facts.isEmpty else { return nil }
        return facts.map { fact -> String in
            var words = [fact.name, (fact.name as NSString).pathExtension, fact.folder, fact.kind]
            words += kindWords(type: fact.type, folder: fact.items != nil)
            if let site = fact.site {
                words.append(site)
            }
            if let title = fact.title {
                words.append(title)
            }
            return words.filter { !$0.isEmpty }.joined(separator: " ")
        }.joined(separator: "\n").lowercased()
    }

    static func siteName(_ addresses: [String]) -> String? {
        addresses.lazy.compactMap { URL(string: $0) }
            .filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
            .compactMap(\.host).first
            .map { $0.lowercased().hasPrefix("www.") ? String($0.dropFirst(4)) : $0.lowercased() }
    }

    internal static func kindWords(type identifier: String?, folder: Bool) -> [String] {
        if folder {
            return ["folder"]
        }
        guard let type = identifier.flatMap(UTType.init) else { return [] }
        let kinds: [(UTType, [String])] = [
            (.pdf, ["pdf", "document"]), (.image, ["image", "photo", "picture"]),
            (.movie, ["video", "movie"]), (.audio, ["audio", "sound", "music"]),
            (.archive, ["archive", "zip"]), (.sourceCode, ["code"]), (.text, ["text", "document"]),
            (.presentation, ["presentation", "slides"]), (.spreadsheet, ["spreadsheet"]),
            (.application, ["app"]),
        ]
        return kinds.filter { type.conforms(to: $0.0) }.flatMap(\.1)
    }

    static let imageTypes: Set<String> = ["public.png", "public.tiff"]

    static func picture(among natives: [(type: String, data: Data)]) -> (type: String, data: Data)? {
        natives.first { imageTypes.contains($0.type) }
    }

    static func kind(ofCopy itemTypes: [[String]]) -> Kind {
        guard let first = itemTypes.first else { return .text }
        if first.contains(where: { imageTypes.contains($0) }) {
            return .image
        }
        return itemTypes.allSatisfy { $0.contains(fileURLType) } ? .file : .text
    }

    static func fileURL(from data: Data) -> URL? {
        guard let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))),
            let url = URL(string: text), url.isFileURL,
            let resolved = (url as NSURL).filePathURL, !resolved.path.hasPrefix("/.file/")
        else { return nil }
        return resolved
    }

    static let fileBookmarksKept = 200

    enum FilePlace: Equatable, Sendable {
        case here(URL)
        case trashed(URL)
        case gone
        case away

        public var url: URL? {
            switch self {
            case let .here(url): url
            case .trashed, .gone, .away: nil
            }
        }
    }

    static func fileAddress(in item: ClipboardContent.Item) -> Data? {
        item.natives.first { $0.type == fileURLType }?.data
    }

    static func identityData(of items: [ClipboardContent.Item], kind: Kind) -> Data {
        identityData(items: items.map { item in
            (kind == .file ? fileAddress(in: item) : nil) ?? item.plain ?? item.natives.first?.data ?? Data()
        })
    }

    static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: [], includingResourceValuesForKeys: [.volumeURLKey], relativeTo: nil)
    }

    static func place(bookmark: Data?, address: Data?,
                      exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) })
        -> (place: FilePlace, bookmark: Data?)
    {
        if let bookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
            {
                let found = place(of: url, exists: exists)
                return (found, stale && found.url != nil ? Self.bookmark(for: url) : nil)
            }
            if let volume = URL.resourceValues(forKeys: [.volumeURLKey], fromBookmarkData: bookmark)?.volume,
               !exists(volume.path)
            {
                return (.away, nil)
            }
            return (.gone, nil)
        }
        guard let address, let url = fileURL(from: address) else { return (.away, nil) }
        let found = place(of: url, exists: exists)
        return (found, found.url != nil ? Self.bookmark(for: url) : nil)
    }

    internal static func place(of url: URL, exists: (String) -> Bool) -> FilePlace {
        if exists(url.path) {
            return isInTrash(url) ? .trashed(url) : .here(url)
        }
        return diskIsHere(for: url, exists: exists) ? .gone : .away
    }

    internal static func diskIsHere(for url: URL, exists: (String) -> Bool) -> Bool {
        let parts = url.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return true }
        return exists("/Volumes/\(parts[2])")
    }

    static func isInTrash(_ url: URL) -> Bool {
        url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    static func fileURLs(in items: [ClipboardContent.Item]) -> [URL] {
        items.compactMap { item in
            item.natives.first { $0.type == fileURLType }.flatMap { fileURL(from: $0.data) }
        }
    }

    static func fileNames(of url: URL) -> (name: String, folder: String) {
        (url.lastPathComponent, url.deletingLastPathComponent().lastPathComponent)
    }

    static func namesOnCard(of clip: Clip) -> [String] {
        if let facts = clip.fileFacts, !facts.isEmpty {
            return facts.map(\.name)
        }
        return clip.preview.split(separator: "\n").map { ($0 as NSString).lastPathComponent }.filter { !$0.isEmpty }
    }

    static func moreLine(_ count: Int, short: Bool = false) -> String {
        short ? "+\(count)" : "and \(count) more"
    }

    static func nameLines(names: [String], total: Int) -> [(text: String, grey: Bool)] {
        guard total > fileCardNames else { return names.prefix(total).map { ($0, false) } }
        return names.prefix(fileCardNames - 1).map { ($0, false) } + [(moreLine(total - (fileCardNames - 1)), true)]
    }

    static func byteText(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: Int64(bytes))
    }

    static func itemsText(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count) items"
    }

    static func sizeText(of fact: FileFact) -> String? {
        if let bytes = fact.bytes {
            return byteText(bytes)
        }
        return fact.items.map(itemsText)
    }

    static func totalBytes(of facts: [FileFact], itemCount: Int) -> Int? {
        guard !facts.isEmpty, facts.count == itemCount else { return nil }
        var total = 0
        for fact in facts {
            guard let bytes = fact.bytes else { return nil }
            total += bytes
        }
        return total
    }

    static func allMissing(_ present: [Bool]?) -> Bool {
        guard let present, !present.isEmpty else { return false }
        return present.allSatisfy { !$0 }
    }

    static func fileCaption(of clip: Clip, age: String, withKind: Bool = true,
                            missing: Bool = false) -> String
    {
        if missing {
            return "Missing"
        }
        guard let facts = clip.fileFacts, !facts.isEmpty else { return Caption.line([age]) }
        if clip.itemCount > 1 {
            return Caption.line([totalBytes(of: facts, itemCount: clip.itemCount).map(byteText), age])
        }
        let fact = facts[0]
        return Caption.line([withKind ? fact.kind : nil, sizeText(of: fact), age])
    }

    static func fileDoorCaption(of clip: Clip) -> String {
        let fact = clip.fileFacts?.first
        return Caption.line([fact?.name ?? namesOnCard(of: clip).first, fact?.folder, fact?.kind,
                             fact.flatMap(sizeText), fact?.detail])
    }

    static func fileSpeech(of clip: Clip, missing: Bool = false) -> String {
        let count = clip.itemCount
        let names = namesOnCard(of: clip)
        var said: String
        if count == 1 {
            let fact = clip.fileFacts?.first
            said = Caption.line(["File " + (names.first ?? "copied"), fact.map { "in " + $0.folder }, fact?.kind,
                                 fact?.detail])
        } else {
            let lines = nameLines(names: names, total: count)
            said = "\(count) files" + (lines.isEmpty ? "" : ": " + lines.map(\.text).joined(separator: ", "))
        }
        if missing {
            said += ", missing"
        }
        return said
    }

    static func pagesDetail(_ pages: Int) -> String? {
        pages > 0 ? (pages == 1 ? "1 page" : "\(pages) pages") : nil
    }

    static func dimensionsDetail(width: Int, height: Int) -> String? {
        width > 0 && height > 0 ? "\(width) × \(height)" : nil
    }

    static func durationDetail(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let whole = Int(seconds)
        let (hours, minutes, rest) = (whole / 3600, whole % 3600 / 60, whole % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}
