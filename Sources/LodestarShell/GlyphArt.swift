import AppKit
import LodestarCore

enum GlyphArt {
    private struct CacheKey: Hashable {
        let glyph: Glyph
        let roundedSide: Int
        let dark: Bool
    }

    private static var pathCache: [CacheKey: (engraving: Engraving, paths: [CGPath])] = [:]
    private static let pathLock = NSLock()

    private static func cached(_ glyph: Glyph, side: CGFloat, dark: Bool) -> (engraving: Engraving, paths: [CGPath]) {
        let key = CacheKey(glyph: glyph, roundedSide: Int(side.rounded()), dark: dark)
        pathLock.lock()
        if let hit = pathCache[key] {
            pathLock.unlock()
            return hit
        }
        pathLock.unlock()
        let engraving = glyph.engraving(side: side, night: dark)
        let paths = engraving.layers.map(\.path)
        let entry = (engraving: engraving, paths: paths)
        pathLock.lock()
        pathCache[key] = entry
        pathLock.unlock()
        return entry
    }

    static func draw(_ glyph: Glyph, in rect: NSRect, tint: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let appearance = NSAppearance.currentDrawing()
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let steps = BarTheme.steps(for: appearance)
        let entry = cached(glyph, side: rect.width, dark: dark)
        let engraving = entry.engraving
        let accent = BarTheme.accent
        let side = engraving.hatched ? steps.side.color : steps.side.color.blended(withFraction: dark ? 0.22 : 0.3, of: tint) ?? steps.side.color
        let tintCG = tint.cgColor
        let faceCG = steps.key.color.cgColor
        let sideCG = side.cgColor
        var accentCG: CGColor?
        var accentSideCG: CGColor?
        var accentInkCG: CGColor?
        func colour(_ paint: Engraving.Paint) -> CGColor {
            switch paint {
            case .clear, .ink:
                return tintCG
            case .face:
                return faceCG
            case .side:
                return sideCG
            case .accentFace, .accent:
                if let cached = accentCG { return cached }
                let resolved = accent.cgColor
                accentCG = resolved
                return resolved
            case .accentSide:
                if let cached = accentSideCG { return cached }
                let resolved = (accent.blended(withFraction: 0.3, of: BarTheme.darkest) ?? accent).cgColor
                accentSideCG = resolved
                return resolved
            case .accentInk:
                if let cached = accentInkCG { return cached }
                let resolved = (accent.blended(withFraction: 0.45, of: BarTheme.darkest) ?? accent).cgColor
                accentInkCG = resolved
                return resolved
            }
        }
        context.saveGState()
        let span = 100 + Glyph.margin * 2
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / span, y: rect.height / span)
        context.translateBy(x: Glyph.margin, y: Glyph.margin)
        if engraving.hasClear {
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        for (layer, path) in zip(engraving.layers, entry.paths) {
            if engraving.hasClear {
                context.setBlendMode(layer.paint == .clear ? .destinationOut : .normal)
            }
            context.setFillColor(colour(layer.paint))
            context.addPath(path)
            context.fillPath()
        }
        if engraving.hasClear {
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
