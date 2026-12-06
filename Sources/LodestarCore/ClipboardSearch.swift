import Foundation

public final class ClipboardSearchIndex {
    struct Key {
        let preview: String
        let folded: [UInt8]
        let ascii: Bool
        let name: [UInt8]?
        let files: [UInt8]?
        let facts: [Clipboard.FileFact]?
    }

    private var keys: [String: Key] = [:]

    public init() {}

    func key(for clip: Clipboard.Clip) -> Key {
        if let key = keys[clip.id], key.preview == clip.preview, key.facts == clip.fileFacts {
            return key
        }
        var folded = Array(clip.preview.utf8)
        var ascii = true
        folded.withUnsafeMutableBufferPointer { bytes in
            for i in bytes.indices {
                let byte = bytes[i]
                if byte &- 0x41 < 26 {
                    bytes[i] = byte | 0x20
                } else if byte >= 0x80 {
                    ascii = false
                }
            }
        }
        let key = Key(preview: clip.preview, folded: folded, ascii: ascii,
                      name: clip.color.map { Array($0.name.utf8).map(Self.fold) },
                      files: Clipboard.searchTerms(of: clip).map { Array($0.utf8) },
                      facts: clip.fileFacts)
        keys[clip.id] = key
        return key
    }

    public func search(_ clips: [Clipboard.Clip], query: String) -> [Clipboard.Clip] {
        search(recents: Clipboard.recents(clips), query: query)
    }

    public func search(recents: [Clipboard.Clip], query: String) -> [Clipboard.Clip] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return recents }
        defer {
            if keys.count > recents.count * 2 + 64 {
                prune(keeping: recents)
            }
        }
        let bytes = Array(needle.utf8)
        let ascii = bytes.allSatisfy { $0 < 128 }
        return recents
            .enumerated()
            .compactMap { position, clip -> (Clipboard.Clip, Double, Int)? in
                let score = ascii ? relevance(of: clip, to: bytes, needle: needle)
                    : Clipboard.relevance(of: clip, to: needle)
                return score.map { (clip, $0, position) }
            }
            .sorted { $0.1 == $1.1 ? $0.2 < $1.2 : $0.1 > $1.1 }
            .map(\.0)
    }

    func relevance(of clip: Clipboard.Clip, to needle: [UInt8], needle text: String) -> Double? {
        let key = key(for: clip)
        var score = Self.textRelevance(key, needle)
        if let host = clip.sourceHost, host.contains(text) {
            score = max(score ?? 0, Clipboard.hostRelevance)
        }
        if let name = key.name, Self.find(needle, in: name) != nil {
            score = max(score ?? 0, Clipboard.nameRelevance)
        }
        if let files = key.files, Self.find(needle, in: files) != nil {
            score = max(score ?? 0, Clipboard.fileRelevance)
        }
        return score
    }

    static func textRelevance(_ key: Key, _ needle: [UInt8]) -> Double? {
        guard containsInOrder(needle, in: key.folded) else { return nil }
        if let offset = find(needle, in: key.folded) {
            return 1000 - Double(min(characterPosition(offset, in: key), 800)) * 0.5
        }
        guard needle.count >= 2 else { return nil }
        return lettersInOrder(needle, key)
    }

    private static func characterPosition(_ offset: Int, in key: Key) -> Int {
        if key.ascii {
            return offset
        }
        let preview = key.preview
        let index = preview.utf8.index(preview.utf8.startIndex, offsetBy: offset)
        return preview.distance(from: preview.startIndex, to: index)
    }

    static func lettersInOrder(_ needle: [UInt8], _ key: Key) -> Double? {
        var preview = key.preview
        if let score = preview.utf8.withContiguousStorageIfAvailable({ lettersInOrder(needle, key.folded, $0) }) {
            return score
        }
        preview.makeContiguousUTF8()
        return preview.utf8.withContiguousStorageIfAvailable { lettersInOrder(needle, key.folded, $0) } ?? nil
    }

    private static func lettersInOrder(_ needle: [UInt8], _ folded: [UInt8],
                                       _ original: UnsafeBufferPointer<UInt8>) -> Double?
    {
        var matched = 0, score = 0.0, last = -10
        for i in folded.indices where matched < needle.count && folded[i] == needle[matched] {
            var gain = 1.0
            if i == 0 {
                gain += 3
            } else {
                let previous = folded[i - 1]
                if previous == 0x20 || previous == 0x2D || previous == 0x2E || previous == 0x5F {
                    gain += 2.5
                } else if (0x41 ... 0x5A).contains(original[i]), (0x61 ... 0x7A).contains(original[i - 1]) {
                    gain += 2
                }
            }
            if i == last + 1 {
                gain += 1.5
            }
            score += gain
            last = i
            matched += 1
        }
        guard matched == needle.count else { return nil }
        if folded.starts(with: needle) {
            score += 2
        }
        return score
    }

    private static func containsInOrder(_ needle: [UInt8], in hay: [UInt8]) -> Bool {
        hay.withUnsafeBufferPointer { (buffer: UnsafeBufferPointer<UInt8>) -> Bool in
            guard let start = buffer.baseAddress else { return false }
            var offset = 0
            for byte in needle {
                let remaining = buffer.count - offset
                guard remaining > 0, let hit = memchr(start + offset, Int32(byte), remaining) else { return false }
                offset = UnsafeRawPointer(start).distance(to: UnsafeRawPointer(hit)) + 1
            }
            return true
        }
    }

    static func find(_ needle: [UInt8], in hay: [UInt8]) -> Int? {
        guard !needle.isEmpty, hay.count >= needle.count else { return nil }
        return hay.withUnsafeBytes { h in
            needle.withUnsafeBytes { n in
                memmem(h.baseAddress, h.count, n.baseAddress, n.count)
                    .map { h.baseAddress!.distance(to: UnsafeRawPointer($0)) }
            }
        }
    }

    private static func fold(_ byte: UInt8) -> UInt8 {
        (0x41 ... 0x5A).contains(byte) ? byte + 32 : byte
    }

    private func prune(keeping clips: [Clipboard.Clip]) {
        let live = Set(clips.map(\.id))
        keys = keys.filter { live.contains($0.key) }
    }
}
