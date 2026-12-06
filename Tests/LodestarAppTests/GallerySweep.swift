import AppKit
@testable import lodestar
@testable import LodestarCore
import XCTest

struct GalleryPicture {
    let shot: GalleryShot
    let look: GalleryLook
    let root: NSView
    let keep: [AnyObject]

    var name: String {
        shot.name(in: look)
    }
}

enum GallerySweep {
    enum Hours {
        case drawn, every

        func includes(_ shot: GalleryShot) -> Bool {
            switch self {
            case .every: true
            case .drawn: shot.level != GalleryShots.evening
            }
        }
    }

    static func pictures(looks: [GalleryLook] = GalleryLook.all, eyeComfort: Bool = false, hours: Hours = .drawn,
                         drawing: Bool = false,
                         where include: @escaping (GalleryShot) -> Bool = { _ in true },
                         file: StaticString = #filePath, line: UInt = #line) -> AnySequence<GalleryPicture>
    {
        AnySequence {
            Walk(looks: looks, eyeComfort: eyeComfort, hours: hours, drawing: drawing, include: include, file: file, line: line)
        }
    }

    private struct Walk: IteratorProtocol {
        let eyeComfort: Bool
        let hours: Hours
        let drawing: Bool
        let include: (GalleryShot) -> Bool
        let file: StaticString
        let line: UInt
        private var looks: ArraySlice<GalleryLook>
        private var look: GalleryLook?
        private var shots: [GalleryShot] = []
        private var index = 0
        private var dimmed = false

        init(looks: [GalleryLook], eyeComfort: Bool, hours: Hours, drawing: Bool,
             include: @escaping (GalleryShot) -> Bool, file: StaticString, line: UInt)
        {
            self.looks = looks[...]
            self.eyeComfort = eyeComfort
            self.hours = hours
            self.drawing = drawing
            self.include = include
            self.file = file
            self.line = line
        }

        mutating func next() -> GalleryPicture? {
            if dimmed {
                EyeComfortState.shared.set(enabled: false, level: 1); dimmed = false
            }
            while true {
                if index >= shots.count {
                    guard let following = looks.popFirst() else { return nil }
                    look = following
                    following.apply()
                    GalleryHost.drain()
                    shots = GalleryShots.all.filter { $0.looks.contains(following) && hours.includes($0) && include($0) }
                    index = 0
                    continue
                }
                let shot = shots[index]
                index += 1
                guard let look else { return nil }
                if eyeComfort {
                    EyeComfortState.shared.set(enabled: shot.level < 1 || shot.receded, level: shot.level)
                    dimmed = true
                }
                do {
                    let made = try shot.built(in: look, drawing: drawing)
                    GalleryHost.layOut(made.view)
                    return GalleryPicture(shot: shot, look: look, root: made.view, keep: made.keep)
                } catch {
                    XCTFail("\(shot.name(in: look)) could not be built: \(error)", file: file, line: line)
                    if dimmed {
                        EyeComfortState.shared.set(enabled: false, level: 1); dimmed = false
                    }
                }
            }
        }
    }

    static func grouped(_ wrong: [String]) -> [String: [String]] {
        var bySurface: [String: [String]] = [:]
        for message in Set(wrong) {
            let split = message.range(of: ": ")
            let surface = split.map { String(message[..<$0.lowerBound]) } ?? "(unnamed)"
            bySurface[surface, default: []].append(split.map { String(message[$0.upperBound...]) } ?? message)
        }
        return bySurface.mapValues { $0.sorted() }
    }

    static func expectNone(_ wrong: [String], _ rule: String, file: StaticString = #filePath, line: UInt = #line) {
        let bySurface = grouped(wrong)
        for surface in bySurface.keys.sorted() {
            let found = bySurface[surface, default: []]
            XCTFail("\(surface) breaks \"\(rule)\": \(found.count) found\n  " + found.joined(separator: "\n  "), file: file, line: line)
        }
    }
}

enum GalleryPixels {
    private nonisolated(unsafe) static var converted: [UInt32: NSColor] = [:]

    static func srgb(_ rep: NSBitmapImageRep, x: Int, y: Int) -> NSColor? {
        guard rep.bitsPerPixel == 32, !rep.isPlanar, rep.samplesPerPixel == 4, rep.bitsPerSample == 8,
              (0 ..< rep.pixelsWide).contains(x), (0 ..< rep.pixelsHigh).contains(y),
              let data = rep.bitmapData else { return rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) }
        let at = data + y * rep.bytesPerRow + x * 4
        let key = UInt32(at[0]) << 24 | UInt32(at[1]) << 16 | UInt32(at[2]) << 8 | UInt32(at[3])
        if let known = converted[key] {
            return known
        }
        guard let made = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return nil }
        converted[key] = made
        return made
    }
}

/// Regions draw with keys: false: only one window on the Mac holds key, and waiting for it stalls up to 3 s.
struct GalleryRegion {
    let rep: NSBitmapImageRep
    let name: String
    let scale: CGFloat
    let left: Int
    let top: Int
    let width: Int
    let height: Int

    static func render(_ view: NSView, covering rects: [NSRect], margin: CGFloat = 2, keys: Bool = false,
                       name: String) -> GalleryRegion
    {
        let scale = GalleryRender.scale
        let size = view.bounds.size
        var box = rects.first ?? NSRect(x: 0, y: 0, width: 1, height: 1)
        for rect in rects.dropFirst() {
            box = box.union(rect)
        }
        box = box.insetBy(dx: -margin, dy: -margin).intersection(NSRect(origin: .zero, size: size))
        if abs(size.width * scale - (size.width * scale).rounded()) > 1e-6
            || abs(size.height * scale - (size.height * scale).rounded()) > 1e-6
        {
            let whole = GalleryRender.bitmap(of: view, keys: keys)
            return GalleryRegion(rep: whole, name: name, scale: CGFloat(whole.pixelsWide) / size.width, left: 0, top: 0,
                                 width: whole.pixelsWide, height: whole.pixelsHigh)
        }
        let minX = box.minX.rounded(.down), minY = box.minY.rounded(.down)
        let maxX = box.maxX.rounded(.up), maxY = box.maxY.rounded(.up)
        let region = NSRect(x: minX, y: view.isFlipped ? minY : size.height - maxY, width: max(1, maxX - minX),
                            height: max(1, maxY - minY))
        return GalleryRegion(rep: GalleryRender.bitmap(of: view, region: region, scale: scale, keys: keys), name: name, scale: scale,
                             left: Int(minX * scale), top: Int(minY * scale),
                             width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()))
    }

    func srgb(x: Int, y: Int, file: StaticString = #filePath, line: UInt = #line) -> NSColor? {
        guard (0 ..< width).contains(x), (0 ..< height).contains(y) else { return nil }
        let column = x - left, row = y - top
        guard (0 ..< rep.pixelsWide).contains(column), (0 ..< rep.pixelsHigh).contains(row) else {
            XCTFail("\(name): pixel (\(x), \(y)) was read outside the region drawn for the rule", file: file, line: line)
            return nil
        }
        return GalleryPixels.srgb(rep, x: column, y: row)
    }
}
