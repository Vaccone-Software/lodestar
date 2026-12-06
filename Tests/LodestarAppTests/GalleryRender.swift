import AppKit
@testable import lodestar
@testable import LodestarCore
import XCTest

struct GalleryLook: Equatable {
    let name: String
    let appearance: NSAppearance.Name

    static let day = GalleryLook(name: "day", appearance: .aqua)
    static let night = GalleryLook(name: "night", appearance: .darkAqua)
    static let all = [day, night]

    func apply() {
        NSApplication.shared.appearance = NSAppearance(named: appearance)
        Ceramic.followSystemAppearance()
        BarTheme.accentColor = { BarTheme.internationalOrange }
    }

    static func reset() {
        NSApplication.shared.appearance = LeakRegistry.suiteAppearance
        BarTheme.accentColor = { BarTheme.internationalOrange }
        Ceramic.followSystemAppearance()
        settleMain()
    }

    /// Only an event loop takes queued .appKitDefined events (a run-loop run does not); left, they stall the next XCTest wait.
    static func settleMain(limit: TimeInterval = 30) {
        let deadline = Date().addingTimeInterval(limit)
        var quiet = 0
        while quiet < 3, Date() < deadline {
            var events = 0
            while Date() < deadline,
                  let event = NSApplication.shared.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true)
            {
                NSApplication.shared.sendEvent(event)
                events += 1
            }
            var answered = false
            let asked = Date()
            DispatchQueue.main.async { answered = true }
            while !answered, Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            quiet = events == 0 && Date().timeIntervalSince(asked) < 0.02 ? quiet + 1 : 0
        }
    }
}

enum GalleryRender {
    static var outputDirectory: URL? {
        ProcessInfo.processInfo.environment["LODESTAR_RENDER"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    static let scale: CGFloat = 2

    struct Keyed {
        let window: NSWindow

        func release() {
            MainActor.assumeIsolated { TestKeys.release(window) }
        }
    }

    static let away = NSPoint(x: -30000, y: -30000)

    static func holdingKeys(_ view: NSView) -> Keyed? {
        guard let window = view.window as? CeramicPanel, window.canBecomeKey, !window.isKeyWindow,
              window.firstResponder is WellText else { return nil }
        MainActor.assumeIsolated { TestKeys.give(window) }
        return Keyed(window: window)
    }

    static let desktop = NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)

    static func bitmap(of view: NSView, scale: CGFloat = GalleryRender.scale, keys: Bool = true) -> NSBitmapImageRep {
        let keyed = keys ? holdingKeys(view) : nil
        defer { keyed?.release() }
        prepare(view)
        let size = view.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()),
                                   pixelsHigh: Int((size.height * scale).rounded()), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private static func prepare(_ view: NSView) {
        Ceramic.frontEdges(in: view)
        view.window?.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
    }

    static func bitmap(of view: NSView, region: NSRect, scale: CGFloat = GalleryRender.scale,
                       keys: Bool = true) -> NSBitmapImageRep
    {
        let keyed = keys ? holdingKeys(view) : nil
        defer { keyed?.release() }
        prepare(view)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((region.width * scale).rounded()),
                                   pixelsHigh: Int((region.height * scale).rounded()), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = region.size
        view.cacheDisplay(in: region, to: rep)
        return rep
    }

    /// cacheDisplay draws a view whose children each stand on their own glass with only its last child, so draw each singly.
    static func bitmapBySiblings(of view: NSView, scale: CGFloat = GalleryRender.scale,
                                 room: CGFloat = 40) -> NSBitmapImageRep
    {
        let keyed = holdingKeys(view)
        defer { keyed?.release() }
        Ceramic.frontEdges(in: view)
        view.window?.contentView?.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let size = view.bounds.size
        let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()),
                                   pixelsHigh: Int((size.height * scale).rounded()), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        out.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        for child in view.subviews where !child.isHidden {
            let area = child.bounds.insetBy(dx: -room, dy: -room)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((area.width * scale).rounded()),
                                       pixelsHigh: Int((area.height * scale).rounded()), bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = area.size
            child.cacheDisplay(in: area, to: rep)
            rep.draw(in: child.frame.insetBy(dx: -room, dy: -room), from: .zero, operation: .sourceOver,
                     fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        return out
    }

    static func onDesktop(_ rep: NSBitmapImageRep, margin: CGFloat = 0) -> NSBitmapImageRep {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        let size = NSSize(width: rep.size.width + margin * 2, height: rep.size.height + margin * 2)
        let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()),
                                   pixelsHigh: Int((size.height * scale).rounded()), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        out.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        desktop.setFill()
        NSRect(origin: .zero, size: size).fill()
        rep.draw(in: NSRect(origin: NSPoint(x: margin, y: margin), size: rep.size), from: .zero,
                 operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        return out
    }

    static func trimmed(_ rep: NSBitmapImageRep, margin: CGFloat = 24) -> NSBitmapImageRep {
        guard let data = rep.bitmapData else { return rep }
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        var minX = rep.pixelsWide, minY = rep.pixelsHigh, maxX = -1, maxY = -1
        for y in 0 ..< rep.pixelsHigh {
            for x in 0 ..< rep.pixelsWide where data[y * rep.bytesPerRow + x * 4 + 3] > 6 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return rep }
        let pad = Int(margin * scale)
        let x0 = max(0, minX - pad), y0 = max(0, minY - pad)
        let x1 = min(rep.pixelsWide - 1, maxX + pad), y1 = min(rep.pixelsHigh - 1, maxY + pad)
        let width = x1 - x0 + 1, height = y1 - y0 + 1
        let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        out.size = NSSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        guard let target = out.bitmapData else { return rep }
        for row in 0 ..< height {
            memcpy(target + row * out.bytesPerRow, data + (y0 + row) * rep.bytesPerRow + x0 * 4, width * 4)
        }
        return out
    }

    static func write(_ rep: NSBitmapImageRep, name: String) throws {
        guard let directory = outputDirectory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try png.write(to: directory.appendingPathComponent(name + ".png"))
    }
}
