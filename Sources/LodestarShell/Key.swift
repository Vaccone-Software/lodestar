import AppKit
import CoreText

package enum KeySize: Equatable {
    case standard
    case large
    case stage

    var height: CGFloat {
        side + faceHeight
    }

    var side: CGFloat {
        switch self {
        case .standard: Ceramic.Side.control
        case .large: Ceramic.Side.large
        case .stage: Ceramic.Side.stage
        }
    }

    var faceHeight: CGFloat {
        switch self {
        case .standard: 21
        case .large: 31
        case .stage: 54
        }
    }

    var role: BarTheme.Role {
        self == .standard ? .key : .largeFigure
    }

    var radius: CGFloat {
        self == .stage ? BarTheme.capRadius : BarTheme.controlRadius
    }

    var star: CGFloat {
        switch self {
        case .standard: 18
        case .large: 26
        case .stage: 40
        }
    }

    var padding: CGFloat {
        self == .stage ? Grid.group : Grid.close
    }
}

package enum KeyState: Equatable {
    case resting
    case lit
    case quiet
}

enum KeyLegend {
    enum Band: Equatable {
        case xHeight
        case capHeight
    }

    static func isPunctuation(_ legend: String) -> Bool {
        !legend.isEmpty && legend.allSatisfy { $0.isASCII && !$0.isLetter && !$0.isNumber && !$0.isWhitespace }
    }

    static func isSpeck(_ legend: String) -> Bool {
        isPunctuation(legend) && legend != "/"
    }

    package static let star = "lode"

    static func starSize(_ size: KeySize) -> CGFloat {
        size.star
    }

    static func band(of legend: String) -> Band {
        !isPunctuation(legend) && !legend.isEmpty && legend.allSatisfy { $0.isLetter && $0.isLowercase }
            ? .xHeight : .capHeight
    }

    private static func line(_ legend: String, font: NSFont) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: legend, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]))
    }

    private static func ink(_ line: CTLine) -> CGRect {
        CTLineGetImageBounds(line, nil)
    }

    static func font(for legend: String, size: KeySize, night: Bool, seriffedI: Bool = false) -> NSFont {
        measure(legend, size: size, night: night, seriffedI: seriffedI).font
    }

    private static func withSeriffedI(_ font: NSFont) -> NSFont {
        let settings: [[CFString: Any]] = [[
            kCTFontOpenTypeFeatureTag: "cv05" as CFString,
            kCTFontOpenTypeFeatureValue: 1,
        ]]
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(font), [
            kCTFontFeatureSettingsAttribute: settings,
        ] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, font.pointSize, nil)
    }

    struct Measure {
        let font: NSFont
        let line: CTLine
        let ink: CGRect
    }

    private static var cache: [String: Measure] = [:]
    private static let lock = NSLock()

    static func measure(_ legend: String, size: KeySize, night: Bool, seriffedI: Bool = false) -> Measure {
        let eye = seriffedI && legend.contains("I")
        let id = "\(legend)|\(size)|\(night ? "n" : "d")\(eye ? "|cv05" : "")"
        lock.lock()
        if let hit = cache[id] {
            lock.unlock(); return hit
        }
        lock.unlock()
        var font = size.role.font(night: night)
        if isSpeck(legend), size == .standard {
            font = NSFont.systemFont(ofSize: BarTheme.Scale.title, weight: size.role.weight(night: night))
        }
        if eye {
            font = withSeriffedI(font)
        }
        let builtLine = line(legend, font: font)
        let side = starSize(size)
        let made = Measure(font: font, line: builtLine,
                           ink: legend == star ? CGRect(x: 0, y: 0, width: side, height: side) : ink(builtLine))
        lock.lock()
        cache[id] = made
        lock.unlock()
        return made
    }

    package static func width(of legend: String, size: KeySize, night: Bool, seriffedI: Bool = false) -> CGFloat {
        let inkWidth = measure(legend, size: size, night: night, seriffedI: seriffedI).ink.width
        return max(size.height, ceil(inkWidth) + size.padding * 2)
    }

    struct Placement {
        let font: NSFont
        let line: CTLine
        let origin: CGPoint
        let band: ClosedRange<CGFloat>
        let ink: CGRect
    }

    static func place(_ legend: String, size: KeySize, night: Bool, in face: CGRect,
                      scale: CGFloat = 2, seriffedI: Bool = false) -> Placement
    {
        let measured = measure(legend, size: size, night: night, seriffedI: seriffedI)
        let font = measured.font
        let line = measured.line
        let ink = measured.ink
        func snap(_ value: CGFloat) -> CGFloat {
            (value * scale).rounded() / scale
        }
        let x = snap(face.midX - ink.midX)
        let kind = band(of: legend)
        let height = kind == .xHeight ? font.xHeight : font.capHeight
        let y = snap(face.midY - height / 2)
        let range = y ... (y + height)
        return Placement(font: font, line: line, origin: CGPoint(x: x, y: y), band: range,
                         ink: ink.offsetBy(dx: x, dy: y))
    }

    static let shared = "e"

    static func spoken(_ legend: String) -> String {
        let names: [Character: String] = [
            "⏎": "return", "↵": "return", "⌫": "delete", "⇧": "shift", "⌘": "command", "⌥": "option",
            "⌃": "control", "⇥": "tab", "↑": "up arrow", "↓": "down arrow", "←": "left arrow", "→": "right arrow",
        ]
        guard legend != star else { return "star" }
        guard legend.count > 1 || legend.first.map({ names[$0] != nil }) == true else { return legend }
        var out: [String] = []
        var rest = Substring(legend)
        while let first = rest.first, let name = names[first] {
            out.append(name)
            rest = rest.dropFirst()
        }
        if !rest.isEmpty {
            out.append(String(rest))
        }
        return out.joined(separator: " ")
    }
}

package final class Key: NSView, CeramicDepth {
    let size: KeySize
    var legend: String {
        didSet {
            guard legend != oldValue else { return }
            legendView.legend = legend
            setAccessibilityLabel(KeyLegend.spoken(legend))
            invalidateIntrinsicContentSize()
        }
    }

    let overContent: Bool
    let seriffedI: Bool
    private lazy var flip = Slab.Flip(self)
    package var state: KeyState {
        didSet {
            if state != oldValue {
                settleOnSlab()
                refresh()
            }
        }
    }

    func settleOnSlab() {
        flip.active = state == .resting && Slab.encloses(self)
        flip.settle()
    }

    private var pointer = Keycaps.CapState.resting
    let standing: Standing
    private let legendView: KeyLegendView
    var quietPrefix = 0 {
        didSet {
            if quietPrefix != oldValue {
                legendView.quietPrefix = quietPrefix
            }
        }
    }

    package init(_ legend: String, size: KeySize = .standard, state: KeyState = .resting, overContent: Bool = false,
                 seriffedI: Bool = false)
    {
        self.size = size
        self.legend = legend
        self.state = state
        self.overContent = overContent
        self.seriffedI = seriffedI
        standing = Standing(rest: size.side)
        legendView = KeyLegendView(legend: legend, size: size, seriffedI: seriffedI)
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: size.height))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        layer?.masksToBounds = false
        if let layer {
            standing.install(in: layer)
        }
        addSubview(legendView)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(KeyLegend.spoken(legend))
        frame.size.width = width
        refresh()
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    package var lit: Bool {
        get { state == .lit && !isStar }
        set {
            if newValue {
                state = .lit
            } else if state == .lit {
                state = .resting
            }
        }
    }

    var restingInk: NSColor? {
        didSet { refresh() }
    }

    package var quiet: Bool {
        get { state == .quiet }
        set {
            if newValue {
                if state != .lit {
                    state = .quiet
                }
            } else if state == .quiet {
                state = .resting
            }
        }
    }

    var isStar: Bool {
        legend == KeyLegend.star
    }

    package var depth: Ceramic.Depth {
        state == .quiet ? .outlined(side: standing.side) : .standsUp(side: standing.side)
    }

    package var drawnSide: CGFloat {
        standing.visibleSide
    }

    package static func width(of legend: String, size: KeySize = .standard) -> CGFloat {
        KeyLegend.width(of: legend, size: size, night: Tone.systemDark)
    }

    package var width: CGFloat {
        KeyLegend.width(of: legend, size: size, night: BarTheme.isNight(effectiveAppearance), seriffedI: seriffedI)
    }

    override package var intrinsicContentSize: NSSize {
        NSSize(width: width, height: size.height)
    }

    package var frameSize: NSSize {
        NSSize(width: width, height: size.height)
    }

    var placement: KeyLegend.Placement {
        let face = standing.faceFrame
        return KeyLegend.place(legend, size: size, night: BarTheme.isNight(effectiveAppearance), in: face,
                               scale: window?.backingScaleFactor ?? 2, seriffedI: seriffedI)
    }

    var lowercaseBaseline: CGFloat {
        KeyLegend.place(KeyLegend.shared, size: size, night: BarTheme.isNight(effectiveAppearance), in: standing.faceFrame,
                        scale: window?.backingScaleFactor ?? 2).origin.y
    }

    var legendFont: NSFont {
        placement.font
    }

    var face: CGRect {
        standing.faceFrame
    }

    var legendColor: NSColor {
        legendView.color
    }

    func legendInk(at index: Int) -> NSColor {
        index < quietPrefix ? BarTheme.secondaryColor : legendView.color
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fit()
    }

    override package func layout() {
        super.layout()
        fit()
    }

    private func fit() {
        standing.fit(bounds, radius: size.radius)
        legendView.frame = standing.faceFrame
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        invalidateIntrinsicContentSize()
        refresh()
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        settleOnSlab()
        legendView.needsDisplay = true
    }

    package var pressed: Bool {
        get { pointer == .pressed }
        set { fill(newValue ? .pressed : .resting) }
    }

    func fill(_ next: Keycaps.CapState) {
        guard next != pointer else { return }
        pointer = next
        refresh()
    }

    func refresh() {
        let outlined = state == .quiet
        standing.outlined = outlined
        standing.pressed = pointer == .pressed
        if outlined {
            standing.paint(in: self, face: overContent ? BarTheme.paneFill : nil, side: BarTheme.hairline, rim: nil,
                           edge: BarTheme.hairline)
            legendView.color = BarTheme.secondaryColor
            legendView.starColor = BarTheme.secondaryColor
        } else {
            standing.paint(in: self, face: BarTheme.face(lit: lit, state: pointer),
                           side: lit ? BarTheme.litSideFill : BarTheme.sideFill,
                           rim: lit ? BarTheme.litRimFill : BarTheme.rimFill,
                           edge: lit ? nil : (overContent ? BarTheme.hairline : BarTheme.faceEdge))
            legendView.color = lit ? BarTheme.onAccent : (restingInk ?? BarTheme.ink)
            legendView.starColor = restingInk ?? BarTheme.accent
        }
        legendView.frame = standing.faceFrame
        legendView.needsDisplay = true
    }
}

private final class KeyLegendView: NSView {
    var legend: String {
        didSet { needsDisplay = true }
    }

    let size: KeySize
    let seriffedI: Bool
    var color: NSColor = BarTheme.ink {
        didSet { needsDisplay = true }
    }

    var starColor: NSColor = BarTheme.accent {
        didSet { needsDisplay = true }
    }

    var quietPrefix = 0 {
        didSet { needsDisplay = true }
    }

    init(legend: String, size: KeySize, seriffedI: Bool = false) {
        self.legend = legend
        self.size = size
        self.seriffedI = seriffedI
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, !legend.isEmpty else { return }
        guard legend != KeyLegend.star else {
            let color = NSColor(cgColor: Ceramic.resolved(starColor, in: self)) ?? starColor
            MarkArt.draw(in: bounds, size: KeyLegend.starSize(size), color: color)
            return
        }
        let placement = KeyLegend.place(legend, size: size, night: BarTheme.isNight(effectiveAppearance), in: bounds,
                                        scale: window?.backingScaleFactor ?? 2, seriffedI: seriffedI)
        context.saveGState()
        context.textMatrix = .identity
        context.setFillColor(Ceramic.resolved(color, in: self))
        context.textPosition = placement.origin
        let typed = min(quietPrefix, (legend as NSString).length)
        if typed > 0 {
            func line(_ text: String) -> CTLine {
                CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                    .font: placement.font,
                    NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
                ]))
            }
            let head = line((legend as NSString).substring(to: typed))
            let tail = line((legend as NSString).substring(from: typed))
            let advance = CGFloat(CTLineGetTypographicBounds(head, nil, nil, nil))
            context.setFillColor(Ceramic.resolved(BarTheme.secondaryColor, in: self))
            context.textPosition = placement.origin
            CTLineDraw(head, context)
            context.setFillColor(Ceramic.resolved(color, in: self))
            context.textPosition = CGPoint(x: placement.origin.x + advance, y: placement.origin.y)
            CTLineDraw(tail, context)
        } else {
            CTLineDraw(placement.line, context)
        }
        context.restoreGState()
    }
}

package final class KeyStrokes: NSStackView {
    private(set) var caps: [Key] = []
    private let size: KeySize

    package convenience init(_ legends: [String], double: Bool = false, lit: Bool = false, quiet: Bool = false,
                             size: KeySize = .standard, overContent: Bool = false)
    {
        self.init(groups: [legends], double: double, lit: lit, quiet: quiet, size: size, overContent: overContent)
    }

    package init(groups: [[String]], double: Bool = false, lit: Bool = false, quiet: Bool = false,
                 size: KeySize = .standard, overContent: Bool = false)
    {
        self.size = size
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = Grid.tight
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        for group in groups {
            for legend in group {
                let key = Key(legend, size: size, state: quiet ? .quiet : (lit ? .lit : .resting),
                              overContent: overContent)
                caps.append(key)
                addArrangedSubview(key)
            }
            if let last = arrangedSubviews.last {
                setCustomSpacing(Grid.close, after: last)
            }
        }
        if let last = arrangedSubviews.last {
            setCustomSpacing(Grid.tight, after: last)
        }
        if double, let last = groups.last?.last {
            addArrangedSubview(KeyTimes(after: last, size: size))
        }
        setAccessibilityLabel(groups.map { $0.map(KeyLegend.spoken).joined(separator: " ") }
            .joined(separator: " or ") + (double ? " twice" : ""))
    }

    package required init?(coder _: NSCoder) {
        nil
    }

    package func recede(ink: NSColor, quietInk: NSColor) {
        for cap in caps {
            cap.restingInk = ink
        }
        for case let times as KeyTimes in arrangedSubviews {
            times.ink = quietInk
        }
    }

    override package var intrinsicContentSize: NSSize {
        let shown = arrangedSubviews.filter { !$0.isHidden }
        var width: CGFloat = 0
        for (index, view) in shown.enumerated() {
            width += (view as? Key)?.width ?? (view as? KeyTimes)?.width ?? view.fittingSize.width
            if index < shown.count - 1 {
                let custom = customSpacing(after: view)
                width += custom == NSStackView.useDefaultSpacing ? spacing : custom
            }
        }
        return NSSize(width: width, height: NSView.noIntrinsicMetric)
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        invalidateIntrinsicContentSize()
    }

    package var lit: Bool {
        get { caps.allSatisfy { $0.state == .lit } }
        set { for cap in caps {
            cap.lit = newValue
        } }
    }

    package var quiet: Bool {
        get { caps.allSatisfy { $0.state == .quiet } }
        set { for cap in caps {
            cap.quiet = newValue
        } }
    }
}

final class KeyTimes: NSView {
    static let text = "×2"
    private let legend: String
    private let size: KeySize
    var ink: NSColor? {
        didSet { needsDisplay = true }
    }

    init(after legend: String, size: KeySize = .standard) {
        self.legend = legend
        self.size = size
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(false)
    }

    required init?(coder _: NSCoder) {
        nil
    }

    private var night: Bool {
        BarTheme.isNight(effectiveAppearance)
    }

    private static var metricsCache: [Bool: (line: CTLine, width: CGFloat)] = [:]

    private static func metrics(night: Bool) -> (line: CTLine, width: CGFloat) {
        if let cached = metricsCache[night] {
            return cached
        }
        let font = BarTheme.Role.meta.font(night: night)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: Self.text, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]))
        let width = ceil(CTLineGetImageBounds(line, nil).maxX)
        let entry = (line: line, width: width)
        metricsCache[night] = entry
        return entry
    }

    var font: NSFont {
        BarTheme.Role.meta.font(night: night)
    }

    package var width: CGFloat {
        Self.metrics(night: night).width
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: width, height: size.height)
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    var baseline: CGFloat {
        let face = CGRect(x: 0, y: size.side, width: 0, height: size.faceHeight)
        return KeyLegend.place(legend, size: size, night: night, in: face, scale: window?.backingScaleFactor ?? 2).origin.y
    }

    override func draw(_: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let line = Self.metrics(night: night).line
        context.saveGState()
        context.textMatrix = .identity
        context.setFillColor(Ceramic.resolved(ink ?? BarTheme.secondaryColor, in: self))
        context.textPosition = CGPoint(x: 0, y: baseline)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

package enum KeyMark {
    static let height: CGFloat = KeySize.standard.height
    static let peekHeight: CGFloat = KeySize.large.height
    package static var connector: NSColor {
        BarTheme.inkAt(Tone.systemDark ? 0.38 : 0.35)
    }

    package static let underline: CGFloat = 2.5
    package static let heavyUnderline: CGFloat = 3.5

    static func done(_ text: String, typed: String) -> Int {
        !typed.isEmpty && text.lowercased().hasPrefix(typed.lowercased()) ? typed.count : 0
    }

    package static func key(_ text: String, typed: String = "", lit: Bool = false) -> NSView {
        let key = Key(text, state: lit ? .lit : .resting, overContent: true, seriffedI: true)
        key.quietPrefix = done(text, typed: typed)
        return run([key])
    }

    package static func peek(_ text: String) -> NSView {
        run([Key(text, size: .large, overContent: true)])
    }

    private static func run(_ keys: [Key]) -> NSView {
        let height = keys.map(\.size.height).max() ?? 0
        let group = NSView(frame: .zero)
        var x: CGFloat = 0
        for key in keys {
            key.translatesAutoresizingMaskIntoConstraints = true
            key.frame = NSRect(origin: NSPoint(x: x, y: 0), size: key.frameSize)
            group.addSubview(key)
            x += key.frame.width + Grid.tight
        }
        group.frame = NSRect(x: 0, y: 0, width: max(0, x - Grid.tight), height: height)
        return group
    }

    package static func tag(letter: String, word: String, typed: String = "") -> NSView {
        let pad = Grid.tight
        let radius = BarTheme.controlRadius + pad
        let key = KeyMark.key(letter, typed: typed)
        let label = NSTextField(labelWithString: word)
        label.setRole(.meta)
        label.textColor = BarTheme.ink
        label.sizeToFit()
        let height = key.frame.height + pad * 2
        let width = ceil(pad + key.frame.width + Grid.close + label.frame.width + Grid.close)
        let tag = ObjectSurface(radius: radius)
        tag.frame = NSRect(x: 0, y: 0, width: width, height: height)
        Ceramic.installPane(in: tag, cornerRadius: radius)
        key.frame.origin = NSPoint(x: pad, y: pad)
        tag.addSubview(key)
        label.frame.origin = NSPoint(x: key.frame.maxX + Grid.close, y: ((height - label.frame.height) / 2).rounded())
        tag.addSubview(label)
        return tag
    }

    package static func underline(under rect: NSRect, weight: CGFloat) -> NSView {
        let line = NSView(frame: NSRect(x: rect.minX + 1, y: rect.minY - weight + 1,
                                        width: max(Grid.hair, rect.width - Grid.hair), height: weight))
        line.wantsLayer = true
        line.layer?.backgroundColor = BarTheme.accent.cgColor
        line.layer?.cornerRadius = weight / 2
        return line
    }
}
