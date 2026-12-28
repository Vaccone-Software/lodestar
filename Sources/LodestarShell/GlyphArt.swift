import AppKit
import LodestarCore

enum GlyphArt {
    private static var pathCache: [Glyph: [CGPath]] = [:]
    private static let pathLock = NSLock()

    private static func paths(_ glyph: Glyph) -> [CGPath] {
        pathLock.lock()
        defer { pathLock.unlock() }
        if let hit = pathCache[glyph] {
            return hit
        }
        let made = glyph.planes.map { plane -> CGPath in
            let path = CGMutablePath()
            path.addLines(between: plane.points)
            path.closeSubpath()
            return path
        }
        pathCache[glyph] = made
        return made
    }

    static func draw(_ glyph: Glyph, in rect: NSRect, tint: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let planes = glyph.planes
        let tintCG = tint.cgColor
        let accentCG = BarTheme.accent.cgColor
        let hasCut = planes.contains(where: \.cut)
        context.saveGState()
        let span = 100 + Glyph.margin * 2
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / span, y: rect.height / span)
        context.translateBy(x: Glyph.margin, y: Glyph.margin)
        if hasCut {
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        for (plane, path) in zip(planes, paths(glyph)) {
            if hasCut {
                context.setBlendMode(plane.cut ? .destinationOut : .normal)
            }
            context.setFillColor(plane.accent ? accentCG : tintCG)
            context.addPath(path)
            context.fillPath()
        }
        if hasCut {
            context.setBlendMode(.normal)
            context.endTransparencyLayer()
        }
        context.restoreGState()
    }
}

package extension NSImage {
    static func glyph(_ glyph: Glyph, size: CGFloat, description: String? = nil,
                      tint: @escaping () -> NSColor = { BarTheme.ink }) -> NSImage
    {
        let side = (size * 1.2).rounded()
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            GlyphArt.draw(glyph, in: rect, tint: tint())
            return true
        }
        image.cacheMode = .never
        image.accessibilityDescription = description
        return image
    }
}

package final class GlyphView: NSImageView {
    package var glyph: Glyph {
        didSet { refresh() }
    }

    let size: CGFloat
    let label: String?

    package init(_ glyph: Glyph, size: CGFloat = BarTheme.glyph, description: String? = nil) {
        self.glyph = glyph
        self.size = size
        label = description
        super.init(frame: .zero)
        refresh()
    }

    @available(*, unavailable)
    package required init?(coder _: NSCoder) {
        fatalError("GlyphView is made in code")
    }

    override package var contentTintColor: NSColor? {
        didSet { refresh() }
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private func refresh() {
        image = NSImage.glyph(glyph, size: size, description: label) { [weak self] in
            self?.contentTintColor ?? BarTheme.ink
        }
    }
}
