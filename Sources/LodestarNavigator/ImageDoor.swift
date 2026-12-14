import AppKit
import ImageIO
import LodestarShell
import LodestarWindows
import PDFKit
import Quartz
import UniformTypeIdentifiers

/// The door activates Lodestar: macOS delivers a pinch only to the active application.
package final class ImageDoor {
    package enum Content: Equatable {
        case image, pdf, preview

        static func of(_ type: UTType?) -> Content {
            guard let type else { return .preview }
            if type.conforms(to: .pdf) {
                return .pdf
            }
            if type.conforms(to: .image) {
                return .image
            }
            return .preview
        }

        var logName: String {
            switch self {
            case .image: "image"
            case .pdf: "pdf"
            case .preview: "preview"
            }
        }
    }

    let panel: KeyablePanel
    private(set) var returnsFocusTo: NSRunningApplication?
    private let root = NSView()
    private var backdrop: NSView?
    private let scroll = NSScrollView()
    private let clip = CenteringClipView()
    private let imageView = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    private var keys = NSView()
    private var pdfView: PDFView?
    private var previewView: QLPreviewView?
    private var monitors: [Any] = []
    private var fitted: CGFloat = 1

    private static let margin = Grid.section
    private static let pad = Grid.section
    private static let footerHeight = Grid.margin
    private static let maxMagnification: CGFloat = 8
    static let moveStep: CGFloat = 80
    static let fastMultiplier: CGFloat = 3
    static let zoomStep: CGFloat = 1.25
    static let pageMargin = Grid.group
    static let pageFill: CGFloat = 0.94
    static let pdfScales: ClosedRange<CGFloat> = 0.1 ... maxMagnification

    var isVisible: Bool {
        panel.isVisible
    }

    private(set) var shownImageSize: NSSize?
    private(set) var shownMagnification: CGFloat?
    private(set) var shownCaption: String?
    private(set) var shownContent: Content?
    var magnification: CGFloat {
        scroll.magnification
    }

    package init() {
        panel = KeyablePanel(contentRect: BarTheme.unplaced,
                             styleMask: [], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        // Unhandled keys are swallowed: a key window beeps at each one.
        panel.onKeyDown = { _ in true }
        SoftShadow.host(root, in: panel, cornerRadius: BarTheme.surfaceRadius)
        backdrop = Ceramic.installPane(in: root, cornerRadius: BarTheme.surfaceRadius)

        scroll.contentView = clip
        scroll.documentView = imageView
        scroll.allowsMagnification = true
        scroll.maxMagnification = Self.maxMagnification
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.usesPredominantAxisScrolling = false
        clip.drawsBackground = false

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter

        caption.setRole(.meta, tabular: true)
        caption.textColor = BarTheme.secondaryColor
        caption.lineBreakMode = .byTruncatingTail
        root.addSubview(scroll)
        root.addSubview(caption)
    }

    static func fit(pixels: CGSize, within room: CGSize) -> CGSize {
        guard pixels.width > 0, pixels.height > 0, room.width > 0, room.height > 0 else {
            return .zero
        }
        let scale = min(1, room.width / pixels.width, room.height / pixels.height)
        return CGSize(width: (pixels.width * scale).rounded(.down),
                      height: (pixels.height * scale).rounded(.down))
    }

    static func footer(_ content: Content, saves: Bool) -> [Keycaps.Gesture] {
        let back = Keycaps.Gesture(["esc"], "back")
        if content == .preview {
            return [back]
        }
        let moving: [Keycaps.Gesture] = [
            .init(["H", "J", "K", "L"], "move"), .init(["⇧"], "faster"), .init(["+", "−"], "zoom"),
        ]
        return moving + (saves ? [.init(["S"], "save")] : []) + [back]
    }

    static func pixelSize(of properties: [CFString: Any]) -> CGSize? {
        guard var width = properties[kCGImagePropertyPixelWidth] as? Int,
              var height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        if let turn = properties[kCGImagePropertyOrientation] as? Int, (5 ... 8).contains(turn) {
            swap(&width, &height)
        }
        return CGSize(width: width, height: height)
    }

    static func loadImage(at url: URL) -> (image: NSImage, pixels: CGSize)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixels = pixelSize(of: properties),
              let image = NSImage(contentsOf: url) else { return nil }
        return (image, pixels)
    }

    package func show(image: NSImage, pixels: CGSize, caption text: String, saves: Bool = true) {
        present(.image, saves: saves, caption: text) { room in
            let size = Self.fit(pixels: pixels, within: room)
            let fit = pixels.width > 0 ? size.width / pixels.width : 1
            shownImageSize = size
            shownMagnification = fit

            scroll.isHidden = false
            scroll.frame = NSRect(x: Self.pad, y: Self.footerHeight + Self.pad,
                                  width: room.width, height: room.height)
            imageView.image = image
            imageView.frame = NSRect(origin: .zero, size: pixels)
            scroll.minMagnification = max(0.02, fit * 0.5)
            scroll.magnification = fit
            clip.scroll(to: .zero)
            scroll.reflectScrolledClipView(clip)
            fitted = fit
        }
    }

    package func show(pdf document: PDFDocument, caption text: String) {
        present(.pdf, saves: false, caption: text) { room in
            let view = PDFView(frame: NSRect(x: Self.pad, y: Self.footerHeight + Self.pad,
                                             width: room.width, height: room.height))
            Self.configure(view, showing: document)
            root.addSubview(view)
            pdfView = view
            if let first = document.page(at: 0) {
                let page = first.bounds(for: view.displayBox)
                view.autoScales = false
                view.scaleFactor = Self.pageScale(page: page.size, room: room)
                view.go(to: PDFDestination(page: first, at: NSPoint(x: page.minX, y: page.maxY)))
            }
        }
    }

    static func pageScale(page: CGSize, room: CGSize) -> CGFloat {
        guard page.width > 0, page.height > 0, room.width > 0, room.height > 0 else { return 1 }
        return min(room.height * pageFill / page.height, room.width / page.width)
    }

    package func show(preview url: URL, caption text: String) {
        present(.preview, saves: false, caption: text) { room in
            guard let view = QLPreviewView(frame: NSRect(x: Self.pad, y: Self.footerHeight + Self.pad,
                                                         width: room.width, height: room.height),
                                           style: .normal) else { return }
            view.autostarts = true
            // The window is hidden, never closed, so a preview must be closed here or it keeps playing.
            view.shouldCloseWithWindow = false
            view.previewItem = url as NSURL
            root.addSubview(view)
            previewView = view
        }
    }

    @discardableResult
    package func show(file url: URL, kind copied: String?, caption text: String) -> Content {
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .ubiquitousItemDownloadingStatusKey])
        let type = values?.contentType ?? copied.flatMap { UTType($0) }
        let here = !FileSense.dataless(url, values?.ubiquitousItemDownloadingStatus)
        switch here ? Content.of(type) : .preview {
        case .image:
            if let (image, pixels) = Self.loadImage(at: url) {
                show(image: image, pixels: pixels, caption: text, saves: false)
                return .image
            }
        case .pdf:
            if let document = PDFDocument(url: url) {
                show(pdf: document, caption: text)
                return .pdf
            }
        case .preview:
            break
        }
        show(preview: url, caption: text)
        return .preview
    }

    static func configure(_ view: PDFView, showing document: PDFDocument) {
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: pageMargin, left: pageMargin,
                                             bottom: pageMargin, right: pageMargin)
        view.pageShadowsEnabled = false
        view.backgroundColor = .clear
        view.acceptsDraggedFiles = false
        view.document = document
        // Overlay scrollers: with Always show scroll bars a legacy scroller takes width from the fitted pages.
        if let scroll = view.documentView?.enclosingScrollView {
            scroll.scrollerStyle = .overlay
            scroll.tile()
        }
        view.minScaleFactor = pdfScales.lowerBound
        view.maxScaleFactor = pdfScales.upperBound
        view.autoScales = true
    }

    private func present(_ content: Content, saves: Bool, caption text: String,
                         body: (CGSize) -> Void)
    {
        let screen = ActivePolicy.presentationFrame
        let frame = screen.insetBy(dx: Self.margin, dy: Self.margin)
        let room = CGSize(width: frame.width - Self.pad * 2,
                          height: frame.height - Self.pad * 2 - Self.footerHeight)
        clearRoom()
        shownContent = content
        shownCaption = text

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        panel.setPaneFrame(frame, display: false)
        backdrop?.frame = root.bounds
        scroll.isHidden = true
        body(room)

        caption.stringValue = text
        caption.sizeToFit()
        keys = Keycaps.line(Self.footer(content, saves: saves))
        keys.translatesAutoresizingMaskIntoConstraints = true
        root.addSubview(keys)
        let keySize = keys.fittingSize
        let footerY = ((Self.footerHeight - caption.frame.height) / 2).rounded()
        keys.frame = NSRect(x: frame.width - Self.pad - keySize.width,
                            y: (footerY + (caption.frame.height - keySize.height) / 2).rounded(),
                            width: keySize.width, height: keySize.height)
        caption.frame = NSRect(x: Self.pad, y: footerY,
                               width: max(0, keys.frame.minX - Grid.margin),
                               height: caption.frame.height)

        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            returnsFocusTo = front
        }
        SystemEvents.activateLodestar()
        panel.makeKeyAndOrderFront(nil)
        CATransaction.commit()
        NSAnimationContext.endGrouping()
        if content == .image {
            watchGestures()
        } else {
            stopWatching()
        }
    }

    private func clearRoom() {
        pdfView?.removeFromSuperview()
        pdfView = nil
        previewView?.close()
        previewView?.removeFromSuperview()
        previewView = nil
        keys.removeFromSuperview()
    }

    func hide() {
        stopWatching()
        panel.orderOut(nil)
        if let back = returnsFocusTo, !back.isTerminated {
            SystemEvents.activate(back)
        }
        returnsFocusTo = nil
        clearRoom()
        imageView.image = nil
        shownImageSize = nil
        shownMagnification = nil
        shownCaption = nil
        shownContent = nil
    }
}

extension ImageDoor {
    private func watchGestures() {
        guard monitors.isEmpty else { return }
        let gestures: NSEvent.EventTypeMask = [.magnify, .smartMagnify]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: gestures.union(.scrollWheel),
                                                          handler: { [weak self] event in
                                                              self?.gesture(event)
                                                          })
        {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: gestures,
                                                        handler: { [weak self] event in
                                                            guard let self, self.gesture(event) else { return event }
                                                            return nil
                                                        })
        {
            monitors.append(local)
        }
    }

    private func stopWatching() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
    }

    @discardableResult
    private func gesture(_ event: NSEvent) -> Bool {
        guard isVisible else { return false }
        let pointer = NSEvent.mouseLocation
        guard panel.paneFrame.contains(pointer) else { return false }
        switch event.type {
        case .magnify:
            pinch(by: event.magnification, at: pointer)
        case .smartMagnify:
            smartZoom(at: pointer)
        case .scrollWheel:
            pan(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                precise: event.hasPreciseScrollingDeltas)
        default:
            return false
        }
        return true
    }

    func pinch(by factor: CGFloat, at screenPoint: NSPoint) {
        let target = Self.zoomed(scroll.magnification, by: factor,
                                 floor: scroll.minMagnification, ceiling: scroll.maxMagnification)
        scroll.setMagnification(target, centeredAt: documentPoint(at: screenPoint))
        scroll.reflectScrolledClipView(clip)
    }

    func smartZoom(at screenPoint: NSPoint) {
        let target: CGFloat = abs(scroll.magnification - fitted) < 0.001 ? max(fitted, 1) : fitted
        scroll.setMagnification(min(scroll.maxMagnification, target),
                                centeredAt: documentPoint(at: screenPoint))
        scroll.reflectScrolledClipView(clip)
    }

    func pan(dx: CGFloat, dy: CGFloat, precise: Bool) {
        let step: CGFloat = precise ? 1 : 10
        var origin = clip.bounds.origin
        origin.x -= dx * step / scroll.magnification
        origin.y += dy * step / scroll.magnification
        let bounds = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
        clip.scroll(to: bounds.origin)
        scroll.reflectScrolledClipView(clip)
    }

    static func zoomed(_ current: CGFloat, by factor: CGFloat,
                       floor: CGFloat, ceiling: CGFloat) -> CGFloat
    {
        min(ceiling, max(floor, current * (1 + factor)))
    }

    func move(_ key: String, fast: Bool) {
        switch shownContent {
        case .pdf: return Self.slide(pdfView?.documentView?.enclosingScrollView, key, fast: fast)
        case .preview: return Self.slide(previewView.flatMap { Self.firstScroller(in: $0) }, key, fast: fast)
        case .image, nil: break
        }
        let stride = Self.moveStep * (fast ? Self.fastMultiplier : 1) / scroll.magnification
        var origin = clip.bounds.origin
        switch key {
        case "h": origin.x -= stride
        case "l": origin.x += stride
        case "j": origin.y -= stride
        case "k": origin.y += stride
        default: return
        }
        let bounds = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
        clip.scroll(to: bounds.origin)
        scroll.reflectScrolledClipView(clip)
    }

    func zoom(in zoomIn: Bool) {
        switch shownContent {
        case .pdf:
            if let view = pdfView {
                Self.zoom(view, in: zoomIn)
            }
            return
        case .preview: return
        case .image, nil: break
        }
        let factor = zoomIn ? Self.zoomStep - 1 : 1 / Self.zoomStep - 1
        let target = Self.zoomed(scroll.magnification, by: factor,
                                 floor: scroll.minMagnification, ceiling: scroll.maxMagnification)
        let center = NSPoint(x: clip.bounds.midX, y: clip.bounds.midY)
        scroll.setMagnification(target, centeredAt: center)
        scroll.reflectScrolledClipView(clip)
    }

    static func slide(_ scroller: NSScrollView?, _ key: String, fast: Bool) {
        guard let scroller, let document = scroller.documentView else { return }
        let clipView = scroller.contentView
        let perPoint = clipView.frame.width > 0 ? clipView.bounds.width / clipView.frame.width : 1
        let stride = moveStep * (fast ? fastMultiplier : 1) * perPoint
        guard let origin = slid(clipView.bounds.origin, key, stride: stride,
                                flipped: document.isFlipped) else { return }
        let bounds = clipView.constrainBoundsRect(NSRect(origin: origin, size: clipView.bounds.size))
        clipView.scroll(to: bounds.origin)
        scroller.reflectScrolledClipView(clipView)
    }

    static func zoom(_ view: PDFView, in zoomIn: Bool) {
        let target = zoomed(view.scaleFactor, by: zoomIn ? zoomStep - 1 : 1 / zoomStep - 1,
                            floor: view.minScaleFactor, ceiling: view.maxScaleFactor)
        view.scaleFactor = target
    }

    static func slid(_ origin: NSPoint, _ key: String, stride: CGFloat, flipped: Bool) -> NSPoint? {
        var next = origin
        let down = flipped ? stride : -stride
        switch key {
        case "h": next.x -= stride
        case "l": next.x += stride
        case "j": next.y += down
        case "k": next.y -= down
        default: return nil
        }
        return next
    }

    static func firstScroller(in view: NSView) -> NSScrollView? {
        if let scroller = view as? NSScrollView {
            return scroller
        }
        for child in view.subviews {
            if let found = firstScroller(in: child) {
                return found
            }
        }
        return nil
    }

    var visibleOrigin: NSPoint {
        clip.bounds.origin
    }

    private func documentPoint(at screenPoint: NSPoint) -> NSPoint {
        let inWindow = panel.convertPoint(fromScreen: screenPoint)
        return imageView.convert(inWindow, from: nil)
    }
}

final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        let frame = document.frame
        if rect.width > frame.width {
            rect.origin.x = frame.minX - (rect.width - frame.width) / 2
        }
        if rect.height > frame.height {
            rect.origin.y = frame.minY - (rect.height - frame.height) / 2
        }
        return rect
    }
}
