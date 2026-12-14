import AppKit

package final class TileColumn: NSStackView, CeramicDepth, SlabSurface {
    private let standing = Standing(rest: Ceramic.Side.row)
    private let chosen: Bool
    private lazy var flip = Slab.Flip(self, active: chosen)
    package var radius = BarTheme.controlRadius {
        didSet { needsLayout = true }
    }

    package var isSlab: Bool {
        chosen
    }

    package init(chosen: Bool) {
        self.chosen = chosen
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        if let layer {
            standing.install(in: layer)
        }
        paint()
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    package var depth: Ceramic.Depth {
        .standsUp(side: standing.side)
    }

    package var drawnSide: CGFloat {
        standing.visibleSide
    }

    func press(_ down: Bool) {
        guard down != standing.pressed else { return }
        standing.pressed = down
        refit()
    }

    override package func layout() {
        super.layout()
        refit()
    }

    private func refit() {
        let moved = standing.lift - Ceramic.Side.row / 2
        layer?.sublayerTransform = CATransform3DMakeTranslation(0, moved, 0)
        standing.fit(bounds.offsetBy(dx: 0, dy: -moved), radius: radius, flipped: isFlipped)
    }

    override package func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        flip.settle()
        paint()
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        flip.settle()
        paint()
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        standing.paint(in: self, face: chosen ? BarTheme.slabFill : BarTheme.faceFill,
                       side: chosen ? BarTheme.slabSideFill : BarTheme.sideFill, rim: BarTheme.rimFill,
                       edge: chosen ? BarTheme.hairline : BarTheme.faceEdge)
    }
}
