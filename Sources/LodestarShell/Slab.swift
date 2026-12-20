import AppKit
import LodestarCore

package enum Slab {
    static let side = Ceramic.Side.row

    static func isNight(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func inside(_ host: NSAppearance) -> NSAppearance {
        NSAppearance(named: isNight(host) ? .aqua : .darkAqua) ?? host
    }

    static func encloses(_ view: NSView) -> Bool {
        var up = view.superview
        while let ancestor = up {
            if let surface = ancestor as? SlabSurface, surface.isSlab {
                return true
            }
            if ancestor.subviews.contains(where: { $0 is LandingStep }) {
                return true
            }
            up = ancestor.superview
        }
        return false
    }

    static func settleKeys(in view: NSView) {
        for child in view.subviews {
            if let key = child as? Key {
                key.settleOnSlab()
            } else {
                settleKeys(in: child)
            }
        }
    }

    final class Flip {
        private weak var view: NSView?
        private var observation: NSKeyValueObservation?
        private weak var watching: NSView?
        var active: Bool {
            didSet {
                if active != oldValue {
                    settle()
                }
            }
        }

        init(_ view: NSView, active: Bool = false) {
            self.view = view
            self.active = active
            if active {
                settle()
            }
        }

        func settle() {
            guard let view else { return }
            let host = view.superview
            if watching !== host || (observation == nil) == active {
                observation = nil
                watching = host
                if active {
                    observation = host.map {
                        $0.observe(\.effectiveAppearance, options: []) { [weak self] _, _ in self?.settle() }
                    } ?? NSApplication.shared.observe(\.effectiveAppearance, options: []) { [weak self] _, _ in
                        self?.settle()
                    }
                }
            }
            let wanted: NSAppearance? = active
                ? Slab.inside(host?.effectiveAppearance ?? view.window?.effectiveAppearance
                    ?? NSApplication.shared.effectiveAppearance)
                : nil
            if view.appearance?.name != wanted?.name {
                view.appearance = wanted
            }
        }
    }
}

extension NSView {
    func remeasureWords(padding: CGFloat) {
        let fields = subviews.compactMap { $0 as? NSTextField }
            .filter { $0.translatesAutoresizingMaskIntoConstraints && $0.maximumNumberOfLines <= 1
                && !($0.cell?.wraps ?? false) && !$0.stringValue.isEmpty
            }
        func natural(_ field: NSTextField) -> CGFloat? {
            guard let style = field.typeStyle else { return nil }
            let cell = NSTextFieldCell(textCell: "")
            cell.attributedStringValue = NSAttributedString(
                string: field.stringValue,
                attributes: BarTheme.attributes(style.role, tabular: style.tabular, in: field.effectiveAppearance),
            )
            return ceil(cell.cellSize.width)
        }
        var rightEdge: [NSTextField: CGFloat] = [:]
        for field in fields where field.frame.maxX >= bounds.width - padding - 1 {
            guard let width = natural(field), width > field.frame.width else { continue }
            field.frame = NSRect(x: field.frame.maxX - width, y: field.frame.minY, width: width, height: field.frame.height)
            rightEdge[field] = field.frame.minX
        }
        for field in fields where rightEdge[field] == nil {
            guard let width = natural(field), width > field.frame.width else { continue }
            var limit = bounds.width - padding - field.frame.minX
            for (other, minX) in rightEdge where other.frame.intersects(field.frame.insetBy(dx: -bounds.width, dy: 0)) {
                limit = min(limit, minX - Grid.close - field.frame.minX)
            }
            field.frame.size.width = max(field.frame.width, min(width, limit))
        }
    }
}

package protocol SlabSurface: AnyObject {
    var isSlab: Bool { get }
}

extension BarTheme {
    static let slabFill = NSColor(name: "LodestarSlab") { appearance in
        steps(for: Slab.inside(appearance)).slab.color
    }

    static let slabInk = dynamicInside { $0.ink.color }
    static let slabQuiet = dynamicInside { $0.quietInk.color }

    private static func dynamicInside(_ pick: @escaping (Palette.Steps) -> NSColor) -> NSColor {
        NSColor(name: nil) { appearance in pick(steps(for: Slab.inside(appearance))) }
    }

    static let slabSideFill = NSColor(name: "LodestarSlabSide") { appearance in
        steps(for: Slab.inside(appearance)).slabSide.color
    }
}

package class SlabRow: NSView, CeramicDepth, SlabSurface {
    static let side = Slab.side
    private let standing = Standing(rest: Slab.side)
    private lazy var flip = Slab.Flip(self)
    private(set) var chosen = false
    private var ready = false
    private(set) var pressed = false
    var flipsLook = true {
        didSet { flip.active = flipsLook && chosen }
    }

    package var isSlab: Bool {
        chosen
    }

    var reservesTop = false {
        didSet {
            if reservesTop != oldValue {
                refit()
            }
        }
    }

    package var radius = BarTheme.paneRowRadius {
        didSet {
            if radius != oldValue {
                needsLayout = true
            }
        }
    }

    private var standingInstalled = false

    package func setupSlab() {
        wantsLayer = true
        layer?.cornerRadius = BarTheme.paneRowRadius
        layer?.masksToBounds = false
        choose(false)
    }

    package var depth: Ceramic.Depth {
        chosen ? .standsUp(side: standing.side) : .flat
    }

    package var drawnSide: CGFloat {
        chosen ? standing.visibleSide : 0
    }

    package var face: CGRect {
        standing.faceFrame.offsetBy(dx: 0, dy: standing.lift)
    }

    var reservedTop: CGFloat {
        reservesTop ? Slab.side : 0
    }

    var faceColor: CGColor? {
        standing.faceColor
    }

    var sideColor: CGColor? {
        standing.sideColor
    }

    var rimColor: CGColor? {
        standing.rimColor
    }

    var edgeColor: CGColor? {
        standing.edgeColor
    }

    package func choose(_ on: Bool) {
        if on == chosen, ready {
            return
        }
        ready = true
        chosen = on
        if on, !standingInstalled, let layer {
            standingInstalled = true
            standing.install(in: layer)
        }
        if !on {
            pressed = false; standing.pressed = false
        }
        flip.active = flipsLook && on
        Slab.settleKeys(in: self)
        paintSlab()
        refit()
    }

    func press(_ down: Bool) {
        guard chosen, down != pressed else { return }
        pressed = down
        standing.pressed = down
        refit()
    }

    override package func mouseDown(with event: NSEvent) {
        if chosen {
            press(true)
        } else {
            super.mouseDown(with: event)
        }
    }

    override package func mouseUp(with event: NSEvent) {
        if pressed {
            press(false)
        } else {
            super.mouseUp(with: event)
        }
    }

    override package func layout() {
        super.layout()
        refit()
    }

    private func refit() {
        let lift = standing.lift
        layer?.sublayerTransform = CATransform3DMakeTranslation(0, lift, 0)
        let corner = BarTheme.radius(radius, height: bounds.height)
        Corners.round(layer, radius: corner)
        var shape = bounds
        if reservesTop {
            shape.size.height = max(0, shape.height - Slab.side)
        }
        standing.fit(shape.offsetBy(dx: 0, dy: -lift), radius: corner)
    }

    override package func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        flip.settle()
        paintSlab()
        if chosen {
            remeasureWords(padding: Grid.part)
        }
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        flip.settle()
        paintSlab()
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paintSlab()
        if chosen {
            remeasureWords(padding: Grid.part)
        }
    }

    private func paintSlab() {
        standing.hidden = !chosen
        standing.paint(in: self, face: BarTheme.slabFill, side: BarTheme.slabSideFill, rim: BarTheme.rimFill,
                       edge: BarTheme.hairline)
    }
}
