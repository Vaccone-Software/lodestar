import AppKit
import LodestarCore

package extension Ceramic {
    enum Side {
        package static let control: CGFloat = 3
        package static let row: CGFloat = 4
        static let large: CGFloat = 5
        static let pressed: CGFloat = 1
    }

    enum Edge {
        static let rim: CGFloat = 1.5
        package static let line: CGFloat = 0.5
    }

    /// Core Animation's shadow radius is half the blur.
    internal enum Shadow {
        static let blur: CGFloat = 24
        static let drop: CGFloat = 8
        static var radius: CGFloat {
            blur / 2
        }

        static let dayShare: CGFloat = 0.14
        static let nightShare: CGFloat = 0.40
        static func share(night: Bool) -> CGFloat {
            night ? nightShare : dayShare
        }

        static var reach: CGFloat {
            blur + drop
        }
    }

    enum Depth: Equatable {
        case standsUp(side: CGFloat)
        case sinks
        case flat
        case outlined(side: CGFloat)
    }
}

package protocol CeramicDepth: AnyObject {
    var depth: Ceramic.Depth { get }
    var drawnSide: CGFloat { get }
}

extension BarTheme {
    static func dynamic(_ pick: @escaping (Palette.Steps) -> NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            var color = NSColor.clear
            appearance.performAsCurrentDrawingAppearance { color = pick(steps(for: appearance)) }
            return color
        }
    }

    static func isNight(_ look: Palette.Steps) -> Bool {
        look.isDark
    }

    package static let paneFill = dynamic { $0.pane.color }
    static let faceFill = dynamic { $0.key.color }
    package static let sideFill = dynamic { $0.side.color }
    static let wellFill = dynamic { $0.well.color }
    static let wellEdge = dynamic { $0.ink.color.withAlphaComponent($0.wellEdgeAlpha) }
    static let wellEdgeFocused = dynamic { $0.ink.color.withAlphaComponent($0.wellFocusedEdgeAlpha) }
    static let caretFill = NSColor(name: nil) { appearance in
        let look = steps(for: appearance)
        var accent: NSColor?
        appearance.performAsCurrentDrawingAppearance { accent = BarTheme.accent.usingColorSpace(.sRGB) }
        guard let accent else { return look.ink.color }
        let ratio = Readability.contrast(
            Readability.luminance(red: accent.redComponent, green: accent.greenComponent, blue: accent.blueComponent),
            look.well.luminance,
        )
        return ratio >= Readability.markFloor ? accent : look.ink.color
    }

    package static let rimFill = dynamic { look in
        isNight(look) ? look.ink.color.withAlphaComponent(Ceramic.nightRimShare) : look.key.color
    }

    package static let shadowInk = dynamic { look in isNight(look) ? look.ground.color : look.quietInk.color }
    package static let faceEdge = dynamic { look in
        isNight(look) ? NSColor.clear : look.ink.color.withAlphaComponent(look.hairlineAlpha)
    }

    static var litSideFill: NSColor {
        dynamic { _ in accent.blended(withFraction: 0.44, of: darkest) ?? accent }
    }

    static var litRimFill: NSColor {
        dynamic { _ in accent.blended(withFraction: 0.4, of: lightest) ?? accent }
    }

    package static func face(lit: Bool, state: Keycaps.CapState) -> NSColor {
        dynamic { look in
            let resting = lit ? accent : look.key.color
            guard state != .resting else { return resting }
            let night = isNight(look)
            let toward: NSColor = night || lit ? (lit ? lightest : look.ink.color) : look.side.color
            let share: CGFloat = state == .pressed ? 0.06 : (night || lit ? 0.12 : 0.05)
            return resting.blended(withFraction: share, of: toward) ?? resting
        }
    }
}

extension Ceramic {
    static let nightRimShare: CGFloat = 0.10
}

package final class CeramicPane: NSView, CeramicDepth {
    package enum Fill { case pane, slab }

    var fill: Fill {
        didSet {
            if fill != oldValue {
                needsDisplay = true
            }
        }
    }

    let cornerRadius: CGFloat
    let rest: CGFloat
    package var pressed = false {
        didSet {
            if pressed != oldValue {
                needsDisplay = true; edge?.needsDisplay = true
            }
        }
    }

    package var side: CGFloat {
        pressed && rest > 0 ? Ceramic.Side.pressed : rest
    }

    private(set) weak var edge: PaneEdge?

    init(cornerRadius: CGFloat, fill: Fill = .pane, side: CGFloat = 0) {
        self.cornerRadius = cornerRadius
        self.fill = fill
        rest = side
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder _: NSCoder) {
        nil
    }

    package var depth: Ceramic.Depth {
        side > 0 ? .standsUp(side: side) : .flat
    }

    package var drawnSide: CGFloat {
        side
    }

    package var face: NSRect {
        NSRect(x: 0, y: side, width: bounds.width, height: max(0, bounds.height - rest))
    }

    var faceRadius: CGFloat {
        BarTheme.radius(cornerRadius, height: face.height)
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override package func draw(_: NSRect) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        if rest > 0 {
            (fill == .slab ? BarTheme.slabSideFill : BarTheme.sideFill).setFill()
            let band = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - rest))
            let radius = BarTheme.radius(cornerRadius, height: band.height)
            NSBezierPath(roundedRect: band, xRadius: radius, yRadius: radius).fill()
        }
        (fill == .slab ? BarTheme.slabFill : BarTheme.paneFill).setFill()
        NSBezierPath(roundedRect: face, xRadius: faceRadius, yRadius: faceRadius).fill()
    }

    fileprivate func attach(_ edge: PaneEdge) {
        self.edge = edge
    }
}

package final class PaneEdge: NSView {
    private weak var pane: CeramicPane?
    package var litShape: CGPath? {
        didSet {
            if litShape != oldValue {
                needsDisplay = true
            }
        }
    }

    init(pane: CeramicPane) {
        self.pane = pane
        super.init(frame: .zero)
        wantsLayer = true
        layer?.zPosition = Ceramic.overContent
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override package func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    var rimPath: CGPath? {
        guard let pane else { return nil }
        return Ceramic.rimPath(in: pane.face, radius: pane.faceRadius)
    }

    override package func draw(_: NSRect) {
        guard let pane, bounds.width > 0, bounds.height > 0 else { return }
        let rim = NSBezierPath(cgPath: Ceramic.rimPath(in: pane.face, radius: pane.faceRadius))
        if let lit = litShape {
            NSGraphicsContext.saveGraphicsState()
            let outside = NSBezierPath(rect: bounds.insetBy(dx: -Ceramic.Shadow.reach, dy: -Ceramic.Shadow.reach))
            outside.append(NSBezierPath(cgPath: lit))
            outside.windingRule = .evenOdd
            outside.addClip()
            BarTheme.rimFill.setFill()
            rim.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(cgPath: lit).addClip()
            BarTheme.litRimFill.setFill()
            rim.fill()
            NSGraphicsContext.restoreGraphicsState()
        } else {
            BarTheme.rimFill.setFill()
            rim.fill()
        }
        let line = Ceramic.Edge.line
        let radius = max(0, pane.faceRadius - line / 2)
        let edge = NSBezierPath(roundedRect: pane.face.insetBy(dx: line / 2, dy: line / 2),
                                xRadius: radius, yRadius: radius)
        edge.lineWidth = line
        BarTheme.hairline.setStroke()
        edge.stroke()
    }

    var rimColor: CGColor {
        Ceramic.resolved(BarTheme.rimFill, in: self)
    }

    var edgeColor: CGColor {
        Ceramic.resolved(BarTheme.hairline, in: self)
    }

    var edgeWidth: CGFloat {
        Ceramic.Edge.line
    }
}

private extension CeramicPane {
    func makeEdge() -> PaneEdge {
        let edge = PaneEdge(pane: self)
        attach(edge)
        return edge
    }
}

extension Ceramic {
    static let overContent: CGFloat = 100

    private struct RimKey: Hashable {
        let originX: UInt
        let originY: UInt
        let spanW: UInt
        let spanH: UInt
        let corner: UInt
        let flipped: Bool

        init(rect: CGRect, radius: CGFloat, flipped: Bool) {
            originX = rect.origin.x.bitPattern
            originY = rect.origin.y.bitPattern
            spanW = rect.size.width.bitPattern
            spanH = rect.size.height.bitPattern
            corner = radius.bitPattern
            self.flipped = flipped
        }
    }

    @MainActor
    private static var rimCache: [RimKey: CGPath] = [:]

    static func rimPath(in rect: CGRect, radius: CGFloat, flipped: Bool = false) -> CGPath {
        if Thread.isMainThread {
            let key = RimKey(rect: rect, radius: radius, flipped: flipped)
            if let cached = MainActor.assumeIsolated({ rimCache[key] }) {
                return cached
            }
            let shape = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            var down = CGAffineTransform(translationX: 0, y: flipped ? Edge.rim : -Edge.rim)
            let moved = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: &down)
            let path = shape.subtracting(moved)
            MainActor.assumeIsolated {
                if rimCache.count >= 256 {
                    rimCache.removeAll(keepingCapacity: true)
                }
                rimCache[key] = path
            }
            return path
        }
        let shape = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        var down = CGAffineTransform(translationX: 0, y: flipped ? Edge.rim : -Edge.rim)
        let moved = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: &down)
        return shape.subtracting(moved)
    }

    @discardableResult
    package static func installPane(in root: NSView, cornerRadius: CGFloat, fill: CeramicPane.Fill = .pane,
                                    side: CGFloat = 0) -> CeramicPane
    {
        let pane = CeramicPane(cornerRadius: cornerRadius, fill: fill, side: side)
        root.addSubview(pane, positioned: .below, relativeTo: nil)
        let edge = pane.makeEdge()
        root.addSubview(edge)
        for view in [pane, edge] {
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: root.topAnchor),
                view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
        }
        return pane
    }

    static func frontEdges(in view: NSView) {
        for sub in view.subviews {
            frontEdges(in: sub)
        }
        for sub in view.subviews where sub is PaneEdge {
            view.addSubview(sub, positioned: .above, relativeTo: nil)
        }
    }
}

extension BarTheme {
    static func drawWell(in bounds: NSRect, cornerRadius: CGFloat, focused: Bool) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let radius = BarTheme.radius(cornerRadius, height: bounds.height)
        BarTheme.wellFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let line = Ceramic.Edge.line
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: line / 2, dy: line / 2),
                                xRadius: max(0, radius - line / 2), yRadius: max(0, radius - line / 2))
        edge.lineWidth = line
        (focused ? BarTheme.wellEdgeFocused : BarTheme.wellEdge).setStroke()
        edge.stroke()
    }
}

package class WellView: NSView, CeramicDepth {
    let cornerRadius: CGFloat
    private weak var client: NSView?
    private var watch: FocusWatch?
    package var caretIsHere = false {
        didSet { needsDisplay = true }
    }

    package init(cornerRadius: CGFloat = BarTheme.controlRadius) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    package var depth: Ceramic.Depth {
        .sinks
    }

    package var drawnSide: CGFloat {
        0
    }

    package func hold(_ client: NSView) {
        self.client = client
        watch = FocusWatch(client) { [weak self] in self?.needsDisplay = true }
        needsDisplay = true
    }

    var holdsField: Bool {
        client != nil || caretIsHere
    }

    var isFocused: Bool {
        caretIsHere || client.map(WellText.holds) ?? false
    }

    override package func draw(_: NSRect) {
        BarTheme.drawWell(in: bounds, cornerRadius: cornerRadius, focused: isFocused)
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

package final class CaretMark: NSView {
    var shows: () -> Bool = { true }

    package init(height: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: BarTheme.caretWidth, height: height))
        setAccessibilityElement(false)
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    override package func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override package func draw(_: NSRect) {
        guard shows() else { return }
        let radius = BarTheme.hairlineRadius(width: bounds.width)
        BarTheme.caretFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class FocusWatch {
    private var token: NSObjectProtocol?

    init(_ client: NSView, changed: @escaping () -> Void) {
        token = NotificationCenter.default.addObserver(forName: WellText.focusDidChange, object: client,
                                                       queue: nil) { _ in changed() }
    }

    deinit {
        if let token {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

package final class WellText: NSTextView {
    static let focusDidChange = Notification.Name("LodestarWellFocusDidChange")

    private(set) lazy var caret: CaretMark = {
        let mark = CaretMark(height: BarTheme.bodyCaretHeight)
        mark.shows = { [unowned self] in holdsCaret }
        addSubview(mark)
        return mark
    }()

    private var keyWatch: [NSObjectProtocol] = []
    private weak var client: NSView?

    static func fieldEditor(in window: NSWindow?) -> WellText {
        if let window, let made = objc_getAssociatedObject(window, &editorKey) as? WellText {
            return made
        }
        let made = WellText(frame: .zero)
        made.isFieldEditor = true
        if let window {
            objc_setAssociatedObject(window, &editorKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        return made
    }

    static func holds(_ client: NSView) -> Bool {
        if let text = client as? WellText {
            return text.holdsCaret
        }
        return ((client as? NSControl)?.currentEditor() as? WellText)?.holdsCaret ?? false
    }

    var holdsCaret: Bool {
        guard let window, window.firstResponder === self else { return false }
        return window.isKeyWindow || !window.isVisible
    }

    private func dress() {
        insertionPointColor = .clear
        selectedTextAttributes = [.backgroundColor: BarTheme.wash]
    }

    override package func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        client = isFieldEditor ? delegate as? NSView : self
        dress()
        announce()
        return true
    }

    override package func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        announce()
        return true
    }

    private func announce() {
        placeCaret()
        caret.needsDisplay = true
        NotificationCenter.default.post(name: Self.focusDidChange, object: client)
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        dress()
        keyWatch.forEach(NotificationCenter.default.removeObserver)
        keyWatch = []
        guard let window else { return }
        keyWatch = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: window, queue: nil) { [weak self] _ in
                self?.announce()
            }
        }
        placeCaret()
    }

    override package func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        placeCaret()
    }

    override package func didChangeText() {
        super.didChangeText()
        placeCaret()
    }

    override package func layout() {
        super.layout()
        placeCaret()
    }

    private var insertionRect: NSRect? {
        let at = selectedRange().location
        if let layout = textLayoutManager, let content = layout.textContentManager,
           let location = content.location(content.documentRange.location, offsetBy: at)
        {
            var found: NSRect?
            layout.enumerateTextSegments(in: NSTextRange(location: location), type: .standard,
                                         options: [.rangeNotRequired])
            { _, frame, _, _ in
                found = frame
                return false
            }
            if let found {
                return found.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            }
        }
        guard let window else { return nil }
        let onScreen = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
        guard onScreen.height > 0 else { return nil }
        return convert(window.convertFromScreen(onScreen), from: nil)
    }

    private func placeCaret() {
        guard let window, selectedRange().length == 0, let rect = insertionRect else { caret.isHidden = true; return }
        let height = BarTheme.caretHeight(forPointSize: font?.pointSize ?? BarTheme.Scale.body)
        let scale = window.backingScaleFactor
        let origin = NSPoint(x: (rect.minX * scale).rounded() / scale,
                             y: ((rect.midY - height / 2) * scale).rounded() / scale)
        caret.frame = NSRect(origin: origin, size: NSSize(width: BarTheme.caretWidth, height: height))
        caret.isHidden = false
        if subviews.last !== caret {
            addSubview(caret, positioned: .above, relativeTo: nil)
        }
        caret.needsDisplay = true
    }
}

private var editorKey = 0

/// The well is its own view: a scroll view's clip view paints over any layer the scroll view is given.
package final class NoteWell: WellView {
    package let text = WellText(frame: .zero)
    private let scroll = NSScrollView()

    package init(height: CGFloat) {
        super.init(cornerRadius: BarTheme.controlRadius)
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: BarTheme.wordPadding - Grid.hair,
                                         height: BarTheme.wordPadding - Grid.hair)
        text.textContainer?.lineFragmentPadding = 0
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.focusRingType = .none
        scroll.focusRingType = .none
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: Grid.hair),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Grid.hair),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Grid.hair),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Grid.hair),
        ])
        hold(text)
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    override package func layout() {
        super.layout()
        scroll.layoutSubtreeIfNeeded()
        let shown = scroll.contentSize
        guard shown.width > 0, shown.height > 0 else { return }
        var used: CGFloat = 0
        if let layout = text.textLayoutManager {
            layout.ensureLayout(for: layout.documentRange)
            used = layout.usageBoundsForTextContainer.height
        }
        text.minSize = NSSize(width: 0, height: shown.height)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let frame = NSRect(x: 0, y: 0, width: shown.width,
                           height: max(shown.height, ceil(used + text.textContainerInset.height * 2)))
        if text.frame != frame {
            text.frame = frame
        }
        let clip = scroll.contentView
        if clip.bounds.origin.y < 0 {
            clip.scroll(to: .zero)
            scroll.reflectScrolledClipView(clip)
        }
    }
}

class InputCell: NSTextFieldCell {
    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        WellText.fieldEditor(in: controlView.window)
    }
}

package class InputField: NSTextField {
    override package class var cellClass: AnyClass? {
        get { InputCell.self }
        set {}
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
    }

    required init?(coder _: NSCoder) {
        nil
    }
}

package final class Standing {
    let rest: CGFloat
    private let sideLayer = CALayer()
    private let sideBand = CAShapeLayer()
    private let faceLayer = CALayer()
    private let rim = CAShapeLayer()
    private let edge = CAShapeLayer()
    private var bounds = CGRect.zero
    private var radius: CGFloat = 0
    private var flipped = false

    var hidden = false {
        didSet {
            for layer in [sideLayer, sideBand, faceLayer, rim, edge] {
                layer.isHidden = hidden
            }
            if !hidden {
                layout()
            }
        }
    }

    package var pressed = false {
        didSet {
            if pressed != oldValue {
                layout()
            }
        }
    }

    var edgeWidth = Ceramic.Edge.line {
        didSet {
            if edgeWidth != oldValue {
                layout()
            }
        }
    }

    var outlined = false {
        didSet {
            if outlined != oldValue {
                layout()
            }
        }
    }

    let drawsBody: Bool
    private var faceSource: NSColor?
    private var sideSource: NSColor?

    package init(rest: CGFloat, drawsBody: Bool = false) {
        self.rest = rest
        self.drawsBody = drawsBody
        rim.zPosition = Ceramic.overContent - 1
        edge.zPosition = Ceramic.overContent
        edge.fillColor = nil
        edge.lineWidth = Ceramic.Edge.line
    }

    package func install(in layer: CALayer) {
        if !drawsBody {
            layer.insertSublayer(sideLayer, at: 0)
            layer.insertSublayer(sideBand, at: 1)
            layer.insertSublayer(faceLayer, at: 2)
        }
        layer.addSublayer(rim)
        layer.addSublayer(edge)
    }

    package var side: CGFloat {
        faceRise
    }

    private var faceRise: CGFloat {
        pressed && !outlined ? Ceramic.Side.pressed : rest
    }

    package var lift: CGFloat {
        faceRise - rest / 2
    }

    var faceFrame: CGRect {
        CGRect(x: bounds.minX, y: bounds.minY + faceRise, width: bounds.width, height: max(0, bounds.height - rest))
    }

    package var visibleSide: CGFloat {
        hidden ? 0 : faceFrame.minY - bounds.minY
    }

    package func fit(_ bounds: CGRect, radius: CGFloat, flipped: Bool = false) {
        self.bounds = bounds
        self.radius = radius
        self.flipped = flipped
        layout()
    }

    private struct LayoutKey: Equatable {
        let bounds: CGRect
        let radius: CGFloat
        let flipped: Bool
        let pressed: Bool
        let outlined: Bool
        let edgeWidth: CGFloat
    }

    private var lastLayout: LayoutKey?

    private func layout() {
        guard !hidden else { return }
        let key = LayoutKey(bounds: bounds, radius: radius, flipped: flipped,
                            pressed: pressed, outlined: outlined, edgeWidth: edgeWidth)
        guard key != lastLayout else { return }
        lastLayout = key
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let face = faceFrame
        let faceRadius = BarTheme.radius(radius, height: face.height)
        func place(_ rect: CGRect) -> CGRect {
            flipped ? CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height) : rect
        }
        faceLayer.frame = place(face)
        faceLayer.cornerRadius = faceRadius
        let band = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: max(0, bounds.height - rest))
        sideLayer.frame = place(band)
        sideLayer.cornerRadius = BarTheme.radius(radius, height: band.height)
        sideLayer.isHidden = outlined || hidden
        sideBand.isHidden = !outlined || hidden
        if outlined {
            let bandRadius = BarTheme.radius(radius, height: band.height)
            let whole = place(band).union(faceLayer.frame)
            sideBand.frame = whole
            var origin = CGAffineTransform(translationX: -whole.minX, y: -whole.minY)
            let under = CGPath(roundedRect: place(band), cornerWidth: bandRadius, cornerHeight: bandRadius, transform: &origin)
            let over = CGPath(roundedRect: faceLayer.frame, cornerWidth: faceRadius, cornerHeight: faceRadius, transform: &origin)
            sideBand.path = under.subtracting(over)
        }
        for layer in [rim, edge] {
            layer.frame = faceLayer.frame
        }
        let local = CGRect(origin: .zero, size: face.size)
        let line = edgeWidth
        edge.lineWidth = line
        edge.path = CGPath(roundedRect: local.insetBy(dx: line / 2, dy: line / 2),
                           cornerWidth: max(0, faceRadius - line / 2), cornerHeight: max(0, faceRadius - line / 2),
                           transform: nil)
        rim.path = Ceramic.rimPath(in: local, radius: faceRadius, flipped: flipped)
        CATransaction.commit()
    }

    package func paint(in view: NSView, face: NSColor?, side: NSColor?, rim: NSColor?, edge: NSColor?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        faceSource = face
        sideSource = side
        faceLayer.backgroundColor = face.map { Ceramic.resolved($0, in: view) }
        sideLayer.backgroundColor = side.map { Ceramic.resolved($0, in: view) }
        sideBand.fillColor = side.map { Ceramic.resolved($0, in: view) }
        self.rim.fillColor = rim.map { Ceramic.resolved($0, in: view) }
        self.edge.strokeColor = edge.map { Ceramic.resolved($0, in: view) }
        CATransaction.commit()
    }

    package func drawBody() {
        guard drawsBody, bounds.width > 0 else { return }
        let face = faceFrame
        func place(_ rect: CGRect) -> CGRect {
            flipped ? CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height) : rect
        }
        if !outlined, let sideSource {
            let band = place(CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width,
                                    height: max(0, bounds.height - rest)))
            let r = BarTheme.radius(radius, height: band.height)
            sideSource.setFill()
            NSBezierPath(roundedRect: band, xRadius: r, yRadius: r).fill()
        }
        if let faceSource {
            let r = BarTheme.radius(radius, height: face.height)
            faceSource.setFill()
            NSBezierPath(roundedRect: place(face), xRadius: r, yRadius: r).fill()
        }
    }

    var faceColor: CGColor? {
        faceLayer.backgroundColor
    }

    var sideColor: CGColor? {
        outlined ? sideBand.fillColor : sideLayer.backgroundColor
    }

    var rimColor: CGColor? {
        rim.fillColor
    }

    var edgeColor: CGColor? {
        edge.strokeColor
    }
}

final class PaneShadow {
    let layer = CALayer()

    init() {
        layer.shadowOffset = CGSize(width: 0, height: -Ceramic.Shadow.drop)
        layer.shadowRadius = Ceramic.Shadow.radius
        layer.shadowOpacity = 1
    }

    func cast(outline: CGRect, radius: CGFloat) {
        guard outline.width > 0, outline.height > 0 else { return }
        layer.frame = outline
        layer.cornerRadius = radius
        layer.shadowPath = CGPath(roundedRect: layer.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    package func paint(in view: NSView, under caster: CGColor? = nil) {
        let night = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = caster ?? Ceramic.resolved(BarTheme.paneFill, in: view)
        layer.shadowColor = Ceramic.resolved(BarTheme.shadowInk, in: view)
        layer.shadowOpacity = Float(Ceramic.Shadow.share(night: night))
        CATransaction.commit()
    }
}

package final class WellField: InputField, CeramicDepth {
    override package class var cellClass: AnyClass? {
        get { WellFieldCell.self }
        set {}
    }

    private var watch: FocusWatch?

    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: BarTheme.fieldHeight).isActive = true
        watch = FocusWatch(self) { [weak self] in self?.needsDisplay = true }
    }

    required init?(coder _: NSCoder) {
        nil
    }

    package var depth: Ceramic.Depth {
        .sinks
    }

    package var drawnSide: CGFloat {
        0
    }

    override package func draw(_ dirtyRect: NSRect) {
        BarTheme.drawWell(in: bounds, cornerRadius: BarTheme.controlRadius, focused: WellText.holds(self))
        super.draw(dirtyRect)
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class WellFieldCell: InputCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var inner = rect.insetBy(dx: BarTheme.wordPadding, dy: 0)
        if let font {
            let line = min(rect.height, ceil(font.ascender - font.descender + font.leading))
            inner.origin.y = rect.minY + ((rect.height - line) / 2).rounded()
            inner.size.height = line
        }
        return inner
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        drawingRect(forBounds: rect)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                       delegate: Any?, event: NSEvent?)
    {
        super.edit(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj,
                   delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                         delegate: Any?, start selStart: Int, length selLength: Int)
    {
        super.select(withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj,
                     delegate: delegate, start: selStart, length: selLength)
    }
}
