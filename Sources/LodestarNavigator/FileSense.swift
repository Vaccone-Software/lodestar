import AppKit
import AVFoundation
import ImageIO
import LodestarClipboard
import LodestarShell
import PDFKit
import QuickLookThumbnailing
import Stoic
import Synchronization
import UniformTypeIdentifiers

package enum FileSense {
    enum Read {
        static let facts = "file.facts"
        static let duration = "file.duration"
        static let picture = "file.picture"
        static let place = "file.place"
    }

    static let slots = 4

    static var deadline: TimeInterval {
        get { seams.withLock { $0.deadline } }
        set { seams.withLock { $0.deadline = newValue } }
    }

    private struct Seams {
        var deadline: TimeInterval = 2
        var backstop: TimeInterval = 1
        var clock: AnyClock?
    }

    private static let seams = Mutex(Seams())

    static let side = 480

    static var clock: AnyClock? {
        get { seams.withLock { $0.clock } }
        set { seams.withLock { $0.clock = newValue } }
    }

    // stoic:allow(nonisolated-unsafe): a test seam that only tests assign, on the main thread before the read that uses it begins (LeakGuard puts it back after); production never writes it, so every read sees the initial value or the one a test set before it
    nonisolated(unsafe) static var thumbnailer: (URL) async -> CGImage? = quickLook

    // stoic:allow(nonisolated-unsafe): a test seam that only tests assign, on the main thread before the read that uses it begins (LeakGuard puts it back after); production never writes it, so every read sees the initial value or the one a test set before it
    nonisolated(unsafe) static var dataless: (URL, URLUbiquitousItemDownloadingStatus?) -> Bool = isDataless

    package struct Picture {
        package let png: Data
        package let pictured: Bool
    }

    package static func fact(for url: URL) -> Clipboard.FileFact {
        let names = Clipboard.fileNames(of: url)
        guard let read = withDeadline(deadline, label: Read.facts, { basics(of: url) }) else {
            return Clipboard.FileFact(name: names.name, folder: names.folder, kind: "Document")
        }
        var fact = read.fact
        fact.site = withDeadline(deadline, label: Read.facts) { site(of: url) }
        if !read.dataless, let type = read.type, !read.isFolder,
           let described = withDeadline(deadline, label: Read.facts, { detail(of: url, type: type) })
        {
            fact.detail = described.detail
            fact.title = described.title
        }
        return fact
    }

    static func site(of url: URL) -> String? {
        let name = "com.apple.metadata:kMDItemWhereFroms"
        let size = getxattr(url.path, name, nil, 0, 0, 0)
        guard size > 0, size < 64 << 10 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard getxattr(url.path, name, &bytes, size, 0, 0) == size,
              let froms = try? PropertyListSerialization.propertyList(from: Data(bytes), format: nil) as? [String]
        else { return nil }
        return Clipboard.siteName(froms)
    }

    private struct Basics {
        var fact: Clipboard.FileFact
        var type: UTType?
        var isFolder: Bool
        var dataless: Bool
    }

    private static func basics(of url: URL) -> Basics {
        let names = Clipboard.fileNames(of: url)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentTypeKey,
                                         .localizedTypeDescriptionKey, .ubiquitousItemDownloadingStatusKey]
        let values = try? url.resourceValues(forKeys: keys)
        let type = values?.contentType
        let isFolder = values?.isDirectory == true && values?.isPackage != true
        let described = values?.localizedTypeDescription
            // stoic:allow(error-text-shown): `type` is a UTType, and its localizedDescription is the system's name for a kind of file ("plain text"), not an error's text.
            ?? type?.localizedDescription.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        var fact = Clipboard.FileFact(name: names.name, folder: names.folder, kind: described ?? "Document",
                                      type: type?.identifier)
        if isFolder {
            fact.items = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles,
            ))?.count
        } else {
            fact.bytes = values?.fileSize
        }
        return Basics(fact: fact, type: type, isFolder: isFolder,
                      dataless: dataless(url, values?.ubiquitousItemDownloadingStatus))
    }

    static func isDataless(_ url: URL, _ status: URLUbiquitousItemDownloadingStatus?) -> Bool {
        if let status, status != .current {
            return true
        }
        var info = stat()
        guard stat(url.path, &info) == 0 else { return false }
        let sfDataless: UInt32 = 0x4000_0000
        return info.st_flags & sfDataless != 0
    }

    private static func detail(of url: URL, type: UTType) -> (detail: String?, title: String?)? {
        if type.conforms(to: .pdf) {
            guard let document = PDFDocument(url: url) else { return nil }
            let title = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (Clipboard.pagesDetail(document.pageCount), title?.isEmpty == false ? title : nil)
        }
        if type.conforms(to: .image) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  var width = properties[kCGImagePropertyPixelWidth] as? Int,
                  var height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
            if let turn = properties[kCGImagePropertyOrientation] as? Int, (5 ... 8).contains(turn) {
                swap(&width, &height)
            }
            return (Clipboard.dimensionsDetail(width: width, height: height), nil)
        }
        if type.conforms(to: .audiovisualContent) {
            return (duration(of: url).flatMap(Clipboard.durationDetail), nil)
        }
        return nil
    }

    private static func duration(of url: URL) -> Double? {
        withAsyncDeadline(deadline, label: Read.duration) {
            guard let time = try? await AVURLAsset(url: url).load(.duration) else { return nil }
            return CMTimeGetSeconds(time)
        }
    }

    package static func picture(of url: URL) -> Picture? {
        if !dataless(url, nil),
           let image = withAsyncDeadline(deadline, label: Read.picture, { [thumbnailer] in await thumbnailer(url) }),
           let png = png(image)
        {
            return Picture(png: png, pictured: true)
        }
        guard let icon = icon(of: url), let png = png(icon) else { return nil }
        return Picture(png: png, pictured: false)
    }

    static func quickLook(_ url: URL) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side / 2, height: side / 2),
                                                   scale: 2, representationTypes: .thumbnail)
        return await awaiting(
            start: { answer in
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                    answer(representation?.cgImage)
                }
            },
            cancel: { QLThumbnailGenerator.shared.cancel(request) },
        )
    }

    static func awaiting<T: Sendable>(start: (@escaping @Sendable (T?) -> Void) -> Void,
                                      cancel: @escaping @Sendable () -> Void) async -> T?
    {
        let pending = Pending<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if pending.wait(continuation) {
                    start { pending.answer($0) }
                }
            }
        } onCancel: {
            cancel()
            pending.answer(nil)
        }
    }

    private final class Pending<T: Sendable>: Sendable {
        private struct State {
            var continuation: CheckedContinuation<T?, Never>?
            var answered = false
            var early: T?
        }

        private let state = Mutex(State())

        func wait(_ continuation: CheckedContinuation<T?, Never>) -> Bool {
            let early: T?? = state.withLock { state in
                if state.answered {
                    return .some(state.early)
                }
                state.continuation = continuation
                return nil
            }
            guard let early else { return true }
            continuation.resume(returning: early)
            return false
        }

        func answer(_ value: T?) {
            let waiting: CheckedContinuation<T?, Never>? = state.withLock { state in
                guard !state.answered else { return nil }
                state.answered = true
                state.early = value
                defer { state.continuation = nil }
                return state.continuation
            }
            waiting?.resume(returning: value)
        }
    }

    private static func icon(of url: URL) -> CGImage? {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        var rect = NSRect(x: 0, y: 0, width: side, height: side)
        guard let drawn = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(drawn, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }

    private static func png(_ image: CGImage) -> Data? {
        guard let out = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    static func withDeadline<T: Sendable>(_ seconds: TimeInterval, label: String, limit: Int = slots,
                                          _ work: @escaping @Sendable () -> T?) -> T?
    {
        BoundedCall.blocking(seconds, label: label, limit: limit, clock: clock, backstop: backstop,
                             start: start, work)
    }

    static func withAsyncDeadline<T: Sendable>(_ seconds: TimeInterval, label: String, limit: Int = slots,
                                               _ work: @escaping @concurrent @Sendable () async -> T?) -> T?
    {
        BoundedCall.awaiting(seconds, label: label, limit: limit, clock: clock, backstop: backstop,
                             start: start, work)
    }

    static var backstop: TimeInterval {
        get { seams.withLock { $0.backstop } }
        set { seams.withLock { $0.backstop = newValue } }
    }

    // stoic:allow(nonisolated-unsafe): a test seam that only tests assign, on the main thread before the read that uses it begins (LeakGuard puts it back after); production never writes it, so every read sees the initial value or the one a test set before it
    nonisolated(unsafe) static var start: (@escaping @Sendable () async -> Void) -> Void = { work in
        Task { await work() }
    }
}
