import CryptoKit
import Foundation
import LodestarCore

public enum ClipboardV1 {
    public struct Index: Codable {
        public var version: Int = 1
        public var clips: [Clipboard.Clip] = []

        public init(clips: [Clipboard.Clip] = []) {
            self.clips = clips
        }
    }

    public static func indexFile(_ root: URL) -> URL {
        root.appendingPathComponent("index.json")
    }

    public static func items(_ root: URL) -> URL {
        root.appendingPathComponent("items", isDirectory: true)
    }

    public static func thumbs(_ root: URL) -> URL {
        root.appendingPathComponent("thumbs", isDirectory: true)
    }

    public static func itemFile(_ root: URL, id: String, item: Int, _ ext: String) -> URL {
        items(root).appendingPathComponent("\(id).\(item == 0 ? ext : "i\(item).\(ext)")")
    }

    public static func plainFile(_ root: URL, id: String, item: Int) -> URL {
        itemFile(root, id: id, item: item, "plain")
    }

    public static func nativeFile(_ root: URL, id: String, item: Int, offset: Int) -> URL {
        itemFile(root, id: id, item: item, "type\(offset)")
    }

    public static func thumbFile(_ root: URL, id: String) -> URL {
        thumbs(root).appendingPathComponent("\(id).png")
    }

    public static func digest(of bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    enum Read {
        case bytes(Data)
        case missing
        case unreadable
    }

    static func read(_ url: URL) -> Read {
        if access(url.path, F_OK) != 0, errno == ENOENT {
            return .missing
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return access(url.path, F_OK) != 0 ? .missing : .unreadable
        }
        return .bytes(data)
    }

    public static func plaintextFiles(_ root: URL) -> [String] {
        var found: [String] = []
        let fm = FileManager.default
        let top = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        for name in top where name == "index.json" || name.hasPrefix("index.json.corrupt-") {
            found.append(name)
        }
        for folder in ["items", "thumbs"] {
            for name in (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? [] {
                found.append(folder + "/" + name)
            }
        }
        return found.sorted()
    }
}

public extension ClipboardV1 {
    static func write(_ clip: Clipboard.Clip, items: [ClipboardContent.Item], thumbnail: Data? = nil, to root: URL) throws {
        let fm = FileManager.default
        for folder in [Self.items(root), thumbs(root)] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for (item, content) in items.enumerated() {
            if let plain = content.plain {
                try PrivateFile.write(plain, to: plainFile(root, id: clip.id, item: item))
            }
            for (offset, native) in content.natives.enumerated() {
                try PrivateFile.write(native.data, to: nativeFile(root, id: clip.id, item: item, offset: offset))
            }
        }
        if let thumbnail {
            try PrivateFile.write(thumbnail, to: thumbFile(root, id: clip.id))
        }
    }

    static func writeIndex(_ clips: [Clipboard.Clip], to root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try PrivateFile.write(encoder.encode(Index(clips: clips)), to: indexFile(root))
    }
}
