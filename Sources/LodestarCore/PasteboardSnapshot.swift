import AppKit
import Foundation
import Stoic
import StoicXPC

public struct PasteboardSnapshot: Codable, Sendable, Equatable {
    public struct Native: Codable, Sendable, Equatable {
        public var type: String
        public var data: Data
        public init(type: String, data: Data) {
            self.type = type
            self.data = data
        }
    }

    public struct Item: Codable, Sendable, Equatable {
        public var types: [String]
        public var plain: String?
        public var fileURL: String?
        public var natives: [Native]

        public init(types: [String], plain: String? = nil, fileURL: String? = nil, natives: [Native] = []) {
            self.types = types
            self.plain = plain
            self.fileURL = fileURL
            self.natives = natives
        }
    }

    public var changeCount: Int
    public var items: [Item]
    public var refusal: String?
    public var sourceURL: String?
    public var declaredSource: String?

    public init(changeCount: Int, items: [Item], refusal: String? = nil, sourceURL: String? = nil,
                declaredSource: String? = nil)
    {
        self.changeCount = changeCount
        self.items = items
        self.refusal = refusal
        self.sourceURL = sourceURL
        self.declaredSource = declaredSource
    }

    public static let declaredSourceType = "org.nspasteboard.source"
}

public struct PasteboardReadRequest: Codable, Sendable, Equatable {
    public var boardName: String
    public var sourceBundleID: String?
    public var excludedApps: [String]

    public init(boardName: String, sourceBundleID: String?, excludedApps: [String]) {
        self.boardName = boardName
        self.sourceBundleID = sourceBundleID
        self.excludedApps = excludedApps
    }
}

public enum PasteboardRead {
    public static let serviceName = "com.vaccone.lodestar.clipboard-reader"

    public static let defaultMaxItemBytes = 20_000_000

    public static func snapshot(of board: NSPasteboard, sourceBundleID: String?,
                                excludedApps: Set<String>,
                                maxItemBytes: Int = defaultMaxItemBytes) -> PasteboardSnapshot
    {
        let changeCount = board.changeCount
        guard let boardItems = board.pasteboardItems, !boardItems.isEmpty else {
            return PasteboardSnapshot(changeCount: changeCount, items: [])
        }
        let types = boardItems.map { $0.types.map(\.rawValue) }
        let declared = types[0].contains(PasteboardSnapshot.declaredSourceType)
            ? boardItems[0].string(forType: NSPasteboard.PasteboardType(PasteboardSnapshot.declaredSourceType))
            .map { String($0.prefix(200)) }
            : nil
        if let refusal = Clipboard.refusalBeforeReading(
            types: types.flatMap(\.self), sourceBundleID: sourceBundleID, declaredSource: declared,
            excludedApps: excludedApps, itemCount: boardItems.count,
        ) {
            return PasteboardSnapshot(changeCount: changeCount,
                                      items: types.map { PasteboardSnapshot.Item(types: $0) },
                                      refusal: "\(refusal)", declaredSource: declared)
        }
        var totalBytes = 0
        var items: [PasteboardSnapshot.Item] = []
        items.reserveCapacity(boardItems.count)
        for (offset, item) in boardItems.enumerated() {
            let plain = item.string(forType: .string)
            let fileURL = item.string(forType: .fileURL)
            if let plain {
                totalBytes += plain.utf8.count
            }
            if let fileURL {
                totalBytes += fileURL.utf8.count
            }
            if totalBytes > maxItemBytes {
                return PasteboardSnapshot(changeCount: changeCount,
                                          items: types.map { PasteboardSnapshot.Item(types: $0) },
                                          refusal: "\(Clipboard.Refusal.tooLarge)", declaredSource: declared)
            }
            var natives: [PasteboardSnapshot.Native] = []
            for type in types[offset] where type != NSPasteboard.PasteboardType.string.rawValue {
                guard let data = item.data(forType: NSPasteboard.PasteboardType(type)) else { continue }
                totalBytes += data.count
                if totalBytes > maxItemBytes {
                    return PasteboardSnapshot(changeCount: changeCount,
                                              items: types.map { PasteboardSnapshot.Item(types: $0) },
                                              refusal: "\(Clipboard.Refusal.tooLarge)", declaredSource: declared)
                }
                natives.append(.init(type: type, data: data))
            }
            items.append(PasteboardSnapshot.Item(types: types[offset],
                                                 plain: plain,
                                                 fileURL: fileURL,
                                                 natives: natives))
        }
        let sourceURL = boardItems[0].string(forType: NSPasteboard.PasteboardType(Clipboard.sourceURLType))
        return PasteboardSnapshot(changeCount: changeCount, items: items, sourceURL: sourceURL,
                                  declaredSource: declared)
    }
}

public extension Backend {
    static let clipboardReader = Backend.system("clipboard.reader")
}

public enum PasteboardReaderAPI {
    public static let read = XPCMethod<PasteboardReadRequest, PasteboardSnapshot, Never>(
        Backend.clipboardReader.readOnly("read", length: .long), ifStuck: .endService(after: .zero),
    )
}

/// Under XPCHost.run (dispatchMain) main-queue blocks run off the main thread; only one-queue serialization matters.
public final class PasteboardReaderService: Sendable {
    public typealias Reader = @Sendable (PasteboardReadRequest) -> PasteboardSnapshot

    public static let systemRead: Reader = { request in
        let board = NSPasteboard(name: NSPasteboard.Name(request.boardName))
        return PasteboardRead.snapshot(of: board, sourceBundleID: request.sourceBundleID,
                                       excludedApps: Set(request.excludedApps))
    }

    public init(host: XPCHost, queue: DispatchQueue = .main, read: @escaping Reader = PasteboardReaderService.systemRead) {
        host.handle(PasteboardReaderAPI.read) { request, _ in
            await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: read(request)) }
            }
        }
    }
}
