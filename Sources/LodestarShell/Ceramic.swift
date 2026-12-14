import AppKit
import LodestarCore
import LodestarRecords
import LodestarWindows

package enum Tone {
    package static var systemDark: Bool {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

package extension Ceramic {
    /// NSColor.cgColor resolves in the current appearance, not the view's; a colour with alpha applied is not dynamic.
    static func resolved(_ color: @autoclosure () -> NSColor, in view: NSView? = nil) -> CGColor {
        var resolved = NSColor.clear.cgColor
        (view?.effectiveAppearance ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance {
            resolved = color().cgColor
        }
        return resolved
    }
}

package extension Ceramic {
    static func followSystemAppearance() {
        NSAppearance.current = NSApp.effectiveAppearance
    }
}

package enum TonedPicture {
    package static func make(night: NSImage, day: NSImage?) -> NSImage {
        guard let day else { return night }
        return NSImage(size: night.size, flipped: false) { rect in
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if dark {
                night.draw(in: rect)
                return true
            }
            day.draw(in: rect)
            return true
        }
    }
}

package final class AppearanceRoot: NSView {
    package var onAppearance: (() -> Void)?

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        DispatchQueue.main.async { [weak self] in self?.onAppearance?() }
    }
}

package final class PictureView: NSImageView {}

package final class ToneView: NSView {
    package var fill: (() -> NSColor)? {
        didSet { repaint() }
    }

    var edge: (() -> NSColor)? {
        didSet { repaint() }
    }

    package init(fill: @autoclosure @escaping () -> NSColor? = nil, edge: @autoclosure @escaping () -> NSColor? = nil,
                 edgeWidth: CGFloat = 0, radius: CGFloat = 0)
    {
        self.fill = fill() == nil ? nil : { fill()! }
        self.edge = edge() == nil ? nil : { edge()! }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = edgeWidth
        layer?.cornerRadius = radius
        repaint()
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    /// Only the layer pass runs under the view's own appearance; painting from the change callback alone goes stale.
    override package var wantsUpdateLayer: Bool {
        true
    }

    override package func updateLayer() {
        paint()
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
        needsDisplay = true
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        paint()
    }

    private func repaint() {
        paint()
        needsDisplay = true
    }

    private func paint() {
        layer?.backgroundColor = fill.map { make in Ceramic.resolved(make(), in: self) }
        layer?.borderColor = edge.map { make in Ceramic.resolved(make(), in: self) }
    }
}

enum Accessibility {
    static var increaseContrast: () -> Bool = defaults.increaseContrast
    static var reduceMotion: () -> Bool = defaults.reduceMotion

    private static let defaults: (increaseContrast: () -> Bool, reduceMotion: () -> Bool) = TestRun.active
        ? ({ false }, { false })
        : ({ NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast },
           { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion })

    static func reset() {
        increaseContrast = defaults.increaseContrast
        reduceMotion = defaults.reduceMotion
    }
}

package enum Ceramic {
    package static func makePanel(level: NSWindow.Level, takesKeys: Bool = true) -> NSPanel {
        // Titled: the window server etches a hairline round a key window that is not titled.
        let frame = BarTheme.unplaced
        let style: NSWindow.StyleMask = [.titled, .fullSizeContentView, .nonactivatingPanel]
        let panel: CeramicPanel = takesKeys
            ? CeramicPanel(contentRect: frame, styleMask: style, backing: .buffered, defer: true)
            : ShowingPanel(contentRect: frame, styleMask: style, backing: .buffered, defer: true)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovable = false
        panel.level = level
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        return panel
    }

    static func bottomInset(for frame: NSRect) -> CGFloat {
        func overlap(_ screen: Screens.Screen) -> CGFloat {
            let shared = screen.frame.intersection(frame)
            return shared.isNull || shared.isEmpty ? 0 : shared.width * shared.height
        }
        guard let screen = Screens.all.max(by: { overlap($0) < overlap($1) }) else { return 0 }
        return max(0, screen.visibleFrame.minY - frame.minY)
    }
}

final class ShowingPanel: CeramicPanel {
    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }
}

package class CeramicPanel: NSPanel {
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask,
                  backing: NSWindow.BackingStoreType, defer flag: Bool)
    {
        super.init(contentRect: contentRect, styleMask: style, backing: backing, defer: flag)
        MainActor.assumeIsolated { TestKeys.watch() }
    }

    override package var isKeyWindow: Bool {
        guard TestRun.active else { return super.isKeyWindow }
        return MainActor.assumeIsolated { TestKeys.holder === self }
    }

    override package func makeKey() {
        guard TestRun.active else { return super.makeKey() }
        MainActor.assumeIsolated { TestKeys.give(self) }
    }

    override package func makeKeyAndOrderFront(_ sender: Any?) {
        guard TestRun.active else { return super.makeKeyAndOrderFront(sender) }
        orderFront(sender)
        MainActor.assumeIsolated { TestKeys.give(self) }
    }

    override package func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        guard TestRun.active else { return }
        MainActor.assumeIsolated { TestKeys.release(self) }
    }

    override package func close() {
        super.close()
        guard TestRun.active else { return }
        MainActor.assumeIsolated { TestKeys.release(self) }
    }

    /// AppKit slides a titled window below the menu bar and keeps the height; these panels place themselves.
    override package func constrainFrameRect(_ frameRect: NSRect, to _: NSScreen?) -> NSRect {
        frameRect
    }
}

package enum BarTheme {
    package static let footerHeight: CGFloat = Grid.section

    enum Scale {
        static let meta: CGFloat = 13
        static let body: CGFloat = 16
        static let title: CGFloat = 18
        static let input: CGFloat = 23
    }

    package static func placeholder(_ text: String, role: Role) -> NSAttributedString {
        NSAttributedString(string: text, attributes: attributes(role, color: secondaryColor))
    }

    package static let inputGlyph: CGFloat = 19
    package static let glyph: CGFloat = Scale.meta
    package static let glyphBand: CGFloat = 15
    package static let settingsMarkSize: CGFloat = 132
    static let dotDiameter: CGFloat = 7
    static let dotRadius: CGFloat = dotDiameter / 2
    static let glyphRow: CGFloat = 16
    package static let breathGlyph: Glyph = .breath
    static func steps(for appearance: NSAppearance) -> Palette.Steps {
        EyeComfortState.shared.steps(dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }

    package static let ink = NSColor(name: "LodestarInk") { appearance in
        steps(for: appearance).ink.color
    }

    static let washShare: CGFloat = 0.3
    package static var wash: NSColor {
        inkAt(washShare)
    }

    package static func inkAt(_ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in steps(for: appearance).ink.color.withAlphaComponent(alpha) }
    }

    package static let secondaryColor = NSColor(name: "LodestarSecondary") { appearance in
        let look = steps(for: appearance)
        return (Accessibility.increaseContrast() ? look.ink : look.quietInk).color
    }

    static func label(_ text: String, role: Role = .meta, tabular: Bool = false, color: NSColor = ink,
                      truncates: Bool = false) -> NSTextField
    {
        let field = NSTextField(labelWithString: text)
        field.setRole(role, tabular: tabular)
        field.textColor = color
        if truncates {
            field.lineBreakMode = .byTruncatingTail
        }
        return field
    }

    static var palette: Palette.Steps {
        EyeComfortState.shared.steps(dark: Tone.systemDark)
    }

    static func dynamicGround(alpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in steps(for: appearance).pane.color.withAlphaComponent(alpha) }
    }

    package static var ground: NSColor {
        palette.pane.color
    }

    package static var sheet: NSColor {
        palette.key.color
    }

    static var keyFill: NSColor {
        palette.key.color
    }

    static var markFill: NSColor {
        palette.key.color
    }

    static var markLetter: NSColor {
        palette.ink.color
    }

    static var keyLetter: NSColor {
        palette.ink.color
    }

    static var well: NSColor {
        wellFill
    }

    package static var hairline: NSColor {
        NSColor(name: nil) { appearance in
            let look = steps(for: appearance)
            return look.ink.color.withAlphaComponent(look.hairlineAlpha)
        }
    }

    private static var clayInForce: Palette.Steps {
        EyeComfortState.shared.steps(dark: false)
    }

    static let knobOff = dynamic { $0.quietInk.color }
    static let knobOn = dynamic { $0.isDark ? $0.ink.color : $0.key.color }

    static var knobRim: NSColor {
        dynamic { _ in
            guard let tint = accent.usingColorSpace(.sRGB) else { return darkest }
            return Readability.RGB(red: tint.redComponent, green: tint.greenComponent, blue: tint.blueComponent)
                .scaled(luminanceBy: knobRimLuminance).color
        }
    }

    static let knobRimLuminance = 0.42
    static let firmEdge = dynamic { firmEdge($0).color }
    static let edgeFloor = 3.0
    static let edgeWidth: CGFloat = 1

    static func firmEdge(_ look: Palette.Steps) -> Readability.RGB {
        let around = [look.ground, look.pane, look.key]
        func clears(_ edge: Readability.RGB) -> Bool {
            around.allSatisfy { Readability.contrast(edge.luminance, $0.luminance) >= edgeFloor }
        }
        func toward(_ share: Double) -> Readability.RGB {
            let a = look.key, b = look.quietInk
            return Readability.RGB(red: a.red + (b.red - a.red) * share, green: a.green + (b.green - a.green) * share,
                                   blue: a.blue + (b.blue - a.blue) * share)
        }
        var share = 0.3
        while share < 1, !clears(toward(share)) {
            share += 0.02
        }
        return toward(min(share, 1))
    }

    package static var lightest: NSColor {
        (palette.isDark ? Palette.clay : palette).key.color
    }

    static var darkest: NSColor {
        Palette.clay.slabSide.color
    }

    static var accentColor: () -> NSColor = { internationalOrange }

    package static var accent: NSColor {
        accentColor()
    }

    package static var onAccent: NSColor {
        NSColor(name: "LodestarOnAccent") { appearance in
            let light = clayInForce
            var fill: NSColor?
            appearance.performAsCurrentDrawingAppearance { fill = accent.usingColorSpace(.sRGB) }
            guard let fill else { return light.ink.color }
            return Palette.letter(on: Readability.RGB(red: fill.redComponent, green: fill.greenComponent,
                                                      blue: fill.blueComponent), face: light.key, ink: light.ink).color
        }
    }

    package static var brandOrange: NSColor {
        (Tone.systemDark ? Palette.night : Palette.clay).orange.color
    }

    static var internationalOrange: NSColor {
        NSColor(name: "LodestarOrange") { appearance in steps(for: appearance).orange.color }
    }

    static func mark(_ color: Readability.RGB) -> Mark.RGB {
        Mark.RGB(red: color.red, green: color.green, blue: color.blue)
    }

    package static var accentMark: Mark.RGB {
        guard let c = accent.usingColorSpace(.sRGB) else { return mark(palette.orange) }
        return Mark.RGB(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
    }

    package static var readableAccent: NSColor {
        let accent = accentColor()
        guard let a = accent.usingColorSpace(.sRGB), let g = ground.usingColorSpace(.sRGB) else { return accent }
        let ratio = Readability.contrast(
            Readability.luminance(red: a.redComponent, green: a.greenComponent, blue: a.blueComponent),
            Readability.luminance(red: g.redComponent, green: g.greenComponent, blue: g.blueComponent),
        )
        return ratio >= Readability.markFloor ? accent : ink
    }
}

package enum Movable {
    package static func enable(_ panel: NSPanel) {
        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        if !(panel.contentView is ShadowHostView) {
            panel.ignoresMouseEvents = false
        }
        panel.acceptsMouseMovedEvents = true
    }

    package static func place(_ panel: NSPanel, size: NSSize, corner: () -> NSPoint) {
        guard panel.isVisible else {
            panel.setPaneFrame(NSRect(origin: corner(), size: size), display: true)
            return
        }
        var frame = panel.paneFrame
        frame.origin.y += frame.height - size.height
        frame.size = size
        panel.setPaneFrame(frame, display: true)
    }
}

/// A tracking area, not resetCursorRects: cursor rects need a key window, and these panels never become key.
package class HandButton: NSButton {
    override package var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        if size.height > 0 {
            size.height = max(size.height, BarTheme.minTarget)
        }
        return size
    }

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.cursorUpdate, .activeAlways],
                                       owner: self))
    }

    override package func cursorUpdate(with _: NSEvent) {
        NSCursor.pointingHand.set()
    }
}

package enum Keycaps {
    package struct Gesture {
        let keys: [String]
        var double = false
        let verb: String
        let action: (() -> Void)?
        var lit = false
        var quiet = false

        package init(_ keys: [String], _ verb: String, double: Bool = false, action: (() -> Void)? = nil,
                     lit: Bool = false, quiet: Bool = false)
        {
            self.keys = keys
            self.double = double
            self.verb = verb
            self.action = action
            self.lit = lit
            self.quiet = quiet
        }
    }

    package enum CapState {
        case resting, hovered, pressed

        package var fill: CGFloat {
            switch self {
            case .resting: 0.09
            case .hovered: 0.18
            case .pressed: 0.26
            }
        }
    }

    package final class CapGroup: NSView {
        private let content: NSView
        private let paint: (CapState) -> Void
        private let action: () -> Void
        private var hovering = false {
            didSet { restyle() }
        }

        var pressing = false {
            didSet { restyle() }
        }

        init(content: NSView, paint: @escaping (CapState) -> Void,
             action: @escaping () -> Void)
        {
            self.content = content
            self.paint = paint
            self.action = action
            super.init(frame: .zero)
            setContentHuggingPriority(.required, for: .horizontal)
            setContentCompressionResistancePriority(.required, for: .horizontal)
            content.translatesAutoresizingMaskIntoConstraints = false
            addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: topAnchor),
                content.bottomAnchor.constraint(equalTo: bottomAnchor),
                content.leadingAnchor.constraint(equalTo: leadingAnchor),
                content.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }

        package convenience init(strokes: KeyStrokes, action: @escaping () -> Void) {
            let caps = strokes.caps
            self.init(content: strokes,
                      paint: { state in for cap in caps {
                          cap.fill(state)
                      } },
                      action: action)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not from a nib")
        }

        override package var intrinsicContentSize: NSSize {
            NSSize(width: content.intrinsicContentSize.width, height: NSView.noIntrinsicMetric)
        }

        private func restyle() {
            paint(pressing ? .pressed : (hovering ? .hovered : .resting))
        }

        override package func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas {
                removeTrackingArea(area)
            }
            addTrackingArea(NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways],
                owner: self,
            ))
        }

        override package func mouseEntered(with _: NSEvent) {
            hovering = true
        }

        override package func mouseExited(with _: NSEvent) {
            hovering = false
            pressing = false
        }

        override package func cursorUpdate(with _: NSEvent) {
            NSCursor.pointingHand.set()
        }

        override package func mouseDown(with _: NSEvent) {
            pressing = true
        }

        override package func mouseUp(with event: NSEvent) {
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            pressing = false
            if inside {
                action()
            }
        }
    }

    package static func sentence(_ line: String) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Grid.close
        row.setContentHuggingPriority(.required, for: .horizontal)
        let parts = FlashLine.parts(line)
        for part in parts {
            switch part {
            case let .words(text):
                row.addArrangedSubview(KeyWords(text))
            case let .keys(keys):
                row.addArrangedSubview(strokes(keys))
            }
        }
        row.setAccessibilityLabel(FlashLine.plain(line))
        return LegendRow(row)
    }

    static func keystrokes(of written: String) -> [String] {
        let modifiers = Set("⇧⌘⌥⌃")
        if written.count == 1 || written.contains("…") || written.first.map({ modifiers.contains($0) }) == true {
            return [written]
        }
        let named: Set = ["esc", "tab", "space", "lode", "fn", "return", "delete"]
        if named.contains(written) {
            return [written]
        }
        return written.map(String.init)
    }

    package static func cap(_ legend: String, size: KeySize = .standard) -> Key {
        Key(legend, size: size)
    }

    package static func strokes(_ legends: [String], double: Bool = false, lit: Bool = false,
                                quiet: Bool = false) -> KeyStrokes
    {
        KeyStrokes(legends, double: double, lit: lit, quiet: quiet)
    }

    package static func line(_ gestures: [Gesture]) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Grid.tight
        row.setContentHuggingPriority(.required, for: .horizontal)
        var previous: NSView?

        func add(_ view: NSView, spacingBefore: CGFloat? = nil) {
            if let spacingBefore, let previous {
                row.setCustomSpacing(spacingBefore, after: previous)
            }
            row.addArrangedSubview(view)
            previous = view
        }

        for (index, gesture) in gestures.enumerated() {
            if index > 0 {
                add(KeyWords("·"), spacingBefore: Grid.close)
            }
            let keys = strokes(gesture.keys, double: gesture.double, lit: gesture.lit && !gesture.quiet,
                               quiet: gesture.quiet)
            if let action = gesture.action, !gesture.quiet {
                add(CapGroup(strokes: keys, action: action), spacingBefore: index > 0 ? Grid.close : nil)
            } else {
                add(keys, spacingBefore: index > 0 ? Grid.close : nil)
            }
            let verb = KeyWords(gesture.verb.prefix(1).uppercased() + gesture.verb.dropFirst(),
                                color: gesture.lit && !gesture.quiet ? BarTheme.ink : BarTheme.secondaryColor)
            add(verb, spacingBefore: Grid.close)
        }
        return LegendRow(row)
    }
}

package final class RoomField: WellView {
    package let field = InputField()

    package init(placeholder: String) {
        super.init(cornerRadius: BarTheme.controlRadius)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.setRole(.body)
        field.textColor = BarTheme.ink
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setPlaceholder(placeholder)
        addSubview(field)
        hold(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BarTheme.wordPadding),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BarTheme.wordPadding),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: BarTheme.fieldHeight),
        ])
    }

    package required init?(coder _: NSCoder) {
        nil
    }
}

package final class RoomButton: NSButton, CeramicDepth {
    package var destructive = false {
        didSet { restyle() }
    }

    package var primary = false {
        didSet { restyle() }
    }

    package var answer = false {
        didSet { restyle() }
    }

    private var hovering = false {
        didSet { restyle() }
    }

    var pressing = false {
        didSet { restyle() }
    }

    private let standing = Standing(rest: Ceramic.Side.control, drawsBody: true)

    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        wantsLayer = true
        layer?.masksToBounds = false
        if let layer {
            standing.install(in: layer)
        }
        restyle()
    }

    override package func layout() {
        super.layout()
        standing.fit(bounds, radius: BarTheme.controlRadius, flipped: isFlipped)
    }

    package convenience init(glyph: Glyph, named name: String, target: AnyObject?, action: Selector?) {
        self.init(title: "", target: target, action: action)
        self.glyph = glyph
        image = NSImage.glyph(glyph, size: BarTheme.glyph) { [weak self] in self?.ink ?? BarTheme.ink }
        imagePosition = .imageOnly
        toolTip = name
        setAccessibilityLabel(name)
    }

    required init?(coder _: NSCoder) {
        nil
    }

    package private(set) var glyph: Glyph?

    private var ink: NSColor {
        primary ? BarTheme.onAccent : (isEnabled ? BarTheme.ink : BarTheme.secondaryColor)
    }

    override package var title: String {
        didSet { restyle() }
    }

    package var depth: Ceramic.Depth {
        .standsUp(side: standing.side)
    }

    package var drawnSide: CGFloat {
        standing.visibleSide
    }

    override package var intrinsicContentSize: NSSize {
        if glyph != nil {
            return NSSize(width: BarTheme.minTarget, height: BarTheme.minTarget)
        }
        let text = attributedTitle.size()
        return answer
            ? NSSize(width: (text.width + BarTheme.wordPadding * 2).rounded(.up), height: BarTheme.fieldHeight)
            : NSSize(width: (text.width + BarTheme.wordPadding * 2).rounded(.up), height: BarTheme.minTarget)
    }

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways],
                                       owner: self))
    }

    override package func cursorUpdate(with _: NSEvent) {
        NSCursor.pointingHand.set()
    }

    override package func mouseEntered(with _: NSEvent) {
        hovering = true
    }

    override package func mouseExited(with _: NSEvent) {
        hovering = false
    }

    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        pressing = flag
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    override package func draw(_ dirtyRect: NSRect) {
        standing.drawBody()
        let lift = standing.lift
        NSGraphicsContext.current?.cgContext.saveGState()
        NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: isFlipped ? -lift : lift)
        super.draw(dirtyRect)
        NSGraphicsContext.current?.cgContext.restoreGState()
    }

    private func restyle() {
        if glyph == nil {
            super.attributedTitle = NSAttributedString(
                string: super.title,
                attributes: BarTheme.attributes(.control, color: ink, in: effectiveAppearance),
            )
        }
        standing.pressed = pressing
        let state: Keycaps.CapState = pressing ? .pressed : (hovering ? .hovered : .resting)
        standing.paint(in: self, face: BarTheme.face(lit: primary, state: state),
                       side: primary ? BarTheme.litSideFill : BarTheme.sideFill,
                       rim: primary ? BarTheme.litRimFill : BarTheme.rimFill,
                       edge: primary ? nil : BarTheme.faceEdge)
        needsDisplay = true
        invalidateIntrinsicContentSize()
    }
}

package final class ChoiceMenuItemView: NSView {
    private final class Row: ListLine {}
    private let step = Row()
    private weak var popup: NSPopUpButton?
    private let hasIcon: Bool
    static let height = BarTheme.lineHeight
    var highlighted: Bool? {
        didSet { sync() }
    }

    package static func width(forLabel widest: CGFloat, withIcon icon: Bool) -> CGFloat {
        (BarTheme.lineInset * 2 + Grid.part + BarTheme.dotColumnWidth + Grid.part
            + (icon ? BarTheme.symbolSize + Grid.part : 0) + widest + Grid.part).rounded(.up)
    }

    package init(item: NSMenuItem, current: Bool, width: CGFloat, popup: NSPopUpButton) {
        self.popup = popup
        hasIcon = item.image != nil
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        wantsLayer = true
        step.label.stringValue = item.title
        step.label.setRole(.control)
        step.label.textColor = item.isEnabled ? BarTheme.ink : BarTheme.secondaryColor
        let lead = NSStackView()
        lead.orientation = .horizontal
        lead.alignment = .centerY
        lead.spacing = Grid.part
        lead.addArrangedSubview(DotColumn(marked: current))
        if let image = item.image {
            let icon = NSImageView(image: image)
            icon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: BarTheme.symbolSize),
                icon.heightAnchor.constraint(equalToConstant: BarTheme.symbolSize),
            ])
            lead.addArrangedSubview(icon)
        }
        step.setLead(lead)
        addSubview(step)
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(item.title)
        setAccessibilitySelected(current)
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    var isChosen: Bool {
        step.chosen
    }

    var slab: SlabRow {
        step
    }

    var label: NSTextField {
        step.label
    }

    override package func layout() {
        super.layout()
        step.frame = bounds.insetBy(dx: BarTheme.lineInset, dy: 0)
    }

    package func choose(_ on: Bool) {
        step.choose(on && (enclosingMenuItem?.isEnabled ?? true))
    }

    private func sync() {
        choose(highlighted ?? enclosingMenuItem?.isHighlighted ?? false)
    }

    override package func viewWillDraw() {
        super.viewWillDraw()
        sync()
    }

    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override package func mouseDown(with _: NSEvent) {
        choose(true)
        step.press(true)
    }

    override package func mouseUp(with _: NSEvent) {
        step.press(false)
        guard let item = enclosingMenuItem, item.isEnabled, let menu = item.menu else { return }
        menu.cancelTracking()
        let index = menu.index(of: item)
        popup?.selectItem(at: index)
        if let action = popup?.action {
            NSApp.sendAction(action, to: popup?.target, from: popup)
        }
    }
}

/// NSSwitch takes the system accent and cannot be re-tinted, so this switch is drawn by hand.
package final class AccentSwitch: NSControl, CeramicDepth {
    private let track = CALayer()
    private let knob = CALayer()
    private let knobStanding = Standing(rest: Ceramic.Side.knob)
    static let size = NSSize(width: BarTheme.switchWidth, height: BarTheme.minTarget)
    private static let trackHeight = BarTheme.switchTrackHeight
    private static let knobSize = trackHeight - Grid.tight
    private static let stretch: CGFloat = 3

    var pressing = false {
        didSet {
            if pressing != oldValue {
                paint()
            }
        }
    }

    package var state: NSControl.StateValue = .off {
        didSet { paint() }
    }

    override package init(frame frameRect: NSRect) {
        super.init(frame: NSRect(origin: frameRect.origin, size: Self.size))
        wantsLayer = true
        layer?.masksToBounds = false
        track.cornerRadius = BarTheme.hairlineRadius(width: Self.trackHeight)
        knobStanding.edgeWidth = BarTheme.edgeWidth
        knobStanding.install(in: knob)
        layer?.addSublayer(track)
        layer?.addSublayer(knob)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        paint()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    package var depth: Ceramic.Depth {
        .standsUp(side: knobStanding.side)
    }

    package var drawnSide: CGFloat {
        knobStanding.visibleSide
    }

    override package var intrinsicContentSize: NSSize {
        Self.size
    }

    override package var acceptsFirstResponder: Bool {
        isEnabled
    }

    override package var canBecomeKeyView: Bool {
        isEnabled
    }

    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override package func layout() {
        super.layout()
        paint()
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint(animated: Bool = false) {
        let on = state == .on
        let rimmed = on && isEnabled
        knobStanding.paint(in: self,
                           face: on ? BarTheme.knobOn : (isEnabled ? BarTheme.knobOff : BarTheme.secondaryColor),
                           side: rimmed ? BarTheme.knobRim : BarTheme.sideFill,
                           rim: nil,
                           edge: rimmed ? BarTheme.knobRim : nil)
        knobStanding.pressed = pressing
        let knobWidth = Self.knobSize + (pressing ? Self.stretch : 0)
        let knobHeight = Self.knobSize + knobStanding.rest
        knobStanding.fit(CGRect(x: 0, y: 0, width: knobWidth, height: knobHeight),
                         radius: BarTheme.hairlineRadius(width: Self.knobSize))
        let trackFrame = NSRect(x: 0, y: ((bounds.height - Self.trackHeight) / 2).rounded(),
                                width: bounds.width, height: Self.trackHeight)
        let lift = knobStanding.rest / 3
        let faceBottom = trackFrame.minY + Grid.hair + (pressing ? -lift : lift)
        let knobFrame = NSRect(x: on ? bounds.width - knobWidth - Grid.hair : Grid.hair,
                               y: faceBottom - knobStanding.side, width: knobWidth, height: knobHeight)
        let fromPosition = knob.presentation()?.position ?? knob.position
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.frame = trackFrame
        let onTrack = isEnabled ? BarTheme.accent : BarTheme.secondaryColor
        track.backgroundColor = Ceramic.resolved(on ? onTrack : BarTheme.wellFill, in: self)
        track.borderColor = Ceramic.resolved(isEnabled ? BarTheme.firmEdge : BarTheme.secondaryColor, in: self)
        track.borderWidth = on ? 0 : BarTheme.edgeWidth
        knob.frame = knobFrame
        CATransaction.commit()
        if animated, !Motion.reduced {
            knob.removeAnimation(forKey: "slide")
            let slide = CABasicAnimation(keyPath: "position")
            slide.fromValue = NSValue(point: fromPosition)
            slide.toValue = NSValue(point: knob.position)
            slide.duration = Motion.knobSlide
            slide.timingFunction = Motion.curve
            knob.add(slide, forKey: "slide")
        }
        setAccessibilityValue(on ? 1 : 0)
    }

    override package var isEnabled: Bool {
        didSet { paint() }
    }

    private func flip() {
        guard isEnabled else { return }
        set(state == .on ? .off : .on, animated: true)
        sendAction(action, to: target)
    }

    package func set(_ next: NSControl.StateValue, animated: Bool) {
        guard next != state else { return }
        state = next
        if animated {
            paint(animated: true)
        }
    }

    override package func mouseDown(with _: NSEvent) {
        pressing = isEnabled
    }

    override package func mouseDragged(with event: NSEvent) {
        pressing = isEnabled && bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override package func mouseUp(with _: NSEvent) {
        guard pressing else { return }
        pressing = false
        flip()
    }

    override package func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " {
            flip()
        } else {
            super.keyDown(with: event)
        }
    }

    override package func accessibilityPerformPress() -> Bool {
        flip()
        return true
    }

    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    override package var focusRingMaskBounds: NSRect {
        bounds
    }
}

enum FlashMark {
    static let symbols: [Character: Glyph] = [
        "✕": .refused,
        "⚠": .needsYou,
        "◎": BarTheme.breathGlyph,
        "⌂": .copied,
        "✓": .done,
        "⌖": .done,
        "↺": .layout,
        "⟲": .layout,
        "⤺": .layout,
        "☰": .menuBarShown,
    ]

    static func parse(_ text: String) -> (symbol: Glyph?, text: String) {
        guard let first = text.first, let symbol = symbols[first] else { return (nil, text) }
        let rest = text.dropFirst().trimmingCharacters(in: .whitespaces)
        return (symbol, Coach.sentenceCase(rest))
    }
}

package extension NSTextField {
    func setPlaceholder(_ text: String) {
        placeholderAttributedString = BarTheme.placeholder(text, role: typeStyle?.role ?? .body)
        followLook()
    }
}

extension Readability.RGB {
    var color: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}

package final class FlatChip: NSView, CeramicDepth {
    package var depth: Ceramic.Depth {
        .flat
    }

    package var drawnSide: CGFloat {
        0
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = BarTheme.controlRadius
        tint()
    }

    override package func layout() {
        super.layout()
        Corners.round(layer, radius: layer?.cornerRadius ?? BarTheme.controlRadius)
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tint()
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        tint()
    }

    private func tint() {
        layer?.borderWidth = Ceramic.Edge.line
        layer?.borderColor = Ceramic.resolved(BarTheme.hairline, in: self)
    }
}

/// The system window shadow cannot follow a custom outline, so the panel casts its own in a margin.
package enum SoftShadow {
    static let margin = Grid.column + Grid.group

    package static func outset(_ visible: NSRect) -> NSRect {
        visible.insetBy(dx: -margin, dy: -margin)
    }

    package static func inset(_ window: NSRect) -> NSRect {
        window.insetBy(dx: margin, dy: margin)
    }

    @discardableResult
    package static func host(_ content: NSView, in panel: NSPanel, cornerRadius: CGFloat,
                             takesPointer: Bool = true) -> PointerGate
    {
        panel.hasShadow = false
        let host = ShadowHostView(content: content, cornerRadius: cornerRadius)
        panel.contentView = host
        let gate = PointerGate(panel: panel)
        gate.enabled = takesPointer
        host.gate = gate
        return gate
    }
}

package extension SoftShadow {
    static func object(radius: CGFloat) -> ObjectSurface {
        ObjectSurface(radius: radius)
    }
}

package final class ObjectSurface: NSView, SlabSurface {
    package let radius: CGFloat
    private let casting = PaneShadow()
    private lazy var flip = Slab.Flip(self)
    package var chosen = false {
        didSet {
            guard chosen != oldValue else { return }
            flip.active = chosen
            if !chosen {
                press(false)
            }
            paintShadow()
        }
    }

    package var isSlab: Bool {
        chosen
    }

    private(set) var pressed = false

    init(radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.insertSublayer(casting.layer, at: 0)
        paintShadow()
    }

    var pane: CeramicPane? {
        subviews.compactMap { $0 as? CeramicPane }.first
    }

    func press(_ down: Bool) {
        guard down != pressed, let pane, pane.rest > 0 else { return }
        pressed = down
        pane.pressed = down
        let drop = pane.rest - Ceramic.Side.pressed
        for content in subviews where !(content is CeramicPane) && !(content is PaneEdge) {
            content.frame.origin.y += down ? -drop : drop
        }
    }

    private func paintShadow() {
        if chosen, let host = superview ?? window?.contentView {
            casting.paint(in: host, under: Ceramic.resolved(BarTheme.slabSideFill, in: self))
        } else {
            casting.paint(in: self)
        }
    }

    override package func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        flip.settle()
        paintShadow()
        if chosen {
            remeasureWords(padding: Grid.group)
        }
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        casting.cast(outline: bounds, radius: BarTheme.radius(radius, height: bounds.height))
        CATransaction.commit()
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paintShadow()
        if chosen {
            remeasureWords(padding: Grid.group)
        }
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        flip.settle()
        paintShadow()
    }
}

package extension NSWindow {
    var paneFrame: NSRect {
        contentView is ShadowHostView ? SoftShadow.inset(frame) : frame
    }

    func setPaneFrame(_ pane: NSRect, display: Bool) {
        setFrame(contentView is ShadowHostView ? SoftShadow.outset(pane) : pane, display: display)
    }
}

package final class PointerGate {
    private final class Box {
        weak var gate: PointerGate?
        init(_ gate: PointerGate) { self.gate = gate }
    }

    private static var activeGates: [Box] = []
    private static var sharedMonitors: [Any] = []

    private static func register(_ gate: PointerGate) {
        activeGates.removeAll { $0.gate == nil }
        if !activeGates.contains(where: { $0.gate === gate }) {
            activeGates.append(Box(gate))
        }
        if sharedMonitors.isEmpty, !activeGates.isEmpty {
            let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
            let watched: NSEvent.EventTypeMask = [moves, .leftMouseUp]
            if let global = NSEvent.addGlobalMonitorForEvents(matching: watched, handler: { event in
                dispatch(event)
            }) {
                sharedMonitors.append(global)
            }
            if let local = NSEvent.addLocalMonitorForEvents(matching: watched, handler: { event in
                dispatch(event)
                return event
            }) {
                sharedMonitors.append(local)
            }
        }
    }

    private static func unregister(_ gate: PointerGate) {
        activeGates.removeAll { $0.gate == nil || $0.gate === gate }
        if activeGates.isEmpty, !sharedMonitors.isEmpty {
            sharedMonitors.forEach(NSEvent.removeMonitor)
            sharedMonitors = []
        }
    }

    private static func dispatch(_ event: NSEvent) {
        activeGates.removeAll { $0.gate == nil }
        let pointer = NSEvent.mouseLocation
        for box in activeGates {
            box.gate?.watched(event, pointer: pointer)
        }
        if activeGates.isEmpty, !sharedMonitors.isEmpty {
            sharedMonitors.forEach(NSEvent.removeMonitor)
            sharedMonitors = []
        }
    }

    private weak var panel: NSPanel?
    private var watching = false
    private var visibility: NSObjectProtocol?

    init(panel: NSPanel) {
        self.panel = panel
        panel.ignoresMouseEvents = true
        visibility = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main,
        ) { [weak self] _ in self?.followVisibility() }
    }

    deinit {
        if watching {
            Self.unregister(self)
        }
        if let visibility {
            NotificationCenter.default.removeObserver(visibility)
        }
    }

    private func followVisibility() {
        guard let panel else { return }
        if panel.isVisible, enabled {
            start()
        } else {
            stop()
        }
    }

    package var held = false {
        didSet {
            if held != oldValue {
                update()
            }
        }
    }

    package func start() {
        if enabled, !watching {
            watching = true
            Self.register(self)
        }
        update()
    }

    private func watched(_ event: NSEvent, pointer: NSPoint) {
        if event.type == .leftMouseUp {
            held = false
        }
        update(pointer: pointer)
    }

    package func stop() {
        if watching {
            watching = false
            Self.unregister(self)
        }
        held = false
        panel?.ignoresMouseEvents = true
    }

    package var open: Bool {
        panel.map { !$0.ignoresMouseEvents } ?? false
    }

    var enabled = true {
        didSet {
            if enabled != oldValue {
                if !enabled {
                    if watching {
                        watching = false
                        Self.unregister(self)
                    }
                } else if panel?.isVisible == true {
                    start()
                    return
                }
                update()
            }
        }
    }

    package func update(pointer: NSPoint = NSEvent.mouseLocation) {
        guard let panel else { return }
        let over = held || (enabled && panel.isVisible && SoftShadow.inset(panel.frame).contains(pointer))
        if panel.ignoresMouseEvents == over {
            panel.ignoresMouseEvents = !over
        }
    }
}

final class ShadowHostView: NSView {
    var gate: PointerGate?
    private let content: NSView
    private let radius: CGFloat
    private let casting = PaneShadow()

    init(content: NSView, cornerRadius: CGFloat) {
        self.content = content
        radius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(casting.layer)
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = []
        addSubview(content)
        content.wantsLayer = true
        casting.paint(in: self)
    }

    required init?(coder _: NSCoder) {
        nil
    }

    /// A frame change on a view without constraints does not always trigger layout.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        let surface = bounds.insetBy(dx: SoftShadow.margin, dy: SoftShadow.margin)
        guard !surface.isNull, surface.width > 0, surface.height > 0 else { return }
        if content.frame != surface {
            content.frame = surface
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        casting.cast(outline: surface, radius: radius)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        casting.paint(in: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        casting.paint(in: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard content.frame.contains(local) else { return nil }
        return super.hitTest(point)
    }
}

package extension BarTheme {
    enum Outline {
        package static let width: CGFloat = 1.5
        /// The corner radius macOS draws on a standard window.
        package static let corner: CGFloat = 14
    }
}
