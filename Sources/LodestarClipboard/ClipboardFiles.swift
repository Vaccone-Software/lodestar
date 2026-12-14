import Foundation
import LodestarCore
import LodestarRecords
import StoicSealed
import StoicStore

public struct ClipboardFiles: Sendable {
    public let root: URL
    public let folder: String

    private let sealedFile: SealedObjectFile

    public init(root: URL, folder: String = "v2") {
        self.root = root
        self.folder = folder
        sealedFile = SealedObjectFile(fileSystem: OwnerOnly.fileSystem, options: .init(durability: .standard))
    }

    public var base: URL {
        root.appendingPathComponent(folder, isDirectory: true)
    }

    public var items: URL {
        base.appendingPathComponent("items", isDirectory: true)
    }

    public var thumbs: URL {
        base.appendingPathComponent("thumbs", isDirectory: true)
    }

    public var indexPath: String {
        base.appendingPathComponent("index.sj").path
    }

    public func itemURL(_ storage: String) -> URL {
        items.appendingPathComponent(storage)
    }

    public func thumbURL(_ storage: String, index: Int = 0) -> URL {
        thumbs.appendingPathComponent(ClipboardSealed.thumbName(storage, index: index))
    }

    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    public func prepare(fileSystem: any FileSystem) {
        for directory in [base, items, thumbs] {
            SealedDirectory.ensure(directory.path, fileSystem: fileSystem)
        }
    }

    public func writeBlob(storage: String, key: SealingKey, items content: [ClipboardContent.Item]) throws {
        try write(ClipboardContent.encode(content), to: itemURL(storage), ClipboardSealed.blobContext(storage), key)
    }

    public enum BlobRead {
        case items([ClipboardContent.Item])
        case missing
        case unreadable(String)
    }

    public func readBlob(storage: String, key: SealingKey) -> BlobRead {
        switch open(itemURL(storage), ClipboardSealed.blobContext(storage), key) {
        case .missing: return .missing
        case let .unreadable(why): return .unreadable(why)
        case let .bytes(plain):
            guard let items = ClipboardContent.decode(plain) else { return .unreadable("the blob is not a container") }
            return .items(items)
        }
    }

    public func writeThumb(storage: String, key: SealingKey, png: Data, index: Int = 0) throws {
        try write([UInt8](png), to: thumbURL(storage, index: index),
                  ClipboardSealed.thumbContext(storage, index: index), key)
    }

    public func readThumb(storage: String, key: SealingKey, index: Int = 0) -> Data? {
        if case let .bytes(plain) = open(thumbURL(storage, index: index),
                                         ClipboardSealed.thumbContext(storage, index: index), key)
        {
            return Data(plain)
        }
        return nil
    }

    public func hasThumb(storage: String, index: Int = 0) -> Bool {
        access(thumbURL(storage, index: index).path, F_OK) == 0
    }

    public func remove(storages: [String]) {
        for storage in storages where ClipboardSealed.isStorageName(storage) {
            unlink(itemURL(storage).path)
            for index in 0 ..< Clipboard.thumbnailedFiles {
                unlink(thumbURL(storage, index: index).path)
            }
        }
    }

    @discardableResult
    public func collectGarbage(keeping live: Set<String>) -> Int {
        var removed = 0
        for directory in [items, thumbs] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
                let stem = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? name
                let owner = directory == thumbs ? ClipboardSealed.storage(ofThumbName: name)
                    : (ClipboardSealed.isStorageName(stem) ? stem : nil)
                guard let owner, name.contains(".") || !live.contains(owner) else { continue }
                if unlink(directory.appendingPathComponent(name).path) == 0 {
                    removed += 1
                }
            }
        }
        return removed
    }

    public func storagesOnDisk() -> Set<String> {
        var found: Set<String> = []
        for directory in [items, thumbs] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
                found.insert(name)
            }
        }
        return found
    }

    private enum Opened {
        case bytes([UInt8])
        case missing
        case unreadable(String)
    }

    private func open(_ url: URL, _ context: SealContext, _ key: SealingKey) -> Opened {
        do {
            guard let plain = try sealedFile.read(url.path, context: context, key: key) else { return .missing }
            return .bytes(plain)
        } catch {
            return .unreadable("\(error)")
        }
    }

    private func write(_ plain: [UInt8], to url: URL, _ context: SealContext, _ key: SealingKey) throws {
        if let mode = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int,
           mode & 0o077 != 0
        {
            Log.attempt("clipboard: could not narrow a sealed file to owner-only before replacing it") {
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
        do {
            try sealedFile.write(plain, to: url.path, context: context, key: key)
        } catch {
            throw Failure(description: "\(error)")
        }
    }
}
